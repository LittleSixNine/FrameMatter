#!/bin/bash
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here/../../build/win-lab"
export CARGO_HOME="$PWD/deps/offline" CARGO_TARGET_DIR="$PWD/meter" RUSTC_BOOTSTRAP=1
export CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER="$PWD/deps/bin/win-link" CARGO_TARGET_X86_64_PC_WINDOWS_GNU_AR=x86_64-w64-mingw32-ar
export PATH="$PWD/deps/bin:$PATH"
export RUSTFLAGS="--remap-path-prefix=$HOME=/build"
cargo build --offline -j 4 --manifest-path "$here/src/meter/Cargo.toml" --release -Zbuild-std=std,panic_abort --target x86_64-pc-windows-gnu
