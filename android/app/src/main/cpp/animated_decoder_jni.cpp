// 动图解码器 JNI 实现（供 NativeAnimatedDecoder 调用）。
//
// 设计要点：
//   1. 动态 WebP 走 libwebp v1.6.0（WebPAnimDecoder，内部多线程 + NEON），
//      文件通过 mmap 零拷贝映射，完全对齐 EhViewer 的实现思路。
//   2. GIF 仍走系统 AImageDecoder（Android 12 / API 31+）。为了保持 minSdk = 24
//      的兼容性，本文件不包含 <android/imagedecoder.h>，也不静态引用这些符号，
//      而是先判断 API 级别，再用 dlopen + dlsym 动态解析全部 16 个符号。
//   3. WebP 与 GIF 共用同一套「C++ 内部 3 槽位生产者-消费者异步预解码环形队列」：
//      生产者线程提前解码后续帧，消费者（UI 线程）只做 O(1) 指针交换 + 上屏，
//      主线程永远不会阻塞在解码上。
//
// 线程模型：
//   - producerThread 只写 slots[tail]，消费者只读 slots[head]，两者不重叠。
//   - queueMutex 保护 head / tail / count / decoderReachedEnd 与槽位发布。
//   - frameMutex 保护 currentFrame（缓冲交换），surfaceMutex 保护 window。
//   - 锁顺序固定为 queueMutex -> frameMutex，surfaceMutex -> frameMutex，无环。

#include <jni.h>

#include <webp/decode.h>
#include <webp/demux.h>

#include <android/api-level.h>
#include <android/native_window.h>
#include <android/native_window_jni.h>

#include <dlfcn.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <climits>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <new>
#include <thread>
#include <vector>

namespace {

// AImageDecoder 相关不透明句柄：自行前置声明，不包含官方头文件，
// 从而彻底避免编译期/链接期对 API 31 符号的静态依赖。
struct AImageDecoder;
struct AImageDecoderFrameInfo;
struct AImageDecoderHeaderInfo;

// AImageDecoderResult 取值（严格对齐 NDK android/imagedecoder.h）
constexpr int32_t kDecoderOk = 0;
constexpr int32_t kDecoderIncomplete = -1;
constexpr int32_t kDecoderError = -2;
// AImageDecoder_advanceFrame 读到最后一帧之后再推进时返回 -10
constexpr int32_t kDecoderFinished = -10;

// AndroidBitmapFormat.ANDROID_BITMAP_FORMAT_RGBA_8888
constexpr int32_t kBitmapFormatRgba8888 = 1;
// RGBA_8888 每像素 4 字节
constexpr int32_t kBytesPerPixel = 4;
// 缩放比例低于该阈值才做降采样（略微缩小不值得付出重采样代价）
constexpr double kDownscaleThreshold = 0.85;
// 降采样后允许的最小边
constexpr int32_t kMinDownscaleSide = 16;
// 帧时长兜底值（毫秒）
constexpr int64_t kDefaultFrameMs = 100;
constexpr int64_t kMinFrameMs = 10;
// 单帧字节数不超过该值时环形队列放 3 个槽位，否则放 2 个（控制内存峰值）。
constexpr size_t kSlotCapacityThresholdBytes = 8u * 1024u * 1024u;

// ---------------------------------------------------------------------------
// 动态解析的函数指针类型（签名与 NDK 28 android/imagedecoder.h 100% 一致）
// ---------------------------------------------------------------------------
using PFN_createFromFd = int (*)(int fd, AImageDecoder** outDecoder);
using PFN_getHeaderInfo = const AImageDecoderHeaderInfo* (*)(const AImageDecoder* decoder);
using PFN_setTargetSize = int (*)(AImageDecoder* decoder, int32_t width, int32_t height);
using PFN_setAndroidBitmapFormat = int (*)(AImageDecoder* decoder, int32_t format);
using PFN_getFrameInfo = int (*)(AImageDecoder* decoder, AImageDecoderFrameInfo* info);
using PFN_decodeImage = int (*)(AImageDecoder* decoder, void* pixels, size_t stride,
                                size_t size);
using PFN_advanceFrame = int (*)(AImageDecoder* decoder);
using PFN_rewind = int (*)(AImageDecoder* decoder);
using PFN_delete = void (*)(AImageDecoder* decoder);
using PFN_headerInfo_getWidth = int32_t (*)(const AImageDecoderHeaderInfo* info);
using PFN_headerInfo_getHeight = int32_t (*)(const AImageDecoderHeaderInfo* info);
using PFN_isAnimated = bool (*)(AImageDecoder* decoder);
using PFN_getRepeatCount = int32_t (*)(AImageDecoder* decoder);
using PFN_frameInfo_create = AImageDecoderFrameInfo* (*)();
using PFN_frameInfo_getDuration = int64_t (*)(const AImageDecoderFrameInfo* info);
using PFN_frameInfo_delete = void (*)(AImageDecoderFrameInfo* info);

// 共 16 个符号，缺一不可。
struct DecoderApi {
    PFN_createFromFd createFromFd = nullptr;
    PFN_getHeaderInfo getHeaderInfo = nullptr;
    PFN_setTargetSize setTargetSize = nullptr;
    PFN_setAndroidBitmapFormat setAndroidBitmapFormat = nullptr;
    PFN_getFrameInfo getFrameInfo = nullptr;
    PFN_decodeImage decodeImage = nullptr;
    PFN_advanceFrame advanceFrame = nullptr;
    PFN_rewind rewind = nullptr;
    PFN_delete deleteDecoder = nullptr;
    PFN_headerInfo_getWidth headerGetWidth = nullptr;
    PFN_headerInfo_getHeight headerGetHeight = nullptr;
    PFN_isAnimated isAnimated = nullptr;
    PFN_getRepeatCount getRepeatCount = nullptr;
    PFN_frameInfo_create frameInfoCreate = nullptr;
    PFN_frameInfo_getDuration frameInfoGetDuration = nullptr;
    PFN_frameInfo_delete frameInfoDelete = nullptr;
};

DecoderApi gApi;
std::once_flag gLoadOnce;
bool gLoaded = false;

// 真正的加载逻辑：仅当系统 API >= 31（Android 12+）时才尝试解析多帧动画符号。
void loadDecoderApi() {
    gLoaded = false;
    if (android_get_device_api_level() < 31) {
        return;
    }
    void* handle = dlopen("libjnigraphics.so", RTLD_NOW);
    if (handle == nullptr) {
        return;
    }

    auto resolve = [handle](const char* name) -> void* {
        return dlsym(handle, name);
    };

    gApi.createFromFd =
        reinterpret_cast<PFN_createFromFd>(resolve("AImageDecoder_createFromFd"));
    gApi.getHeaderInfo =
        reinterpret_cast<PFN_getHeaderInfo>(resolve("AImageDecoder_getHeaderInfo"));
    gApi.setTargetSize =
        reinterpret_cast<PFN_setTargetSize>(resolve("AImageDecoder_setTargetSize"));
    gApi.setAndroidBitmapFormat = reinterpret_cast<PFN_setAndroidBitmapFormat>(
        resolve("AImageDecoder_setAndroidBitmapFormat"));
    gApi.getFrameInfo =
        reinterpret_cast<PFN_getFrameInfo>(resolve("AImageDecoder_getFrameInfo"));
    gApi.decodeImage =
        reinterpret_cast<PFN_decodeImage>(resolve("AImageDecoder_decodeImage"));
    gApi.advanceFrame =
        reinterpret_cast<PFN_advanceFrame>(resolve("AImageDecoder_advanceFrame"));
    gApi.rewind = reinterpret_cast<PFN_rewind>(resolve("AImageDecoder_rewind"));
    gApi.deleteDecoder = reinterpret_cast<PFN_delete>(resolve("AImageDecoder_delete"));
    gApi.headerGetWidth = reinterpret_cast<PFN_headerInfo_getWidth>(
        resolve("AImageDecoderHeaderInfo_getWidth"));
    gApi.headerGetHeight = reinterpret_cast<PFN_headerInfo_getHeight>(
        resolve("AImageDecoderHeaderInfo_getHeight"));
    gApi.isAnimated =
        reinterpret_cast<PFN_isAnimated>(resolve("AImageDecoder_isAnimated"));
    gApi.getRepeatCount =
        reinterpret_cast<PFN_getRepeatCount>(resolve("AImageDecoder_getRepeatCount"));
    gApi.frameInfoCreate =
        reinterpret_cast<PFN_frameInfo_create>(resolve("AImageDecoderFrameInfo_create"));
    gApi.frameInfoGetDuration = reinterpret_cast<PFN_frameInfo_getDuration>(
        resolve("AImageDecoderFrameInfo_getDuration"));
    gApi.frameInfoDelete = reinterpret_cast<PFN_frameInfo_delete>(
        resolve("AImageDecoderFrameInfo_delete"));

    // 任一符号缺失都视为不支持，避免运行期空指针。
    gLoaded = gApi.createFromFd != nullptr && gApi.getHeaderInfo != nullptr &&
              gApi.setTargetSize != nullptr && gApi.setAndroidBitmapFormat != nullptr &&
              gApi.getFrameInfo != nullptr && gApi.decodeImage != nullptr &&
              gApi.advanceFrame != nullptr && gApi.rewind != nullptr &&
              gApi.deleteDecoder != nullptr && gApi.headerGetWidth != nullptr &&
              gApi.headerGetHeight != nullptr && gApi.isAnimated != nullptr &&
              gApi.getRepeatCount != nullptr && gApi.frameInfoCreate != nullptr &&
              gApi.frameInfoGetDuration != nullptr && gApi.frameInfoDelete != nullptr;
    if (!gLoaded) {
        dlclose(handle);
    }
}

// 全局只解析一次（线程安全）。
bool ensureDecoderApi() {
    std::call_once(gLoadOnce, loadDecoderApi);
    return gLoaded;
}

// ---------------------------------------------------------------------------
// 降采样：直接移植 EhViewer webp.rs 的高速 copy_or_downscale_rgba
//   - 尺寸一致：整块 memcpy；
//   - 缩小 >= 2 倍：2x2 位运算并行盒式滤波（零除法、零内层循环，自动向量化）；
//   - 其余情况：uint32_t 整像素最近邻拷贝。
// 全程直接写目标缓冲，零额外堆分配。
// ---------------------------------------------------------------------------
void copy_or_downscale_rgba(const uint8_t* src, int32_t srcW, int32_t srcH, uint8_t* dst,
                            int32_t dstW, int32_t dstH) {
    if (src == nullptr || dst == nullptr || srcW <= 0 || srcH <= 0 || dstW <= 0 || dstH <= 0) {
        return;
    }
    if (srcW == dstW && srcH == dstH) {
        std::memcpy(dst, src, static_cast<size_t>(srcW) * static_cast<size_t>(srcH) *
                                kBytesPerPixel);
        return;
    }

    const auto* srcU32 = reinterpret_cast<const uint32_t*>(src);
    auto* dstU32 = reinterpret_cast<uint32_t*>(dst);
    const size_t srcRowPixels = static_cast<size_t>(srcW);
    const size_t dstRowPixels = static_cast<size_t>(dstW);
    const bool useBox2x2 = (srcW >= dstW * 2) && (srcH >= dstH * 2);
    const size_t maxSx = static_cast<size_t>(srcW - 1);
    const size_t maxSy = static_cast<size_t>(srcH - 1);

    for (int32_t dy = 0; dy < dstH; ++dy) {
        const size_t sy0 =
            static_cast<size_t>((static_cast<uint64_t>(dy) * static_cast<uint64_t>(srcH)) /
                                static_cast<uint64_t>(dstH));
        uint32_t* dstRow = dstU32 + static_cast<size_t>(dy) * dstRowPixels;
        const uint32_t* srcRow0 = srcU32 + sy0 * srcRowPixels;

        if (useBox2x2) {
            const size_t sy1 = std::min(sy0 + 1, maxSy);
            const uint32_t* srcRow1 = srcU32 + sy1 * srcRowPixels;
            for (int32_t dx = 0; dx < dstW; ++dx) {
                const size_t sx0 =
                    static_cast<size_t>((static_cast<uint64_t>(dx) * static_cast<uint64_t>(srcW)) /
                                        static_cast<uint64_t>(dstW));
                const size_t sx1 = std::min(sx0 + 1, maxSx);
                const uint32_t p00 = srcRow0[sx0];
                const uint32_t p10 = srcRow0[sx1];
                const uint32_t p01 = srcRow1[sx0];
                const uint32_t p11 = srcRow1[sx1];
                const uint32_t rb =
                    ((p00 & 0x00FF00FFu) + (p10 & 0x00FF00FFu) + (p01 & 0x00FF00FFu) +
                     (p11 & 0x00FF00FFu) + 0x00020002u) >>
                    2;
                const uint32_t ag =
                    (((p00 >> 8) & 0x00FF00FFu) + ((p10 >> 8) & 0x00FF00FFu) +
                     ((p01 >> 8) & 0x00FF00FFu) + ((p11 >> 8) & 0x00FF00FFu) + 0x00020002u) >>
                    2;
                dstRow[dx] = (rb & 0x00FF00FFu) | ((ag & 0x00FF00FFu) << 8);
            }
        } else {
            for (int32_t dx = 0; dx < dstW; ++dx) {
                const size_t sx =
                    static_cast<size_t>((static_cast<uint64_t>(dx) * static_cast<uint64_t>(srcW)) /
                                        static_cast<uint64_t>(dstW));
                dstRow[dx] = srcRow0[sx];
            }
        }
    }
}

// 环形队列中的一个已解码帧槽位。
struct DecodedFrameSlot {
    std::vector<uint8_t> pixels;  // 大小恒为 targetW * targetH * 4
    int32_t durationMs = 0;       // 该帧展示时长
    bool wrapped = false;         // 该帧是否是回绕后的第一帧
    bool finished = false;        // 终止哨兵帧（不再循环）
};

enum class DecodeStatus { kOk, kFinished, kError };

// 一次动图播放会话（nativeCreate 返回的句柄指向它）。
struct Session {
    // ---- WebP 解码状态 ----
    WebPAnimDecoder* webpDecoder = nullptr;
    WebPData webpData{};
    const uint8_t* mapped = nullptr;  // mmap 起始地址
    size_t mappedSize = 0;
    int64_t prevTs = 0;         // 上一帧时间戳（毫秒）
    bool pendingWrapped = false;

    // ---- GIF / AImageDecoder 解码状态 ----
    AImageDecoder* decoder = nullptr;
    AImageDecoderFrameInfo* frameInfo = nullptr;
    // GIF 局部透明更新帧要求始终在同一连续合成画布上解码，不能直接解进轮转槽位。
    std::vector<uint8_t> gifCanvas;

    int fd = -1;
    bool isWebp = false;
    int32_t srcW = 0;
    int32_t srcH = 0;
    int32_t targetW = 0;
    int32_t targetH = 0;
    int32_t repeatCount = 0;
    size_t frameBytes = 0;

    // ---- 生产者-消费者环形队列 ----
    std::mutex queueMutex;
    std::condition_variable queueCv;
    std::vector<DecodedFrameSlot> slots;
    int32_t slotCapacity = 3;
    int32_t head = 0;
    int32_t tail = 0;
    int32_t count = 0;
    bool decoderReachedEnd = false;  // 受 queueMutex 保护

    // ---- 当前展示帧（供 nativePresentCurrentFrame 瞬间重画，防黑屏）----
    std::mutex frameMutex;
    std::vector<uint8_t> currentFrame;
    int64_t currentMs = 0;

    // ---- 输出表面 ----
    std::mutex surfaceMutex;
    ANativeWindow* window = nullptr;

    // ---- 播放控制 ----
    std::atomic<bool> stopRequested{false};
    std::atomic<bool> paused{false};
    std::atomic<bool> allowLoop{true};
    std::atomic<int32_t> pendingSkip{0};

    std::thread producerThread;
};

Session* fromHandle(jlong handle) {
    return reinterpret_cast<Session*>(static_cast<intptr_t>(handle));
}

// 读取当前帧时长（AImageDecoderFrameInfo_getDuration 返回纳秒，需转为毫秒），非法值走兜底。
int64_t frameDurationMs(Session* session) {
    if (session == nullptr || session->frameInfo == nullptr) {
        return kDefaultFrameMs;
    }
    if (gApi.getFrameInfo(session->decoder, session->frameInfo) != kDecoderOk) {
        return kDefaultFrameMs;
    }
    const int64_t durationNs = gApi.frameInfoGetDuration(session->frameInfo);
    if (durationNs <= 0) {
        return kDefaultFrameMs;
    }
    const int64_t durationMs = durationNs / 1000000;
    if (durationMs <= 0) {
        return kMinFrameMs;
    }
    return durationMs < kMinFrameMs ? kMinFrameMs : durationMs;
}

// 把 currentFrame 推送到 Surface。按 outBuf.stride * 4 逐行拷贝。
// 调用前不持任何锁；内部按 surfaceMutex -> frameMutex 的顺序加锁。
bool presentCurrentFrame(Session* session) {
    if (session == nullptr) {
        return false;
    }
    std::lock_guard<std::mutex> surfaceLock(session->surfaceMutex);
    if (session->window == nullptr) {
        return false;
    }
    std::lock_guard<std::mutex> frameLock(session->frameMutex);
    if (session->currentFrame.empty()) {
        return false;
    }
    ANativeWindow_Buffer outBuf;
    if (ANativeWindow_lock(session->window, &outBuf, nullptr) != 0) {
        return false;
    }
    if (outBuf.bits == nullptr) {
        ANativeWindow_unlockAndPost(session->window);
        return false;
    }
    const int32_t copyW = std::min(session->targetW, outBuf.width);
    const int32_t copyH = std::min(session->targetH, outBuf.height);
    const size_t srcStride = static_cast<size_t>(session->targetW) * kBytesPerPixel;
    const size_t dstStride = static_cast<size_t>(outBuf.stride) * kBytesPerPixel;
    for (int32_t y = 0; y < copyH; ++y) {
        const uint8_t* src = session->currentFrame.data() + static_cast<size_t>(y) * srcStride;
        uint8_t* dst = static_cast<uint8_t*>(outBuf.bits) + static_cast<size_t>(y) * dstStride;
        std::memcpy(dst, src, static_cast<size_t>(copyW) * kBytesPerPixel);
    }
    ANativeWindow_unlockAndPost(session->window);
    return true;
}

// 解码下一帧 WebP 到 out；返回 kFinished 表示已到结尾且不允许循环。
DecodeStatus decodeNextWebpFrame(Session* session, std::vector<uint8_t>& out,
                                 int64_t* durationMs, bool* wrapped) {
    if (session == nullptr || session->webpDecoder == nullptr) {
        return DecodeStatus::kError;
    }
    if (!WebPAnimDecoderHasMoreFrames(session->webpDecoder)) {
        if (!session->allowLoop.load()) {
            return DecodeStatus::kFinished;
        }
        // 回绕：重置解复用器（该函数无返回值），时间戳基准同步归零。
        WebPAnimDecoderReset(session->webpDecoder);
        session->prevTs = 0;
        session->pendingWrapped = true;
    }
    uint8_t* buf = nullptr;
    int timestamp = 0;
    if (!WebPAnimDecoderGetNext(session->webpDecoder, &buf, &timestamp) || buf == nullptr) {
        return DecodeStatus::kError;
    }
    int64_t duration = static_cast<int64_t>(timestamp) - session->prevTs;
    if (duration < kMinFrameMs) {
        duration = kMinFrameMs;
    }
    session->prevTs = timestamp;

    if (out.size() != session->frameBytes) {
        // 仅在异常情况下兜底补齐；正常路径容量已在会话初始化时固定。
        out.assign(session->frameBytes, 0);
    }
    copy_or_downscale_rgba(buf, session->srcW, session->srcH, out.data(), session->targetW,
                           session->targetH);

    *durationMs = duration;
    *wrapped = session->pendingWrapped;
    session->pendingWrapped = false;
    return DecodeStatus::kOk;
}

// 解码下一帧 GIF（AImageDecoder）到 out；返回 kFinished 表示已到结尾且不允许循环。
DecodeStatus decodeNextGifFrame(Session* session, std::vector<uint8_t>& out,
                                int64_t* durationMs, bool* wrapped) {
    if (session == nullptr || session->decoder == nullptr || session->frameInfo == nullptr) {
        return DecodeStatus::kError;
    }
    bool didWrap = false;
    const int32_t advanceResult = gApi.advanceFrame(session->decoder);
    if (advanceResult == kDecoderFinished) {
        if (!session->allowLoop.load()) {
            return DecodeStatus::kFinished;
        }
        // rewind 之后解码器直接停在第 0 帧，无需再 advance 一次。
        if (gApi.rewind(session->decoder) != kDecoderOk) {
            return DecodeStatus::kError;
        }
        didWrap = true;
    } else if (advanceResult != kDecoderOk) {
        return DecodeStatus::kError;
    }

    const int64_t duration = frameDurationMs(session);
    if (session->gifCanvas.size() != session->frameBytes) {
        session->gifCanvas.assign(session->frameBytes, 0);
    }
    const size_t stride = static_cast<size_t>(session->targetW) * kBytesPerPixel;
    if (gApi.decodeImage(session->decoder, session->gifCanvas.data(), stride,
                         session->frameBytes) != kDecoderOk) {
        return DecodeStatus::kError;
    }
    if (out.size() != session->frameBytes) {
        out.assign(session->frameBytes, 0);
    }
    std::memcpy(out.data(), session->gifCanvas.data(), session->frameBytes);
    *durationMs = duration;
    *wrapped = didWrap;
    return DecodeStatus::kOk;
}

// 统一入口：按会话类型分发。
DecodeStatus decodeNextFrame(Session* session, std::vector<uint8_t>& out, int64_t* durationMs,
                             bool* wrapped) {
    if (session->isWebp) {
        return decodeNextWebpFrame(session, out, durationMs, wrapped);
    }
    return decodeNextGifFrame(session, out, durationMs, wrapped);
}

// 生产者线程主循环：提前解码后续帧填满环形队列。
void producerLoop(Session* session) {
    if (session == nullptr) {
        return;
    }
    for (;;) {
        int32_t skip = 0;
        {
            std::unique_lock<std::mutex> lock(session->queueMutex);
            session->queueCv.wait(lock, [session] {
                return session->stopRequested.load() ||
                       (!session->paused.load() && session->count < session->slotCapacity &&
                        !session->decoderReachedEnd);
            });
            if (session->stopRequested.load()) {
                return;
            }
            // 高帧率动图在 2x/3x 倍速下需要更快追帧：上限放宽至 3 帧，
            // 但仍避免一次连解过多帧把解码器堵死。
            skip = session->pendingSkip.exchange(0);
            if (skip < 0) {
                skip = 0;
            }
            if (skip > 3) {
                skip = 3;
            }
        }

        const int32_t tailIndex = [session] {
            std::lock_guard<std::mutex> lock(session->queueMutex);
            return session->tail;
        }();
        DecodedFrameSlot& dst = session->slots[static_cast<size_t>(tailIndex)];

        // 锁外解码：生产者在槽位未发布前独占 slots[tail]，消费者只碰 slots[head]。
        const int32_t steps = 1 + skip;
        bool haveFrame = false;
        bool isFinished = false;
        for (int32_t i = 0; i < steps; ++i) {
            int64_t duration = 0;
            bool wrapped = false;
            const DecodeStatus status = decodeNextFrame(session, dst.pixels, &duration, &wrapped);
            if (status == DecodeStatus::kError) {
                // 解码失败：投递终止哨兵帧，让 UI 停在当前帧而不是无限空转。
                dst.durationMs = 0;
                dst.wrapped = false;
                dst.finished = true;
                haveFrame = true;
                isFinished = true;
                break;
            }
            if (status == DecodeStatus::kFinished) {
                dst.durationMs = 0;
                dst.wrapped = false;
                dst.finished = true;
                haveFrame = true;
                isFinished = true;
                break;
            }
            if (i + 1 < steps) {
                // 中间帧只用于快进：被跳过帧的时长只做内部丢弃，
                // 绝不并入最终上屏帧的展示时长，否则会抵消倍速加速。
                haveFrame = false;
            } else {
                // dst.durationMs 始终等于当前上屏帧自身的规范化展示时长。
                dst.durationMs = static_cast<int32_t>(duration);
                dst.wrapped = wrapped;
                dst.finished = false;
                haveFrame = true;
            }
        }

        if (!haveFrame) {
            continue;
        }

        {
            std::lock_guard<std::mutex> lock(session->queueMutex);
            if (session->stopRequested.load()) {
                return;
            }
            if (session->count >= session->slotCapacity) {
                // 极端情况下容量被填满（消费者刚取走又被别的路径补上）：丢弃本次结果。
                continue;
            }
            session->tail = (session->tail + 1) % session->slotCapacity;
            ++session->count;
            if (isFinished) {
                session->decoderReachedEnd = true;
            }
            session->queueCv.notify_all();
        }
    }
}

// 消费者：从环形队列取一帧并上屏。返回 false 表示会话无效；hasFrame 通过 out[4] 表达。
void popAndPresent(Session* session, int32_t maxDropReady, int32_t out[5]) {
    int64_t skippedMs = 0;
    int32_t wrapped = 0;
    int32_t finished = 0;
    int32_t hasFrame = 0;
    int64_t currentMs = 0;

    {
        std::lock_guard<std::mutex> lock(session->queueMutex);
        if (session->count <= 0) {
            // 后台还没来得及解好：按落后缺口把快进需求（1..3 帧）交给生产者线程，
            // 绝不阻塞主线程。
            if (maxDropReady > 0) {
                int32_t gap = maxDropReady;
                if (gap < 1) {
                    gap = 1;
                }
                if (gap > 3) {
                    gap = 3;
                }
                session->pendingSkip.store(gap);
                session->queueCv.notify_all();
            }
            out[0] = 0;
            out[1] = 0;
            out[2] = 0;
            out[3] = 0;
            out[4] = 0;
            return;
        }

        int32_t drop = std::min(std::max(maxDropReady, 0), session->count - 1);
        if (maxDropReady > drop) {
            // 队列里的现成帧已被丢弃完，剩余缺口按 1..3 帧交给后台继续快进
            int32_t gap = maxDropReady - drop;
            if (gap < 1) {
                gap = 1;
            }
            if (gap > 3) {
                gap = 3;
            }
            session->pendingSkip.store(gap);
        }
        while (drop-- > 0) {
            DecodedFrameSlot& stale = session->slots[static_cast<size_t>(session->head)];
            skippedMs += stale.durationMs;
            if (stale.wrapped) {
                wrapped = 1;
            }
            session->head = (session->head + 1) % session->slotCapacity;
            --session->count;
        }

        DecodedFrameSlot& slot = session->slots[static_cast<size_t>(session->head)];
        if (slot.finished) {
            session->head = (session->head + 1) % session->slotCapacity;
            --session->count;
            session->decoderReachedEnd = true;
            finished = 1;
            hasFrame = 1;
            currentMs = session->currentMs;
            session->queueCv.notify_all();
        } else {
            if (slot.wrapped) {
                wrapped = 1;
            }
            {
                std::lock_guard<std::mutex> frameLock(session->frameMutex);
                // O(1) 指针交换：0 拷贝；旧缓冲留给生产者继续复用，不产生任何堆分配。
                session->currentFrame.swap(slot.pixels);
                session->currentMs = slot.durationMs;
                currentMs = session->currentMs;
            }
            session->head = (session->head + 1) % session->slotCapacity;
            --session->count;
            hasFrame = 1;
            // 立刻唤醒后台补解，保证环形队列始终是满的。
            session->queueCv.notify_all();
        }
    }

    if (finished == 0) {
        // 锁外推帧，避免持锁做 Surface 拷贝。
        presentCurrentFrame(session);
    }

    out[0] = static_cast<int32_t>(std::min<int64_t>(currentMs, INT32_MAX));
    out[1] = static_cast<int32_t>(std::min<int64_t>(skippedMs, INT32_MAX));
    out[2] = wrapped;
    out[3] = finished;
    out[4] = hasFrame;
}

// 释放会话内所有资源（window / 解码器 / mmap / fd）。调用前必须已 join 生产者线程。
void releaseSessionResources(Session* session) {
    if (session == nullptr) {
        return;
    }
    if (session->window != nullptr) {
        ANativeWindow_release(session->window);
        session->window = nullptr;
    }
    if (session->webpDecoder != nullptr) {
        WebPAnimDecoderDelete(session->webpDecoder);
        session->webpDecoder = nullptr;
    }
    if (session->mapped != nullptr) {
        munmap(const_cast<uint8_t*>(session->mapped), session->mappedSize);
        session->mapped = nullptr;
        session->mappedSize = 0;
    }
    if (session->frameInfo != nullptr) {
        gApi.frameInfoDelete(session->frameInfo);
        session->frameInfo = nullptr;
    }
    if (session->decoder != nullptr) {
        gApi.deleteDecoder(session->decoder);
        session->decoder = nullptr;
    }
    if (session->fd >= 0) {
        close(session->fd);
        session->fd = -1;
    }
}

// 初始化环形队列与 currentFrame；失败或超出安全像素上限返回 false，严禁异常跨过 JNI 边界。
bool initQueue(Session* session) {
    constexpr size_t kMaxSingleFrameBytes = 64u * 1024u * 1024u; // 64MB (~4096x4096 RGBA)
    if (session == nullptr || session->targetW <= 0 || session->targetH <= 0) {
        return false;
    }
    const uint64_t width = static_cast<uint64_t>(session->targetW);
    const uint64_t height = static_cast<uint64_t>(session->targetH);
    const uint64_t totalBytes = width * height * static_cast<uint64_t>(kBytesPerPixel);
    if (totalBytes == 0 || totalBytes > kMaxSingleFrameBytes) {
        return false;
    }
    session->frameBytes = static_cast<size_t>(totalBytes);
    // 单帧 <= 8MB 放 3 槽，否则放 2 槽，控制内存峰值。
    session->slotCapacity = session->frameBytes <= kSlotCapacityThresholdBytes ? 3 : 2;
    try {
        session->slots.clear();
        session->slots.resize(static_cast<size_t>(session->slotCapacity));
        for (auto& slot : session->slots) {
            slot.pixels.assign(session->frameBytes, 0);
            slot.durationMs = 0;
            slot.wrapped = false;
            slot.finished = false;
        }
        session->head = 0;
        session->tail = 0;
        session->count = 0;
        session->decoderReachedEnd = false;
        session->currentFrame.assign(session->frameBytes, 0);
        session->currentMs = 0;
        return true;
    } catch (const std::bad_alloc&) {
        session->slots.clear();
        session->currentFrame.clear();
        return false;
    } catch (...) {
        session->slots.clear();
        session->currentFrame.clear();
        return false;
    }
}

// 根据源尺寸与上限计算目标尺寸（仅当明显缩小且最小边 >= 16 时才降采样）。
void computeTargetSize(int32_t srcW, int32_t srcH, int32_t maxDimension, int32_t* outW,
                       int32_t* outH) {
    int32_t targetW = srcW;
    int32_t targetH = srcH;
    const int32_t maxSide = std::max(srcW, srcH);
    if (maxDimension > 0 && maxSide > maxDimension) {
        const double scale = static_cast<double>(maxDimension) / static_cast<double>(maxSide);
        if (scale < kDownscaleThreshold) {
            int32_t scaledW = static_cast<int32_t>(std::lround(srcW * scale));
            int32_t scaledH = static_cast<int32_t>(std::lround(srcH * scale));
            scaledW = std::max<int32_t>(scaledW, 1);
            scaledH = std::max<int32_t>(scaledH, 1);
            if (std::min(scaledW, scaledH) >= kMinDownscaleSide) {
                targetW = scaledW;
                targetH = scaledH;
            }
        }
    }
    *outW = targetW;
    *outH = targetH;
}

// 启动生产者线程；失败时保持可用（只是没有预解码）。
void startProducer(Session* session) {
    try {
        session->producerThread = std::thread(producerLoop, session);
    } catch (...) {
        // 线程创建失败：不影响首帧显示，消费者会得到 hasFrame = 0。
    }
}

// ---------------------------------------------------------------------------
// WebP 会话创建：mmap 零拷贝 + WebPAnimDecoder（内部多线程 / NEON）。
// 静态 WebP 返回 0，交回 Flutter 静图管线。
// ---------------------------------------------------------------------------
jlong createWebpSession(int fd, int32_t maxDimension, bool initialPlaying, jintArray outMeta,
                        JNIEnv* env) {
    struct stat fileStat;
    if (fstat(fd, &fileStat) != 0 || fileStat.st_size <= 0) {
        close(fd);
        return 0;
    }
    const size_t fileSize = static_cast<size_t>(fileStat.st_size);
    void* mapped = mmap(nullptr, fileSize, PROT_READ, MAP_PRIVATE, fd, 0);
    if (mapped == MAP_FAILED || mapped == nullptr) {
        close(fd);
        return 0;
    }

    WebPData webpData;
    webpData.bytes = static_cast<const uint8_t*>(mapped);
    webpData.size = fileSize;

    WebPAnimDecoderOptions options;
    if (!WebPAnimDecoderOptionsInit(&options)) {
        munmap(mapped, fileSize);
        close(fd);
        return 0;
    }
    // MODE_rgbA：直接输出预乘 alpha，与 Android Surface 的 RGBA_8888 一致。
    options.color_mode = MODE_rgbA;
    // 打开 libwebp 内部多线程解码（EhViewer 同款）。
    options.use_threads = 1;

    WebPAnimDecoder* webpDecoder = WebPAnimDecoderNew(&webpData, &options);
    if (webpDecoder == nullptr) {
        munmap(mapped, fileSize);
        close(fd);
        return 0;
    }

    WebPAnimInfo info;
    std::memset(&info, 0, sizeof(info));
    if (!WebPAnimDecoderGetInfo(webpDecoder, &info)) {
        WebPAnimDecoderDelete(webpDecoder);
        munmap(mapped, fileSize);
        close(fd);
        return 0;
    }
    // 单帧或尺寸非法：不是动图，交回 Flutter 静图管线。
    if (info.frame_count <= 1 || info.canvas_width == 0 || info.canvas_height == 0) {
        WebPAnimDecoderDelete(webpDecoder);
        munmap(mapped, fileSize);
        close(fd);
        return 0;
    }

    Session* session = new (std::nothrow) Session();
    if (session == nullptr) {
        WebPAnimDecoderDelete(webpDecoder);
        munmap(mapped, fileSize);
        close(fd);
        return 0;
    }
    session->isWebp = true;
    session->webpDecoder = webpDecoder;
    session->webpData = webpData;
    session->mapped = static_cast<const uint8_t*>(mapped);
    session->mappedSize = fileSize;
    session->fd = fd;  // fd 必须保留到 WebPAnimDecoderDelete / munmap 之后
    session->srcW = static_cast<int32_t>(info.canvas_width);
    session->srcH = static_cast<int32_t>(info.canvas_height);

    int32_t targetW = 0;
    int32_t targetH = 0;
    computeTargetSize(session->srcW, session->srcH, maxDimension, &targetW, &targetH);
    session->targetW = targetW;
    session->targetH = targetH;

    // WebP 的 loop_count == 0 表示无限循环；loop_count == 1 表示只播 1 次（额外重复 0 次）。
    session->repeatCount =
        info.loop_count == 0 ? -1 : static_cast<int32_t>(info.loop_count - 1);

    if (!initQueue(session)) {
        releaseSessionResources(session);
        delete session;
        return 0;
    }

    // ---- 首帧同步解码：保证 attachSurface 之后立即可显示 ----
    uint8_t* firstBuf = nullptr;
    int firstTs = 0;
    if (!WebPAnimDecoderHasMoreFrames(webpDecoder) ||
        !WebPAnimDecoderGetNext(webpDecoder, &firstBuf, &firstTs) || firstBuf == nullptr) {
        releaseSessionResources(session);
        delete session;
        return 0;
    }
    session->prevTs = firstTs;
    {
        std::lock_guard<std::mutex> frameLock(session->frameMutex);
        copy_or_downscale_rgba(firstBuf, session->srcW, session->srcH,
                               session->currentFrame.data(), session->targetW, session->targetH);
    }

    // 按初始播放状态设置后台预解码休眠标志：待命预加载页只保首帧，0% CPU 占用。
    session->paused.store(!initialPlaying);

    // WebPAnimDecoderGetNext 返回的 timestamp 即为当前帧的结束时刻，故第 0 帧时长就是 firstTs。
    int64_t firstFrameMs = firstTs >= kMinFrameMs ? static_cast<int64_t>(firstTs) : kMinFrameMs;
    // 仅初始即播放的页同步预解第 1 帧进队列头；待命页留给真正上屏后由后台线程补满。
    if (initialPlaying) {
        int64_t duration = 0;
        bool wrapped = false;
        DecodedFrameSlot& firstSlot = session->slots[0];
        if (decodeNextWebpFrame(session, firstSlot.pixels, &duration, &wrapped) ==
            DecodeStatus::kOk) {
            firstSlot.durationMs = static_cast<int32_t>(duration);
            firstSlot.wrapped = wrapped;
            firstSlot.finished = false;
            session->tail = 1 % session->slotCapacity;
            session->count = 1;
        }
    }
    session->currentMs = firstFrameMs;

    const jint meta[6] = {static_cast<jint>(session->srcW),
                          static_cast<jint>(session->srcH),
                          static_cast<jint>(session->targetW),
                          static_cast<jint>(session->targetH),
                          static_cast<jint>(session->repeatCount),
                          static_cast<jint>(firstFrameMs)};
    env->SetIntArrayRegion(outMeta, 0, 6, meta);

    // 立刻启动后台预解码线程，填满环形队列（第 2、3 帧）。
    startProducer(session);
    return reinterpret_cast<jlong>(session);
}

// ---------------------------------------------------------------------------
// GIF 会话创建：AImageDecoder（仅 API 31+，符号由 dlsym 动态解析）。
// ---------------------------------------------------------------------------
jlong createGifSession(int fd, int32_t maxDimension, bool initialPlaying, jintArray outMeta,
                       JNIEnv* env) {
    if (!ensureDecoderApi()) {
        close(fd);
        return 0;
    }

    AImageDecoder* decoder = nullptr;
    const int createResult = gApi.createFromFd(fd, &decoder);
    if (decoder == nullptr || createResult != kDecoderOk) {
        if (decoder != nullptr) {
            gApi.deleteDecoder(decoder);
        }
        close(fd);
        return 0;
    }

    const AImageDecoderHeaderInfo* header = gApi.getHeaderInfo(decoder);
    if (header == nullptr) {
        gApi.deleteDecoder(decoder);
        close(fd);
        return 0;
    }

    const int32_t srcW = gApi.headerGetWidth(header);
    const int32_t srcH = gApi.headerGetHeight(header);
    const bool isAnimated = gApi.isAnimated(decoder);
    // 静态图或尺寸非法都不交给原生播放。
    if (!isAnimated || srcW <= 0 || srcH <= 0) {
        gApi.deleteDecoder(decoder);
        close(fd);
        return 0;
    }

    Session* session = new (std::nothrow) Session();
    if (session == nullptr) {
        gApi.deleteDecoder(decoder);
        close(fd);
        return 0;
    }
    session->isWebp = false;
    session->decoder = decoder;
    session->fd = fd;  // fd 必须保留到 AImageDecoder_delete 之后才能关闭
    session->srcW = srcW;
    session->srcH = srcH;

    int32_t targetW = 0;
    int32_t targetH = 0;
    computeTargetSize(srcW, srcH, maxDimension, &targetW, &targetH);

    // 固定输出 RGBA_8888，方便直接拷贝到 Surface。
    if (gApi.setAndroidBitmapFormat(decoder, kBitmapFormatRgba8888) != kDecoderOk) {
        releaseSessionResources(session);
        delete session;
        return 0;
    }
    // 缩放交给系统解码器完成，后续无需 CPU 重采样。
    if (targetW != srcW || targetH != srcH) {
        if (gApi.setTargetSize(decoder, targetW, targetH) != kDecoderOk) {
            targetW = srcW;
            targetH = srcH;
        }
    }
    session->targetW = targetW;
    session->targetH = targetH;

    session->frameInfo = gApi.frameInfoCreate();
    if (session->frameInfo == nullptr) {
        releaseSessionResources(session);
        delete session;
        return 0;
    }

    if (!initQueue(session)) {
        releaseSessionResources(session);
        delete session;
        return 0;
    }

    // ---- 首帧同步解码（先解入独立 gifCanvas 保持局部更新合成连续性，再拷贝给 currentFrame）----
    const int64_t firstFrameMs = frameDurationMs(session);
    session->gifCanvas.assign(session->frameBytes, 0);
    {
        const size_t stride = static_cast<size_t>(session->targetW) * kBytesPerPixel;
        if (gApi.decodeImage(session->decoder, session->gifCanvas.data(), stride,
                             session->frameBytes) != kDecoderOk) {
            releaseSessionResources(session);
            delete session;
            return 0;
        }
        std::lock_guard<std::mutex> frameLock(session->frameMutex);
        std::memcpy(session->currentFrame.data(), session->gifCanvas.data(), session->frameBytes);
    }
    session->currentMs = firstFrameMs;

    int32_t repeatCount = gApi.getRepeatCount(session->decoder);
    // INT32_MAX 表示无限循环，统一转成 -1；负错误码兜底为 -1。
    if (repeatCount == INT32_MAX || repeatCount < 0) {
        repeatCount = -1;
    }
    session->repeatCount = repeatCount;

    const jint meta[6] = {static_cast<jint>(session->srcW),
                          static_cast<jint>(session->srcH),
                          static_cast<jint>(session->targetW),
                          static_cast<jint>(session->targetH),
                          static_cast<jint>(session->repeatCount),
                          static_cast<jint>(firstFrameMs)};
    env->SetIntArrayRegion(outMeta, 0, 6, meta);

    // 按初始播放状态设置休眠标志，待命页不跑后台解码。
    session->paused.store(!initialPlaying);
    // 立刻启动后台预解码线程（若 paused=true 会立即挂起等待唤醒）。
    startProducer(session);
    return reinterpret_cast<jlong>(session);
}

}  // namespace

extern "C" {

// so 加载成功即视为支持：libwebp 覆盖 Android 7+ 全部版本，动态 WebP 无需 API 31。
// GIF 在 < API 31 时由 nativeCreate 返回 0，自动回退 Flutter 侧解码。
JNIEXPORT jboolean JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeIsSupported(
    JNIEnv* /*env*/, jclass /*clazz*/) {
    return JNI_TRUE;
}

JNIEXPORT jlong JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeCreate(
    JNIEnv* env, jclass /*clazz*/, jstring filePath, jint maxDimension, jboolean initialPlaying,
    jintArray outMeta) {
    if (env == nullptr || filePath == nullptr || outMeta == nullptr) {
        return 0;
    }
    if (env->GetArrayLength(outMeta) < 6) {
        return 0;
    }

    const char* path = env->GetStringUTFChars(filePath, nullptr);
    if (path == nullptr) {
        return 0;
    }
    // O_CLOEXEC 防止 fd 泄漏给子进程。
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    env->ReleaseStringUTFChars(filePath, path);
    if (fd < 0) {
        return 0;
    }

    // ---- WebP 快速头检测：前 12 字节必须是 "RIFF" + 4 字节长度 + "WEBP" ----
    uint8_t header[12];
    std::memset(header, 0, sizeof(header));
    const ssize_t headerRead = pread(fd, header, sizeof(header), 0);
    const bool isWebp = headerRead >= static_cast<ssize_t>(sizeof(header)) &&
                        std::memcmp(header, "RIFF", 4) == 0 &&
                        std::memcmp(header + 8, "WEBP", 4) == 0;

    // 释放所有权明确交由 createWebpSession / createGifSession 内部负责，避免双重 close(fd)。
    const bool playNow = (initialPlaying == JNI_TRUE);
    jlong handle = 0;
    if (isWebp) {
        // 动态 WebP：libwebp 路径，与系统版本无关。
        handle = createWebpSession(fd, maxDimension, playNow, outMeta, env);
    } else {
        // GIF 等其它格式：AImageDecoder 动态路径；API < 31 或符号缺失直接返回 0。
        handle = createGifSession(fd, maxDimension, playNow, outMeta, env);
    }
    return handle;
}

JNIEXPORT jboolean JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeAttachSurface(
    JNIEnv* env, jclass /*clazz*/, jlong handle, jobject surface) {
    Session* session = fromHandle(handle);
    if (session == nullptr) {
        return JNI_FALSE;
    }

    std::lock_guard<std::mutex> lock(session->surfaceMutex);
    // 先释放旧窗口，避免 Surface 被销毁后继续持有。
    if (session->window != nullptr) {
        ANativeWindow_release(session->window);
        session->window = nullptr;
    }
    if (surface == nullptr) {
        return JNI_TRUE;
    }
    ANativeWindow* window = ANativeWindow_fromSurface(env, surface);
    if (window == nullptr) {
        return JNI_FALSE;
    }
    // 缓冲区几何尺寸与解码目标尺寸保持一致，格式为 RGBA_8888。
    ANativeWindow_setBuffersGeometry(window, session->targetW, session->targetH,
                                     WINDOW_FORMAT_RGBA_8888);
    session->window = window;
    return JNI_TRUE;
}

JNIEXPORT jboolean JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativePresentCurrentFrame(
    JNIEnv* /*env*/, jclass /*clazz*/, jlong handle) {
    Session* session = fromHandle(handle);
    if (session == nullptr) {
        return JNI_FALSE;
    }
    // 直接把 currentFrame 重画到 Surface：切后台/重建 Surface 时不会黑屏。
    return presentCurrentFrame(session) ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT void JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeSetPlaybackControl(
    JNIEnv* /*env*/, jclass /*clazz*/, jlong handle, jboolean playing, jboolean allowLoop) {
    Session* session = fromHandle(handle);
    if (session == nullptr) {
        return;
    }
    // 暂停时后台解码线程立刻挂起省电，恢复时瞬间唤醒继续预解。
    session->paused.store(playing == JNI_FALSE);
    session->allowLoop.store(allowLoop == JNI_TRUE);
    session->queueCv.notify_all();
}

JNIEXPORT jboolean JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativePopAndPresent(
    JNIEnv* env, jclass /*clazz*/, jlong handle, jint maxDropReady, jintArray outResult) {
    Session* session = fromHandle(handle);
    if (session == nullptr || outResult == nullptr || env == nullptr) {
        return JNI_FALSE;
    }
    if (env->GetArrayLength(outResult) < 5) {
        return JNI_FALSE;
    }

    int32_t result[5] = {0, 0, 0, 0, 0};
    popAndPresent(session, maxDropReady, result);

    const jint out[5] = {static_cast<jint>(result[0]), static_cast<jint>(result[1]),
                         static_cast<jint>(result[2]), static_cast<jint>(result[3]),
                         static_cast<jint>(result[4])};
    env->SetIntArrayRegion(outResult, 0, 5, out);
    return JNI_TRUE;
}

// 兼容旧接口：语义已升级为「非阻塞取一帧并上屏」，内部复用环形队列。
JNIEXPORT jboolean JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeAdvanceAndDecode(
    JNIEnv* env, jclass /*clazz*/, jlong handle, jint skipFrames, jboolean allowLoop,
    jintArray outResult) {
    Session* session = fromHandle(handle);
    if (session == nullptr || outResult == nullptr || env == nullptr) {
        return JNI_FALSE;
    }
    if (env->GetArrayLength(outResult) < 4) {
        return JNI_FALSE;
    }

    session->allowLoop.store(allowLoop == JNI_TRUE);
    if (skipFrames > 0) {
        session->pendingSkip.store(1);
    }
    session->queueCv.notify_all();

    int32_t result[5] = {0, 0, 0, 0, 0};
    popAndPresent(session, skipFrames > 0 ? 1 : 0, result);

    const jint out[4] = {static_cast<jint>(result[0]), static_cast<jint>(result[1]),
                         static_cast<jint>(result[2]), static_cast<jint>(result[3])};
    env->SetIntArrayRegion(outResult, 0, 4, out);
    return JNI_TRUE;
}

JNIEXPORT void JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeDestroy(
    JNIEnv* /*env*/, jclass /*clazz*/, jlong handle) {
    Session* session = fromHandle(handle);
    if (session == nullptr) {
        return;
    }
    // 1) 通知并等待生产者线程彻底退出（避免析构期间仍访问 slots / 解码器）。
    session->stopRequested.store(true);
    session->queueCv.notify_all();
    if (session->producerThread.joinable()) {
        session->producerThread.join();
    }
    // 2) 再按序释放 window -> 解码器 -> mmap -> fd。
    releaseSessionResources(session);
    // 3) 最后销毁会话。
    delete session;
}

}  // extern "C"
