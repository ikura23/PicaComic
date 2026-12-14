// 动图解码器 JNI 实现（供 NativeAnimatedDecoder 调用）。
//
// 注意：AImageDecoder 多帧动画系列接口是 Android 12（API 31）才加入 NDK 的。
// 为了保持 minSdk = 24 的兼容性，本文件不直接引用这些符号（否则低版本系统
// 在加载 so 时就会因缺少符号而失败），而是先判断系统 API 级别，再通过
// dlopen("libjnigraphics.so") + dlsym 在运行时动态解析。

#include <jni.h>

#include <android/api-level.h>
#include <android/native_window.h>
#include <android/native_window_jni.h>

#include <dlfcn.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <climits>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <new>

namespace {

// AImageDecoder 相关不透明句柄：这里自行前置声明，不包含官方头文件，
// 从而彻底避免编译期/链接期对 API 30 符号的静态依赖。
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

// 一次动图播放会话（nativeCreate 返回的句柄指向它）。
struct Session {
    AImageDecoder* decoder = nullptr;
    AImageDecoderFrameInfo* frameInfo = nullptr;
    ANativeWindow* window = nullptr;
    uint8_t* frameBuffer = nullptr;
    int fd = -1;
    int32_t srcW = 0;
    int32_t srcH = 0;
    int32_t targetW = 0;
    int32_t targetH = 0;
    int32_t repeatCount = 0;
    int64_t currentMs = 0;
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

// 把 frameBuffer 的内容推到 Surface。按 outBuf.stride * 4 逐行拷贝。
bool presentFrame(Session* session) {
    if (session == nullptr || session->window == nullptr || session->frameBuffer == nullptr) {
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
        const uint8_t* src = session->frameBuffer + static_cast<size_t>(y) * srcStride;
        uint8_t* dst = static_cast<uint8_t*>(outBuf.bits) + static_cast<size_t>(y) * dstStride;
        std::memcpy(dst, src, static_cast<size_t>(copyW) * kBytesPerPixel);
    }
    ANativeWindow_unlockAndPost(session->window);
    return true;
}

// 解码当前帧到复用的 frameBuffer。
bool decodeCurrentFrame(Session* session) {
    if (session == nullptr || session->frameBuffer == nullptr) {
        return false;
    }
    const size_t stride = static_cast<size_t>(session->targetW) * kBytesPerPixel;
    const size_t size = stride * static_cast<size_t>(session->targetH);
    return gApi.decodeImage(session->decoder, session->frameBuffer, stride, size) == kDecoderOk;
}

// 释放会话内所有资源（含 fd 的关闭）。
void releaseSession(Session* session) {
    if (session == nullptr) {
        return;
    }
    if (session->window != nullptr) {
        ANativeWindow_release(session->window);
        session->window = nullptr;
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
    delete[] session->frameBuffer;
    session->frameBuffer = nullptr;
}

}  // namespace

extern "C" {

JNIEXPORT jboolean JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeIsSupported(
    JNIEnv* /*env*/, jclass /*clazz*/) {
    // 低版本系统直接返回 false，调用方回退到纯 Java/Kotlin 解码。
    return ensureDecoderApi() ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jlong JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeCreate(
    JNIEnv* env, jclass /*clazz*/, jstring filePath, jint maxDimension, jintArray outMeta) {
    if (!ensureDecoderApi() || filePath == nullptr || outMeta == nullptr) {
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
    session->decoder = decoder;
    session->fd = fd;  // fd 必须保留到 AImageDecoder_delete 之后才能关闭
    session->srcW = srcW;
    session->srcH = srcH;

    // 目标尺寸：默认等于源尺寸。
    int32_t targetW = srcW;
    int32_t targetH = srcH;
    const int32_t maxSide = std::max(srcW, srcH);
    if (maxDimension > 0 && maxSide > maxDimension) {
        const double scale = static_cast<double>(maxDimension) / static_cast<double>(maxSide);
        // 缩得太少（>= 85%）不值得重采样，直接放弃。
        if (scale < kDownscaleThreshold) {
            int32_t scaledW = static_cast<int32_t>(std::lround(srcW * scale));
            int32_t scaledH = static_cast<int32_t>(std::lround(srcH * scale));
            scaledW = std::max<int32_t>(scaledW, 1);
            scaledH = std::max<int32_t>(scaledH, 1);
            // 最小边不足 16 时放大没有意义，回退原尺寸。
            if (std::min(scaledW, scaledH) >= kMinDownscaleSide) {
                if (gApi.setTargetSize(decoder, scaledW, scaledH) == kDecoderOk) {
                    targetW = scaledW;
                    targetH = scaledH;
                }
            }
        }
    }
    session->targetW = targetW;
    session->targetH = targetH;

    // 固定输出 RGBA_8888，方便直接拷贝到 Surface。
    if (gApi.setAndroidBitmapFormat(decoder, kBitmapFormatRgba8888) != kDecoderOk) {
        releaseSession(session);
        delete session;
        return 0;
    }

    session->frameInfo = gApi.frameInfoCreate();
    if (session->frameInfo == nullptr) {
        releaseSession(session);
        delete session;
        return 0;
    }

    const size_t bufferSize =
        static_cast<size_t>(targetW) * static_cast<size_t>(targetH) * kBytesPerPixel;
    session->frameBuffer = new (std::nothrow) uint8_t[bufferSize];
    if (session->frameBuffer == nullptr) {
        releaseSession(session);
        delete session;
        return 0;
    }

    // 首帧时长
    const int64_t firstFrameMs = frameDurationMs(session);
    session->currentMs = firstFrameMs;

    // 先把首帧解出来，保证 attachSurface 之后立即可显示。
    if (!decodeCurrentFrame(session)) {
        releaseSession(session);
        delete session;
        return 0;
    }

    int32_t repeatCount = gApi.getRepeatCount(decoder);
    // INT32_MAX 表示无限循环，统一转成 -1；负错误码兜底为 -1。
    if (repeatCount == INT32_MAX || repeatCount < 0) {
        repeatCount = -1;
    }
    session->repeatCount = repeatCount;

    const jint meta[6] = {static_cast<jint>(srcW),       static_cast<jint>(srcH),
                          static_cast<jint>(targetW),    static_cast<jint>(targetH),
                          static_cast<jint>(repeatCount), static_cast<jint>(firstFrameMs)};
    env->SetIntArrayRegion(outMeta, 0, 6, meta);

    return reinterpret_cast<jlong>(session);
}

JNIEXPORT jboolean JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeAttachSurface(
    JNIEnv* env, jclass /*clazz*/, jlong handle, jobject surface) {
    Session* session = fromHandle(handle);
    if (session == nullptr) {
        return JNI_FALSE;
    }

    // 先释放旧窗口，避免 Surface 被销毁后继续持有。
    if (session->window != nullptr) {
        ANativeWindow_release(session->window);
        session->window = nullptr;
    }

    if (surface == nullptr) {
        return JNI_TRUE;
    }

    session->window = ANativeWindow_fromSurface(env, surface);
    if (session->window == nullptr) {
        return JNI_FALSE;
    }
    // 缓冲区几何尺寸与解码目标尺寸保持一致，格式为 RGBA_8888。
    ANativeWindow_setBuffersGeometry(session->window, session->targetW, session->targetH,
                                     WINDOW_FORMAT_RGBA_8888);
    return JNI_TRUE;
}

JNIEXPORT jboolean JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativePresentCurrentFrame(
    JNIEnv* /*env*/, jclass /*clazz*/, jlong handle) {
    Session* session = fromHandle(handle);
    if (session == nullptr) {
        return JNI_FALSE;
    }
    return presentFrame(session) ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jboolean JNICALL
Java_com_github_pacalini_pica_1comic_animated_NativeAnimatedDecoder_nativeAdvanceAndDecode(
    JNIEnv* env, jclass /*clazz*/, jlong handle, jint skipFrames, jboolean allowLoop,
    jintArray outResult) {
    Session* session = fromHandle(handle);
    if (session == nullptr || outResult == nullptr) {
        return JNI_FALSE;
    }
    if (env->GetArrayLength(outResult) < 4) {
        return JNI_FALSE;
    }

    // 至少推进 1 帧，skipFrames 为负按 0 处理。
    const int32_t steps = 1 + (skipFrames > 0 ? skipFrames : 0);
    int32_t wrapped = 0;
    int32_t finished = 0;
    int64_t currentMs = 0;
    int64_t skippedMs = 0;
    bool prevFinished = false;

    for (int32_t i = 0; i < steps; ++i) {
        const bool isLast = (i == steps - 1);
        const int32_t result = gApi.advanceFrame(session->decoder);

        if (result == kDecoderFinished) {
            if (prevFinished) {
                // 连续两次读到结尾：单帧图，无法继续循环。
                finished = 1;
                break;
            }
            prevFinished = true;
            if (!allowLoop) {
                // 不循环：保留末帧，标记结束。
                finished = 1;
                break;
            }
            wrapped = 1;
            if (gApi.rewind(session->decoder) != kDecoderOk) {
                finished = 1;
                break;
            }
            // rewind 后回到第 0 帧，重新取一次时长；若后面还有跳过步骤，需先解码第 0 帧保证局部合成正确。
            const int64_t ms = frameDurationMs(session);
            if (isLast) {
                currentMs = ms;
            } else {
                if (!decodeCurrentFrame(session)) {
                    return JNI_FALSE;
                }
                skippedMs += ms;
            }
            continue;
        }

        if (result != kDecoderOk) {
            // 解码器返回错误，本帧无法推进。
            return JNI_FALSE;
        }

        prevFinished = false;
        const int64_t ms = frameDurationMs(session);
        if (isLast) {
            currentMs = ms;
        } else {
            // 为保证 GIF/WebP 透明局部更新与 DISPOSE_OP 零残影，
            // 跳过的展示帧仍在 CPU 缓冲中合成，仅跳过昂贵的 GPU Surface 拷贝与提交。
            if (!decodeCurrentFrame(session)) {
                return JNI_FALSE;
            }
            skippedMs += ms;
        }
    }

    if (!finished) {
        // 只有最终帧才真正解码并推送 Surface。
        if (!decodeCurrentFrame(session)) {
            return JNI_FALSE;
        }
        presentFrame(session);
    }

    session->currentMs = currentMs;

    const jint out[4] = {static_cast<jint>(currentMs), static_cast<jint>(skippedMs),
                         static_cast<jint>(wrapped), static_cast<jint>(finished)};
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
    // 释放 window、frameInfo、decoder，关闭 fd，最后销毁会话。
    releaseSession(session);
    delete session;
}

}  // extern "C"
