#!/bin/bash
set -eu
bash "$(dirname "$0")/build-papers.sh"
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here/../../build/win-lab"
test -f deps/offline/config.toml
test -x deps/bin/win-link
(cd snapshot/desktop && npm run build:web)
export CARGO_HOME="$PWD/deps/offline" NO_PROXY='*' no_proxy='*' CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER="$PWD/deps/bin/win-link" CARGO_TARGET_X86_64_PC_WINDOWS_GNU_AR=x86_64-w64-mingw32-ar
export RUSTC_BOOTSTRAP=1 CARGO_PROFILE_RELEASE_LTO=false CARGO_PROFILE_RELEASE_OPT_LEVEL=1 CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
export PATH="$PWD/deps/bin:$PATH" WINDRES=x86_64-w64-mingw32-windres
cd snapshot/desktop/src-tauri
export RUSTFLAGS="--remap-path-prefix=$HOME=/build"
cargo build --release --locked -j 5 -Zbuild-std=std,panic_abort --target x86_64-pc-windows-gnu --features tauri/custom-protocol --bin framematter

bash "$here/package-desktop.sh"
