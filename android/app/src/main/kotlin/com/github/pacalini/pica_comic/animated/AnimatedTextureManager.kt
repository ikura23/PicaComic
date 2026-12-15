package com.github.pacalini.pica_comic.animated

import android.os.Handler
import android.os.Looper
import android.view.Choreographer
import android.view.Surface
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.util.ArrayDeque
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executor
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * 动图纹理解码器的 JNI 入口。
 *
 * 与 `animated_decoder_jni.cpp` 中的 7 个导出符号一一对应，
 * 所有方法均为静态 native 方法，符号形如
 * `Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeXxx`。
 *
 * 底层为 libwebp v1.6.0 多线程解码 + 3 槽位后台异步预解码环形缓冲，
 * 因此 Kotlin 侧只需按 VSync 节奏「消费已解好的槽位」，绝不阻塞主线程。
 */
object NativeAnimatedDecoder {

    /** so 是否加载成功；加载失败时上层应回退到 Dart 侧解码。 */
    private var loaded = false

    init {
        try {
            System.loadLibrary("pica_animated_decoder")
            loaded = true
        } catch (_: UnsatisfiedLinkError) {
            loaded = false
        }
    }

    /** 当前系统是否支持原生 GIF / 动图 WebP 解码。 */
    @JvmStatic
    external fun nativeIsSupported(): Boolean

    /**
     * 打开文件并创建原生会话。
     *
     * @param initialPlaying 为 false 时仅解码首帧，后台预解码线程立刻休眠（0% CPU）
     * @param outMeta 长度 6 的输出数组：
     * `[srcW, srcH, targetW, targetH, repeatCount, firstFrameMs]`
     * @return 非 0 的会话句柄；失败返回 0
     */
    @JvmStatic
    external fun nativeCreate(
        filePath: String,
        maxDimension: Int,
        initialPlaying: Boolean,
        outMeta: IntArray,
    ): Long

    /** 绑定（或解绑，surface 传 null）输出 Surface。 */
    @JvmStatic
    external fun nativeAttachSurface(handle: Long, surface: Surface?): Boolean

    /** 把当前已解码帧推送到 Surface。 */
    @JvmStatic
    external fun nativePresentCurrentFrame(handle: Long): Boolean

    /**
     * 同步播放控制：暂停时 C++ 后台预解码线程立刻休眠，恢复时瞬间唤醒。
     *
     * @param allowLoop 下一次推进是否允许绕回第一帧（`file` 模式最后一圈必须传 false）
     */
    @JvmStatic
    external fun nativeSetPlaybackControl(handle: Long, playing: Boolean, allowLoop: Boolean)

    /**
     * 弹出并呈现已预解码的帧，绝不阻塞。
     *
     * @param outResult 长度 5 的输出数组：
     * `[currentMs, skippedMs, wrapped, finished, hasFrame]`；
     * `hasFrame == 0` 表示后台仍在补解，本次没有现成帧可消费。
     */
    @JvmStatic
    external fun nativePopAndPresent(handle: Long, maxDropReady: Int, outResult: IntArray): Boolean

    /** 销毁原生会话并释放所有资源。 */
    @JvmStatic
    external fun nativeDestroy(handle: Long)

    /** 综合判断：so 已加载且系统解码能力可用。 */
    fun isSupported(): Boolean = loaded && nativeIsSupported()
}

/** 专用建/毁会话线程池：与主图推帧隔离，翻页建新图绝不堵死正在播的动图。 */
private val ANIMATED_CREATE_EXECUTOR: ExecutorService =
    Executors.newFixedThreadPool(2) { runnable ->
        Thread(runnable, "pica-anim-create").apply { isDaemon = true }
    }

/** 专用推帧线程池：4 线程支撑同屏 1~3 张动图并行推帧，互不排队。 */
private val ANIMATED_PRESENT_EXECUTOR: ExecutorService =
    Executors.newFixedThreadPool(4) { runnable ->
        Thread(runnable, "pica-anim-present").apply { isDaemon = true }
    }

/**
 * 每会话绝对串行的任务队列。
 *
 * 同一时刻最多只有一个任务在该会话上执行，保证 native 句柄不会被并发访问。
 */
internal class SerialTaskQueue(private val executor: Executor) {

    private val tasks = ArrayDeque<Runnable>()
    private var draining = false

    /** 投递任务到队列尾部；若队列空闲则立即触发一次排空。 */
    fun post(task: Runnable) {
        synchronized(tasks) {
            tasks.addLast(task)
            if (draining) return
            draining = true
        }
        executor.execute { drain() }
    }

    /** 在解码线程上串行执行队列中的任务，异常只吞掉当前任务，不中断队列。 */
    private fun drain() {
        while (true) {
            val next: Runnable? = synchronized(tasks) {
                val task = tasks.pollFirst()
                if (task == null) draining = false
                task
            }
            if (next == null) return
            try {
                next.run()
            } catch (_: Throwable) {
                // 单个任务失败不影响后续任务
            }
        }
    }
}

/**
 * 动图播放时钟：负责帧间隔累积、倍速、循环次数与结束判定。
 *
 * 所有方法都应在主线程调用（VSync 回调与 MethodChannel 回调均切到主线程）。
 */
internal class AnimatedTextureClock(
    speed: Double,
    loopMode: String,
    repeatCount: Int,
    firstFrameMs: Int,
) {

    companion object {
        /** 单次 VSync 最多追赶的毫秒数，防止后台恢复后瞬间跳帧。 */
        const val MAX_FRAME_STEP_MS = 100.0
    }

    /** 播放倍速，限制在 0.25x ~ 3.0x。 */
    var speed: Double = speed.coerceIn(0.25, 3.0)
        set(value) {
            field = value.coerceIn(0.25, 3.0)
        }

    /** 循环模式：`infinite` / `file` / `once`。 */
    var loopMode: String = loopMode

    /** 文件声明的循环次数：-1 表示无限，>=0 表示有限次数。 */
    var repeatCount: Int = repeatCount

    /** 已经完整绕回的圈数。 */
    var completedLoops: Int = 0

    /** 当前帧的显示时长（毫秒），最小按 10ms 处理。 */
    var currentFrameMs: Int = firstFrameMs.coerceAtLeast(10)

    /** 尚未消费的时间余额（毫秒）。 */
    var accumulatedMs: Double = 0.0

    /** 上一帧 VSync 的时间戳；为 null 时仅做锚点，不追赶时间。 */
    var lastFrameTimeNanos: Long? = null

    /** 是否已播放结束（停在末帧）。 */
    var finished: Boolean = false

    /** 下一次推进时是否允许绕回第一帧。 */
    fun allowLoopNext(): Boolean = when (loopMode) {
        "infinite" -> true
        "once" -> false
        "file" -> repeatCount < 0 || completedLoops < repeatCount
        else -> true
    }

    /**
     * 仅推进 VSync 时间余额，不扣减当前帧时长（用于后台仍在补解时的保真计时）。
     */
    fun accumulateOnly(frameTimeNanos: Long) {
        if (finished) return
        val last = lastFrameTimeNanos
        lastFrameTimeNanos = frameTimeNanos
        if (last == null) return
        val deltaMs = ((frameTimeNanos - last) / 1_000_000.0)
            .coerceIn(0.0, MAX_FRAME_STEP_MS)
        accumulatedMs = (accumulatedMs + deltaMs * speed)
            .coerceAtMost((currentFrameMs + 500).toDouble())
    }

    /**
     * 处理一次 VSync，只计算本次允许丢弃的「已解好」过期帧数量。
     *
     * 关键：**绝不在这里提前扣减 `currentFrameMs`**。
     * 只有 native 真正返回 `hasFrame == 1`（确实消费掉一帧）后，
     * 才由 [consumeCurrentFrame] 扣除，避免队列偶发为空时把时间误扣掉、
     * 造成画面卡住却仍在飞跑的死亡螺旋。
     *
     * @return null 表示时间余额不足，本次不需要消费；否则为允许额外丢弃的现成帧数 0..3
     */
    fun onVsync(frameTimeNanos: Long): Int? {
        if (finished) return null
        accumulateOnly(frameTimeNanos)

        if (accumulatedMs < currentFrameMs) return null

        val frameMs = currentFrameMs.coerceAtLeast(10)
        // 仅丢弃队列里已经解好的过期现成帧，绝不请求解码器现场补解；
        // 上限放宽至 5，更好支撑 3.0x 倍速追帧。
        return ((accumulatedMs - frameMs) / frameMs).toInt().coerceIn(0, 5)
    }

    /**
     * 切换播放倍速：更新速度并清空时间余额、重锚 VSync 基准点。
     *
     * 清空余额可防止高倍速切低倍速时的惯性连跳，重锚可防止低倍速切高倍速
     * 被旧帧残余等待拖慢，确保新的倍速在下一帧（1~8ms）内立刻生效。
     */
    fun onSpeedChanged(newSpeed: Double) {
        speed = newSpeed.coerceIn(0.25, 3.0)
        accumulatedMs = 0.0
        resetAnchor()
    }

    /** 确实拿到新帧后，才扣掉这一帧占用的显示时长。 */
    fun consumeCurrentFrame() {
        accumulatedMs = (accumulatedMs - currentFrameMs).coerceAtLeast(0.0)
    }

    /** 接收原生解码结果，更新当前帧时长、时间余额与结束状态。 */
    fun onAdvanceResult(
        currentMs: Int,
        skippedMs: Int,
        wrapped: Boolean,
        nativeFinished: Boolean,
    ) {
        currentFrameMs = currentMs.coerceAtLeast(10)

        // 被丢弃的现成帧时间已由 native 侧消费，从余额中扣除后夹紧积压上限
        accumulatedMs -= skippedMs
        accumulatedMs = accumulatedMs.coerceIn(0.0, (currentFrameMs + 250).toDouble())

        if (wrapped) completedLoops++

        val loopExhausted = wrapped &&
            !allowLoopNext() &&
            loopMode == "file" &&
            repeatCount >= 0 &&
            completedLoops > repeatCount
        if (nativeFinished || loopExhausted) {
            // repeatCount == 0 时首圈就不允许再循环，native 会直接返回 finished
            finished = true
        }
    }

    /** 重置 VSync 锚点：暂停或后台恢复时不追赶离开期间的帧。 */
    fun resetAnchor() {
        lastFrameTimeNanos = null
    }
}

/**
 * 统一的帧输出目标抽象。
 *
 * 统一使用 Flutter 引擎内置的 `TextureRegistry.SurfaceProducer`（Android 10+ 内部为
 * `ImageReaderSurfaceProducer`，由引擎自身维护 `OnImageAvailableListener`、互斥锁与
 * `lastDequeuedImage` 延迟两帧安全回收机制），彻底避免自建 `ImageReader` +
 * `ImageTextureEntry.pushImage()` 导致的 `Image is already closed` 竞态与 `SIGABRT` 闪退。
 */
internal interface FrameTarget {
    /** Flutter TextureRegistry 分配的真实纹理 ID，必须透传给 Dart Texture Widget。 */
    val textureId: Long

    /** 交给 native 侧 `nativeAttachSurface` 的输出 Surface。 */
    val surface: Surface

    /** 注册引擎 Surface 销毁/恢复回调（后台内存回收时先解绑再重画，杜绝黑屏与野指针）。 */
    fun bindLifecycle(onCleanup: () -> Unit, onAvailable: () -> Unit)

    /** 释放底层资源，必须在 native 线程完全停止后调用。 */
    fun release()
}

/**
 * 基于 Flutter 官方 `TextureRegistry.SurfaceProducer` 的稳健零拷贝输出目标。
 */
internal class SurfaceProducerFrameTarget(
    private val producer: TextureRegistry.SurfaceProducer,
    targetW: Int,
    targetH: Int,
) : FrameTarget {

    override val textureId: Long = producer.id()

    init {
        producer.setSize(targetW.coerceAtLeast(1), targetH.coerceAtLeast(1))
    }

    override val surface: Surface get() = producer.surface

    override fun bindLifecycle(onCleanup: () -> Unit, onAvailable: () -> Unit) {
        producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceCleanup() {
                onCleanup()
            }

            override fun onSurfaceAvailable() {
                onAvailable()
            }
        })
    }

    override fun release() {
        try {
            producer.setCallback(null)
        } catch (_: Throwable) {
            // 忽略
        }
        try {
            producer.release()
        } catch (_: Throwable) {
            // 忽略重复释放
        }
    }
}

/**
 * 单个动图纹理会话：持有原生句柄与帧输出目标，并用 Choreographer 驱动逐帧消费。
 *
 * 核心思路：C++ 后台 3 槽位环形缓冲负责预解码，Kotlin 侧每次 VSync
 * 只做一次 0ms 的「弹出并呈现」，因此永远不会阻塞主线程、也不会跳帧死亡螺旋。
 */
internal class AnimatedTextureSession(
    flutterEngine: FlutterEngine,
    private val handle: Long,
    targetW: Int,
    targetH: Int,
    speed: Double,
    loopMode: String,
    repeatCount: Int,
    firstFrameMs: Int,
    playing: Boolean,
    private val serialQueue: SerialTaskQueue,
) {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val clock = AnimatedTextureClock(speed, loopMode, repeatCount, firstFrameMs)

    /** 帧输出目标：统一走 Flutter 官方 SurfaceProducer（自带安全帧队列与两帧延迟回收）。 */
    private val frameTarget: FrameTarget = createFrameTarget(
        flutterEngine = flutterEngine,
        targetW = targetW,
        targetH = targetH,
    )

    /** Flutter TextureRegistry 分配的真实纹理 ID，必须透传给 Dart Texture Widget。 */
    val textureId: Long get() = frameTarget.textureId

    @Volatile
    private var playing: Boolean = playing

    @Volatile
    private var surfaceReady: Boolean = false

    @Volatile
    private var disposed: Boolean = false

    /** 是否有一帧仍在串行队列里处理；为 true 时本轮 VSync 只推进时间不派发。 */
    @Volatile
    private var presentInFlight: Boolean = false

    /** 缓存最近一次同步给 C++ 的 allowLoop，仅变化时才派发，避免每帧多余线程调度。 */
    private var lastSyncedAllowLoop: Boolean = clock.allowLoopNext()

    private var choreographer: Choreographer? = null

    private val frameCallback = Choreographer.FrameCallback { frameTimeNanos ->
        doFrame(frameTimeNanos)
    }

    init {
        // 监听引擎 Surface 生命周期：切后台回收时先断开 ANativeWindow，回来时重绑并重画当前帧防黑屏
        frameTarget.bindLifecycle(
            onCleanup = {
                surfaceReady = false
                runOnMain { stopVsync() }
                serialQueue.post {
                    if (disposed) return@post
                    try {
                        NativeAnimatedDecoder.nativeAttachSurface(handle, null)
                    } catch (_: Throwable) {
                        // 忽略
                    }
                }
            },
            onAvailable = {
                if (disposed) return@bindLifecycle
                serialQueue.post {
                    if (disposed) return@post
                    val reattached = try {
                        NativeAnimatedDecoder.nativeAttachSurface(handle, frameTarget.surface)
                    } catch (_: Throwable) {
                        false
                    }
                    if (reattached) {
                        try {
                            NativeAnimatedDecoder.nativePresentCurrentFrame(handle)
                        } catch (_: Throwable) {
                            // 忽略
                        }
                    }
                    runOnMain {
                        if (disposed) return@runOnMain
                        surfaceReady = reattached
                        if (playing && reattached && !clock.finished) {
                            clock.resetAnchor()
                            startVsync()
                        }
                    }
                }
            },
        )

        // 初始挂载统一排入会话串行队列，杜绝主线程与解码线程并发访问同一原生句柄
        serialQueue.post {
            if (disposed) return@post
            val attached = try {
                NativeAnimatedDecoder.nativeAttachSurface(handle, frameTarget.surface)
            } catch (_: Throwable) {
                false
            }
            if (attached) {
                try {
                    NativeAnimatedDecoder.nativePresentCurrentFrame(handle)
                } catch (_: Throwable) {
                    // 忽略
                }
            }
            // 同步初始播放状态与循环许可：暂停时 C++ 预解码线程直接休眠省电
            try {
                NativeAnimatedDecoder.nativeSetPlaybackControl(
                    handle,
                    playing,
                    clock.allowLoopNext(),
                )
            } catch (_: Throwable) {
                // 句柄异常时忽略，等待上层销毁
            }
            runOnMain {
                if (disposed) return@runOnMain
                surfaceReady = attached
                if (playing && attached && !clock.finished) {
                    clock.resetAnchor()
                    startVsync()
                }
            }
        }
    }

    /** 在主线程执行；已在主线程则直接调用，避免无谓的一次消息往返。 */
    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    private fun startVsync() {
        if (disposed || !playing || !surfaceReady || clock.finished) return
        if (choreographer != null) return
        val instance = Choreographer.getInstance()
        choreographer = instance
        instance.postFrameCallback(frameCallback)
    }

    private fun stopVsync() {
        choreographer?.removeFrameCallback(frameCallback)
        choreographer = null
    }

    /** 每次 VSync 的回调：消费一个已预解码槽位，全程 0ms 不阻塞。 */
    private fun doFrame(frameTimeNanos: Long) {
        if (disposed || !playing || !surfaceReady || clock.finished) return

        // 先续订下一帧，保证任何分支都不会中断播放链
        choreographer?.postFrameCallback(frameCallback)

        if (presentInFlight) {
            // 上一次弹帧仍在队列里：仅累计媒体时间，绝不扣减当前帧时长
            clock.accumulateOnly(frameTimeNanos)
            return
        }

        val maxDrop = clock.onVsync(frameTimeNanos) ?: return

        presentInFlight = true
        serialQueue.post {
            val outResult = IntArray(5)
            val ok = try {
                NativeAnimatedDecoder.nativePopAndPresent(handle, maxDrop, outResult)
            } catch (_: Throwable) {
                false
            }
            val hasFrame = ok && outResult[4] != 0
            val nativeFinished = outResult[3] != 0

            runOnMain {
                if (disposed) {
                    presentInFlight = false
                    return@runOnMain
                }
                if (hasFrame) {
                    // 只有真正拿到新帧，才扣除当前帧时长并结算跳过的现成帧
                    clock.consumeCurrentFrame()
                    clock.onAdvanceResult(
                        currentMs = outResult[0],
                        skippedMs = outResult[1],
                        wrapped = outResult[2] != 0,
                        nativeFinished = nativeFinished,
                    )
                    // 仅当 allowLoop 实际变化（如 file 模式进入最后一圈）时才同步给 C++，减少每帧调度开销
                    val allowLoop = clock.allowLoopNext()
                    if (allowLoop != lastSyncedAllowLoop) {
                        lastSyncedAllowLoop = allowLoop
                        serialQueue.post {
                            if (!disposed) {
                                try {
                                    NativeAnimatedDecoder.nativeSetPlaybackControl(
                                        handle,
                                        playing,
                                        allowLoop,
                                    )
                                } catch (_: Throwable) {
                                    // 句柄可能已失效，忽略
                                }
                            }
                        }
                    }
                }
                presentInFlight = false
                if (playing && clock.finished) {
                    stopVsync()
                }
            }
        }
    }

    /** 主线程更新播放状态；参数为 null 表示保持不变。 */
    fun update(playing: Boolean?, speed: Double?, loopMode: String?) {
        runOnMain {
            if (disposed) return@runOnMain

            val oldSpeed = clock.speed
            val oldPlaying = this.playing
            val oldLoopMode = clock.loopMode

            val speedChanged = speed != null && kotlin.math.abs(speed - oldSpeed) > 1e-4
            val playingChanged = playing != null && playing != oldPlaying
            val loopChanged = loopMode != null && loopMode != oldLoopMode

            if (loopMode != null) clock.loopMode = loopMode

            if (playingChanged) {
                this.playing = playing!!
                if (this.playing) {
                    clock.resetAnchor()
                    startVsync()
                } else {
                    stopVsync()
                    clock.resetAnchor()
                }
            }

            // 仅当播放/循环状态变化时才派发 nativeSetPlaybackControl，
            // 避免切倍速时往串行队列塞冗余控制任务造成阻塞。
            if (playingChanged || loopChanged) {
                val currentPlaying = this.playing
                val allowLoop = clock.allowLoopNext()
                lastSyncedAllowLoop = allowLoop
                serialQueue.post {
                    if (!disposed) {
                        try {
                            NativeAnimatedDecoder.nativeSetPlaybackControl(
                                handle,
                                currentPlaying,
                                allowLoop,
                            )
                        } catch (_: Throwable) {
                            // 句柄可能已失效，忽略
                        }
                    }
                }
            }

            if (speedChanged) {
                val spedUp = speed!! > oldSpeed
                // 切倍速：清余额并重锚；仅在加速时立刻推一帧让提速在 1~8ms 内肉眼生效，
                // 减速时不额外跳帧，避免放慢瞬间反而快进。
                clock.onSpeedChanged(speed)
                if (spedUp && this.playing && surfaceReady && !clock.finished && !presentInFlight) {
                    presentInFlight = true
                    serialQueue.post {
                        val outResult = IntArray(5)
                        val ok = try {
                            NativeAnimatedDecoder.nativePopAndPresent(handle, 0, outResult)
                        } catch (_: Throwable) {
                            false
                        }
                        val hasFrame = ok && outResult[4] != 0
                        val nativeFinished = outResult[3] != 0
                        runOnMain {
                            if (disposed) {
                                presentInFlight = false
                                return@runOnMain
                            }
                            if (hasFrame) {
                                clock.consumeCurrentFrame()
                                clock.onAdvanceResult(
                                    currentMs = outResult[0],
                                    skippedMs = outResult[1],
                                    wrapped = outResult[2] != 0,
                                    nativeFinished = nativeFinished,
                                )
                            }
                            presentInFlight = false
                            if (this.playing && clock.finished) {
                                stopVsync()
                            }
                        }
                    }
                }
                // 确保 Choreographer VSync 回调处于激活状态（暂停/无 Surface/已结束时不误启动）
                if (this.playing && surfaceReady && !clock.finished) {
                    startVsync()
                }
            }
        }
    }

    /**
     * 幂等销毁：先取消 VSync，再在串行队列尾部销毁 native 会话，
     * 最后切回主线程释放 ImageReader 与 ImageTextureEntry。
     * 顺序保证 `ANativeWindow` 先断开，再关资源，绝不崩溃。
     */
    fun dispose() {
        if (disposed) return
        disposed = true
        runOnMain {
            playing = false
            stopVsync()
        }
        serialQueue.post {
            try {
                NativeAnimatedDecoder.nativeDestroy(handle)
            } catch (_: Throwable) {
                // 句柄可能已失效，忽略
            }
            runOnMain {
                try {
                    frameTarget.release()
                } catch (_: Throwable) {
                    // 忽略重复释放
                }
            }
        }
    }

    private companion object {
        /**
         * 统一使用 Flutter 引擎内置 `SurfaceProducer`（Android 10+ 自动启用
         * `ImageReaderSurfaceProducer`，带锁与两帧延迟安全回收，杜绝 `Image is already closed` 闪退）。
         */
        fun createFrameTarget(
            flutterEngine: FlutterEngine,
            targetW: Int,
            targetH: Int,
        ): FrameTarget {
            return SurfaceProducerFrameTarget(
                producer = flutterEngine.renderer.createSurfaceProducer(),
                targetW = targetW,
                targetH = targetH,
            )
        }
    }
}

/**
 * Flutter 侧的动图纹理管理器。
 *
 * 通过 `com.ikura.picacomic/animated_texture` 通道暴露
 * isSupported / create / update / dispose / disposeAll 五个方法。
 */
class AnimatedTextureManager(private val flutterEngine: FlutterEngine) {

    companion object {
        private const val CHANNEL_NAME = "com.ikura.picacomic/animated_texture"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val sessions = ConcurrentHashMap<Long, AnimatedTextureSession>()

    @Volatile
    private var managerDisposed: Boolean = false

    private val channel: MethodChannel = MethodChannel(
        flutterEngine.dartExecutor.binaryMessenger,
        CHANNEL_NAME,
    ).also { methodChannel ->
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "isSupported" -> result.success(NativeAnimatedDecoder.isSupported())

                "create" -> handleCreate(call, result)

                "update" -> {
                    val textureId = (call.argument<Number>("textureId"))?.toLong()
                    val session = textureId?.let { sessions[it] }
                    if (session == null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    session.update(
                        playing = call.argument<Boolean>("playing"),
                        speed = (call.argument<Number>("speed"))?.toDouble(),
                        loopMode = call.argument<String>("loopMode"),
                    )
                    result.success(true)
                }

                "dispose" -> {
                    val textureId = (call.argument<Number>("textureId"))?.toLong()
                    val session = textureId?.let { sessions.remove(it) }
                    session?.dispose()
                    result.success(session != null)
                }

                "disposeAll" -> {
                    clearSessions()
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }
    }

    /** create 方法：后台打开文件，主线程创建会话并返回纹理信息。 */
    private fun handleCreate(call: MethodCall, result: MethodChannel.Result) {
        val filePath = call.argument<String>("filePath")
        val maxDimension = call.argument<Number>("maxDimension")?.toInt() ?: 0
        val speed = call.argument<Number>("speed")?.toDouble() ?: 1.0
        val loopMode = call.argument<String>("loopMode") ?: "infinite"
        val playing = call.argument<Boolean>("playing") ?: true

        if (filePath.isNullOrEmpty() || !NativeAnimatedDecoder.isSupported()) {
            result.success(null)
            return
        }

        ANIMATED_CREATE_EXECUTOR.execute {
            val meta = IntArray(6)
            val handle = try {
                NativeAnimatedDecoder.nativeCreate(filePath, maxDimension, playing, meta)
            } catch (_: Throwable) {
                0L
            }

            mainHandler.post {
                if (handle == 0L) {
                    // 打开失败或不是动图：静默返回 null，由 Dart 侧回退
                    result.success(null)
                    return@post
                }
                if (managerDisposed) {
                    // 管理器已销毁：立刻在后台释放句柄，不创建会话
                    ANIMATED_CREATE_EXECUTOR.execute {
                        try {
                            NativeAnimatedDecoder.nativeDestroy(handle)
                        } catch (_: Throwable) {
                            // 忽略
                        }
                    }
                    result.success(null)
                    return@post
                }

                val session = AnimatedTextureSession(
                    flutterEngine = flutterEngine,
                    handle = handle,
                    targetW = meta[2],
                    targetH = meta[3],
                    speed = speed,
                    loopMode = loopMode,
                    repeatCount = meta[4],
                    firstFrameMs = meta[5],
                    playing = playing,
                    serialQueue = SerialTaskQueue(ANIMATED_PRESENT_EXECUTOR),
                )
                val textureId = session.textureId
                sessions[textureId] = session

                result.success(
                    mapOf(
                        "textureId" to textureId,
                        "width" to meta[0],
                        "height" to meta[1],
                        "decodeWidth" to meta[2],
                        "decodeHeight" to meta[3],
                        "isAnimated" to true,
                    )
                )
            }
        }
    }

    /** 供 Activity 生命周期调用：销毁所有会话并标记管理器失效。 */
    fun disposeAll() {
        managerDisposed = true
        clearSessions()
        try {
            channel.setMethodCallHandler(null)
        } catch (_: Throwable) {
            // 通道已失效时忽略
        }
    }

    /** 清理当前全部活动会话，但不影响后续继续创建新纹理。 */
    private fun clearSessions() {
        val snapshot = sessions.values.toList()
        sessions.clear()
        snapshot.forEach { session ->
            try {
                session.dispose()
            } catch (_: Throwable) {
                // 忽略单个会话的销毁异常
            }
        }
    }
}
