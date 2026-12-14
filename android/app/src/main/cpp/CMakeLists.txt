cmake_minimum_required(VERSION 3.22.1)
project(pica_animated_decoder LANGUAGES CXX)

add_library(pica_animated_decoder SHARED animated_decoder_jni.cpp)

target_compile_options(pica_animated_decoder PRIVATE -O3 -fvisibility=hidden -std=c++17)

target_link_libraries(pica_animated_decoder android log dl)
