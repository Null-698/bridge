cmake_minimum_required(VERSION 3.22)
project(BridgeOpus LANGUAGES C)

include(FetchContent)
if(POLICY CMP0135)
    cmake_policy(SET CMP0135 NEW)
endif()

set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(OPUS_BUILD_PROGRAMS OFF CACHE BOOL "" FORCE)
set(OPUS_BUILD_TESTING OFF CACHE BOOL "" FORCE)
set(OPUS_INSTALL_PKG_CONFIG_MODULE OFF CACHE BOOL "" FORCE)
set(OPUS_INSTALL_CMAKE_CONFIG_MODULE OFF CACHE BOOL "" FORCE)
set(OPUS_FIXED_POINT ON CACHE BOOL "" FORCE)
set(OPUS_DISABLE_INTRINSICS ON CACHE BOOL "" FORCE)
FetchContent_Declare(
    opus
    URL https://downloads.xiph.org/releases/opus/opus-1.6.1.tar.gz
    URL_HASH SHA256=6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
)
FetchContent_MakeAvailable(opus)

option(BRIDGE_OPUS_HOST_JNI "Build JNI for the JVM codec check" OFF)
if(ANDROID OR BRIDGE_OPUS_HOST_JNI)
    add_library(bridge_opus SHARED bridge_opus.c bridge_opus_jni.c)
else()
    add_library(bridge_opus STATIC bridge_opus.c)
endif()
if(ANDROID)
    target_link_options(bridge_opus PRIVATE "-Wl,-z,max-page-size=16384" "-Wl,--exclude-libs,ALL")
elseif(BRIDGE_OPUS_HOST_JNI)
    find_package(JNI REQUIRED)
    target_include_directories(bridge_opus PRIVATE ${JNI_INCLUDE_DIRS})
endif()

set_target_properties(bridge_opus PROPERTIES C_VISIBILITY_PRESET hidden)
target_compile_features(bridge_opus PRIVATE c_std_11)
target_link_libraries(bridge_opus PRIVATE opus)
