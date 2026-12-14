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
 * 与 `animated_decoder_jni.cpp` 中的 6 个导出符号一一对应，
 * 所有方法均为静态 native 方法，符号形如
 * `Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeXxx`。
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

    /** 当前系统是否支持 AImageDecoder 动图解码。 */
    @JvmStatic
    external fun nativeIsSupported(): Boolean

    /**
     * 打开文件并创建原生会话。
     *
     * @param outMeta 长度 6 的输出数组：
     * `[srcW, srcH, targetW, targetH, repeatCount, firstFrameMs]`
     * @return 非 0 的会话句柄；失败返回 0
     */
    @JvmStatic
    external fun nativeCreate(filePath: String, maxDimension: Int, outMeta: IntArray): Long

    /** 绑定（或解绑，surface 传 null）输出 Surface。 */
    @JvmStatic
    external fun nativeAttachSurface(handle: Long, surface: Surface?): Boolean

    /** 把当前已解码帧推送到 Surface。 */
    @JvmStatic
    external fun nativePresentCurrentFrame(handle: Long): Boolean

    /**
     * 推进并解码下一帧。
     *
     * @param outResult 长度 4 的输出数组：`[currentMs, skippedMs, wrapped, finished]`
     */
    @JvmStatic
    external fun nativeAdvanceAndDecode(
        handle: Long,
        skipFrames: Int,
        allowLoop: Boolean,
        outResult: IntArray,
    ): Boolean

    /** 销毁原生会话并释放所有资源。 */
    @JvmStatic
    external fun nativeDestroy(handle: Long)

    /** 综合判断：so 已加载且系统解码能力可用。 */
    fun isSupported(): Boolean = loaded && nativeIsSupported()
}

/** 全局共享的解码线程池：固定 2 个守护线程，避免阻塞主线程与 Flutter UI 线程。 */
private val ANIMATED_DECODE_EXECUTOR: ExecutorService =
    Executors.newFixedThreadPool(2) { runnable ->
        Thread(runnable, "pica-animated-decode").apply { isDaemon = true }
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
     * 仅推进 VSync 时间余额，不扣减当前帧时长（用于后台仍在解码时的保真计时）。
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
     * 处理一次 VSync。
     *
     * @return null 表示本次不需要解码；0 表示正常解码下一帧；>0 表示额外跳过的帧数。
     */
    fun onVsync(frameTimeNanos: Long): Int? {
        if (finished) return null
        accumulateOnly(frameTimeNanos)

        if (accumulatedMs < currentFrameMs) return null

        accumulatedMs -= currentFrameMs

        // 只有明显快进时才估算跳帧，避免正常倍速下误跳
        if (speed <= 1.25) return 0

        val frameMs = currentFrameMs.coerceAtLeast(10)
        val maxSkip = (speed.toInt() + 1).coerceIn(1, 6)
        return ((accumulatedMs / frameMs).toInt()).coerceIn(0, maxSkip)
    }

    /** 接收原生解码结果，更新当前帧时长、时间余额与结束状态。 */
    fun onAdvanceResult(
        currentMs: Int,
        skippedMs: Int,
        wrapped: Boolean,
        nativeFinished: Boolean,
    ) {
        currentFrameMs = currentMs.coerceAtLeast(10)

        // 跳过的帧时间已由 native 侧消费，从余额中扣除后夹紧积压上限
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
 * 单个动图纹理会话：持有原生句柄与 SurfaceProducer，并用 Choreographer 驱动逐帧解码。
 */
internal class AnimatedTextureSession(
    flutterEngine: FlutterEngine,
    private val handle: Long,
    private val targetW: Int,
    private val targetH: Int,
    speed: Double,
    loopMode: String,
    repeatCount: Int,
    firstFrameMs: Int,
    playing: Boolean,
    private val serialQueue: SerialTaskQueue,
) {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val clock = AnimatedTextureClock(speed, loopMode, repeatCount, firstFrameMs)
    private val surfaceProducer: TextureRegistry.SurfaceProducer =
        flutterEngine.renderer.createSurfaceProducer()

    /** Flutter TextureRegistry 分配的真实纹理 ID，必须透传给 Dart Texture Widget。 */
    val textureId: Long get() = surfaceProducer.id()

    private var playing: Boolean = playing
    private var surfaceReady: Boolean = false

    @Volatile
    private var disposed: Boolean = false

    /** 上一帧是否仍在后台解码；为 true 时本轮 VSync 只推进时间不派发。 */
    private var decodingInFlight: Boolean = false

    private var choreographer: Choreographer? = null

    private val frameCallback = Choreographer.FrameCallback { frameTimeNanos ->
        doFrame(frameTimeNanos)
    }

    init {
        surfaceProducer.setSize(targetW, targetH)
        surfaceProducer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceCleanup() {
                runOnMain {
                    surfaceReady = false
                    stopVsync()
                    clock.resetAnchor()
                }
                serialQueue.post {
                    NativeAnimatedDecoder.nativeAttachSurface(handle, null)
                }
            }

            override fun onSurfaceAvailable() {
                serialQueue.post {
                    val surface = surfaceProducer.surface
                    val attached = NativeAnimatedDecoder.nativeAttachSurface(handle, surface)
                    val presented = attached &&
                        NativeAnimatedDecoder.nativePresentCurrentFrame(handle)
                    runOnMain {
                        if (disposed) return@runOnMain
                        if (attached) {
                            surfaceReady = true
                            if (playing && !clock.finished) {
                                clock.resetAnchor()
                                startVsync()
                            }
                        }
                        // presented 仅表示当前帧是否成功推送，失败时等待下一次 VSync 重试
                        if (!presented) {
                            decodingInFlight = false
                        }
                    }
                }
            }
        })

        // 初始挂载统一排入会话串行队列，杜绝主线程与 Surface 回调线程并发访问同一原生句柄
        val initialSurface = surfaceProducer.surface
        serialQueue.post {
            if (disposed) return@post
            val attached = NativeAnimatedDecoder.nativeAttachSurface(handle, initialSurface)
            val presented = attached &&
                NativeAnimatedDecoder.nativePresentCurrentFrame(handle)
            runOnMain {
                if (disposed) return@runOnMain
                surfaceReady = presented
                if (playing && surfaceReady && !clock.finished) {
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

    /** 每次 VSync 的回调：推进时钟并按需派发一次后台解码。 */
    private fun doFrame(frameTimeNanos: Long) {
        if (!playing || disposed || !surfaceReady || clock.finished) return

        // 先续订下一帧，保证任何分支都不会中断播放链
        choreographer?.postFrameCallback(frameCallback)

        if (decodingInFlight) {
            // 上一帧仍在解码：仅累计媒体时间，绝不扣除当前帧时长
            clock.accumulateOnly(frameTimeNanos)
            return
        }

        val skipFrames = clock.onVsync(frameTimeNanos) ?: return

        decodingInFlight = true
        val allowLoop = clock.allowLoopNext()
        serialQueue.post {
            val outResult = IntArray(4)
            val ok = try {
                NativeAnimatedDecoder.nativeAdvanceAndDecode(
                    handle,
                    skipFrames,
                    allowLoop,
                    outResult,
                )
            } catch (_: Throwable) {
                false
            }
            runOnMain {
                if (disposed) return@runOnMain
                if (ok) {
                    clock.onAdvanceResult(
                        currentMs = outResult[0],
                        skippedMs = outResult[1],
                        wrapped = outResult[2] != 0,
                        nativeFinished = outResult[3] != 0,
                    )
                }
                decodingInFlight = false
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

            if (speed != null) clock.speed = speed
            if (loopMode != null) clock.loopMode = loopMode

            if (playing != null && playing != this.playing) {
                this.playing = playing
                if (playing) {
                    clock.resetAnchor()
                    startVsync()
                } else {
                    stopVsync()
                    clock.resetAnchor()
                }
            }
        }
    }

    /** 幂等销毁：先取消 VSync，再在串行队列尾部销毁 native 会话，最后释放 SurfaceProducer。 */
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
                    surfaceProducer.release()
                } catch (_: Throwable) {
                    // 忽略重复释放
                }
            }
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

        ANIMATED_DECODE_EXECUTOR.execute {
            val meta = IntArray(6)
            val handle = try {
                NativeAnimatedDecoder.nativeCreate(filePath, maxDimension, meta)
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
                    ANIMATED_DECODE_EXECUTOR.execute {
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
                    serialQueue = SerialTaskQueue(ANIMATED_DECODE_EXECUTOR),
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
