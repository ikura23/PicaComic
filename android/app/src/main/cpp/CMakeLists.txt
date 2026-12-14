cmake_minimum_required(VERSION 3.22.1)
# 必须同时声明 C 与 CXX：libwebp 的源码是纯 C，缺少 C 语言会导致 FetchContent 编译失败。
project(pica_animated_decoder LANGUAGES C CXX)

include(FetchContent)
# 完全对齐 EhViewer 实测配置：libwebp v1.6.0（WebP 专用，仅取解码/解复用所需子集）。
FetchContent_Declare(
    libwebp
    GIT_REPOSITORY https://github.com/webmproject/libwebp.git
    GIT_TAG v1.6.0
    GIT_SHALLOW 1
)
set(WEBP_BUILD_ANIM_UTILS OFF CACHE BOOL "" FORCE)
set(WEBP_BUILD_CWEBP OFF CACHE BOOL "" FORCE)
set(WEBP_BUILD_DWEBP OFF CACHE BOOL "" FORCE)
set(WEBP_BUILD_VWEBP OFF CACHE BOOL "" FORCE)
set(WEBP_BUILD_WEBPINFO OFF CACHE BOOL "" FORCE)
set(WEBP_BUILD_LIBWEBPMUX OFF CACHE BOOL "" FORCE)
set(WEBP_BUILD_EXTRAS OFF CACHE BOOL "" FORCE)
set(WEBP_ENABLE_SWAP_16BIT_CSP ON CACHE BOOL "" FORCE)

# API 23+ 强制启用 NEON，关闭多余运行时探测（对齐 EhViewer）。
unset(ANDROID)
FetchContent_MakeAvailable(libwebp)
if (CMAKE_SYSTEM_NAME STREQUAL "Android")
    set(ANDROID 1)
endif ()

add_library(pica_animated_decoder SHARED animated_decoder_jni.cpp)

target_compile_options(pica_animated_decoder PRIVATE -O3 -fvisibility=hidden -std=c++17)

target_link_libraries(pica_animated_decoder PRIVATE webp webpdemux android log dl)
