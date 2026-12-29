cmake_minimum_required(VERSION 3.18.1)
project("flutter_whisper_jni" C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Path ke third_party/whisper.cpp dari android/src/main/cpp/
set(WHISPER_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../../third_party/whisper.cpp")

set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(BUILD_SHARED_LIBS ON CACHE BOOL "" FORCE)

add_subdirectory("${WHISPER_DIR}" "${CMAKE_CURRENT_BINARY_DIR}/whisper_build")

add_library(whisper_jni SHARED
    whisper_jni.cpp
)

target_include_directories(whisper_jni PRIVATE
    "${WHISPER_DIR}/include"
    "${WHISPER_DIR}/ggml/include"
    "${CMAKE_CURRENT_SOURCE_DIR}"
)

target_link_libraries(whisper_jni
    whisper
    ggml
    ggml-cpu
    log
    android
)
