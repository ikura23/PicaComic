cmake_minimum_required(VERSION 3.10)

# 仅供 Dart VM 离线测试加载 flutter_qjs 的 FFI 动态库。
# 复用锁定在 pubspec.lock / package_config.json 中的插件源码，不引入额外依赖。
set(FLUTTER_QJS_DIR "" CACHE PATH "flutter_qjs 包根目录（由 CI 从 package_config.json 读取）")
if(NOT FLUTTER_QJS_DIR)
  message(FATAL_ERROR "请通过 -DFLUTTER_QJS_DIR=<flutter_qjs 包根目录> 指定插件源码路径")
endif()
if(NOT EXISTS "${FLUTTER_QJS_DIR}/cxx/quickjs.cmake"
   OR NOT EXISTS "${FLUTTER_QJS_DIR}/cxx/ffi.cpp"
   OR NOT EXISTS "${FLUTTER_QJS_DIR}/cxx/quickjs-ng/quickjs.c")
  message(FATAL_ERROR "flutter_qjs 源码不完整：${FLUTTER_QJS_DIR}")
endif()

include("${FLUTTER_QJS_DIR}/cxx/quickjs.cmake")
target_compile_options(quickjs PRIVATE "-fPIC")

set(PROJECT_NAME "flutter_qjs")
project(${PROJECT_NAME} LANGUAGES CXX)

set(PLUGIN_NAME "${PROJECT_NAME}_plugin")

# Dart 侧通过 DynamicLibrary.open('libflutter_qjs_plugin.so') 加载该目标。
add_library(${PLUGIN_NAME} SHARED
  "${FLUTTER_QJS_DIR}/cxx/ffi.cpp"
)

target_compile_features(${PLUGIN_NAME} PUBLIC cxx_std_17)
set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_link_libraries(${PLUGIN_NAME} PRIVATE quickjs)

find_package(Threads REQUIRED)
target_link_libraries(${PLUGIN_NAME} PRIVATE Threads::Threads ${CMAKE_DL_LIBS} m)
