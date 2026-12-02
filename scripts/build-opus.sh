#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
mode=$1
mkdir -p "$2"
output=$(cd "$2" && pwd)
opus_source=${BRIDGE_OPUS_SOURCE:-}

if ! command -v cmake >/dev/null; then
    export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
fi
if ! command -v cmake >/dev/null; then
    echo "CMake 3.22 or newer is needed to build the Opus audio codec." >&2
    exit 1
fi

build() {
    local tools=$1
    shift
    if [[ -n "$opus_source" ]]; then
        set -- "-DFETCHCONTENT_SOURCE_DIR_OPUS=$opus_source" "$@"
    fi
    cmake -S "$root/native" -B "$tools" -G "Unix Makefiles" -DCMAKE_BUILD_TYPE=Release "$@"
    if [[ -z "$opus_source" ]]; then
        opus_source="$tools/_deps/opus-src"
    fi
    cmake --build "$tools" --target bridge_opus --parallel "${BRIDGE_BUILD_JOBS:-4}"
}

case "$mode" in
    android)
        ndk=${BRIDGE_NDK_ROOT:-${ANDROID_NDK_LATEST_HOME:-${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}}}
        if [[ -z "$ndk" && -d "${ANDROID_HOME:-}/ndk" ]]; then
            ndk=$(find "$ANDROID_HOME/ndk" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n 1)
        fi
        if [[ ! -f "$ndk/build/cmake/android.toolchain.cmake" ]]; then
            echo "Set BRIDGE_NDK_ROOT to your Android NDK installation." >&2
            exit 1
        fi
        for abi in arm64-v8a armeabi-v7a x86_64 x86; do
            libs="$output/lib/$abi"
            build "$output/build/$abi" -DCMAKE_LIBRARY_OUTPUT_DIRECTORY="$libs" \
                -DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake" \
                -DANDROID_ABI="$abi" -DANDROID_PLATFORM=android-33
            test -s "$libs/libbridge_opus.so"
        done
        ;;
    apple)
        sdk=$3
        architectures=${4// /;}
        version=$5
        build "$output/build" -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" \
            -DCMAKE_OSX_ARCHITECTURES="$architectures" -DCMAKE_OSX_DEPLOYMENT_TARGET="$version" \
            -DCMAKE_ARCHIVE_OUTPUT_DIRECTORY="$output"
        test -s "$output/libbridge_opus.a"
        test -s "$output/libopus.a"
        ;;
    jvm-check)
        build "$output/build" -DBRIDGE_OPUS_HOST_JNI=ON -DCMAKE_LIBRARY_OUTPUT_DIRECTORY="$output"
        ;;
    swift-check)
        build "$output/build" -DCMAKE_ARCHIVE_OUTPUT_DIRECTORY="$output"
        ;;
    *)
        echo "Usage: $0 android OUTPUT | apple OUTPUT SDK ARCHITECTURES IOS_MINIMUM | jvm-check OUTPUT | swift-check OUTPUT" >&2
        exit 1
        ;;
esac
