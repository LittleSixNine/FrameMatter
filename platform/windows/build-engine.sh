#!/bin/bash
set -eu
bash "$(dirname "$0")/build-photo.sh"
bash "$(dirname "$0")/build-meter.sh"
cd "$(dirname "$0")/../../build/win-lab"
cmake -DFM_METER_DIR="$PWD/meter/x86_64-pc-windows-gnu/release" -G Ninja -S snapshot -B out -DCMAKE_TOOLCHAIN_FILE="$PWD/snapshot/engine/cmake/toolchain-mingw-w64.cmake" -DCMAKE_BUILD_TYPE=Release -DCMAKE_EXE_LINKER_FLAGS="-static -s" -DSPEKTRALAB_DEPS_DIR="$PWD/deps" -DSPEKTRALAB_VULKAN_HEADERS=/opt/homebrew/opt/vulkan-headers/include -DSPEKTRALAB_REQUIRE_VULKAN=ON -DSPEKTRALAB_BUILD_NATIVE_RAW=ON -DSPEKTRALAB_BUILD_HOST=ON -DBUILD_TESTING=OFF
cmake --build out --parallel 5 -- -k 8
