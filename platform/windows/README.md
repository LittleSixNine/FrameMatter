# FrameMatter Windows 0.1

The Windows desktop uses Tauri, WebView2 and a Vulkan host. The files under
`overlay/` replace or extend the corresponding repository files only inside
`build/win-lab/snapshot`. Run the preparation script from a clean checkout.
It refuses to overwrite an existing snapshot. Keep the generated host,
resources and DLLs together. See [half-frame exchange](PairTransfer.md).

## Cross-build from Apple silicon

Install Xcode command-line tools, Python 3, Node/npm, CMake, Ninja, MinGW-w64
(POSIX threads), Vulkan Headers, glslang, SPIR-V Tools, NSIS and Rust with
rust-src. The scripts use the Homebrew prefix /opt/homebrew. The release
build uses Rust 1.98.1 and builds the standard library for x86_64-pc-windows-gnu.
Run these commands from the repository root.

```sh
python3 platform/windows/prepare.py
lab="$PWD/build/win-lab"
deps="$lab/deps"
mkdir -p "$deps/bin" "$deps/offline"
cp platform/windows/win-link "$deps/bin/"
for tool in windres dlltool; do
  ln -s "$(command -v x86_64-w64-mingw32-$tool)" "$deps/bin/$tool"
done
ln -s "$(command -v x86_64-w64-mingw32-ar)" "$deps/bin/win-ar"
lib="$(rustc --print sysroot)/lib/rustlib/src/rust/library"
for obj in rsbegin rsend; do
  RUSTC_BOOTSTRAP=1 rustc --target x86_64-pc-windows-gnu --emit=obj "$lib/rtstartup/$obj.rs" -o "$deps/bin/$obj.o"
done
(cd "$lab/snapshot/desktop" && npm ci)
```

Extract [LibRaw 0.22.2](https://github.com/LibRaw/LibRaw/tree/0.22.2) to
`build/win-lab/deps/LibRaw-0.22.2` (see [pin](../../engine/setup-libraw.sh)).
To relink with a modified library, replace that source tree before building.
The host is linked statically under the LGPL 2.1 option. Prepare an offline
Cargo vendor directory covering the desktop, meter and Rust standard library.
Use versioned directories so the packaging script can find WebView2Loader.dll.

```sh
cargo vendor --versioned-dirs --manifest-path "$lab/snapshot/desktop/src-tauri/Cargo.toml" \
  --sync platform/windows/src/meter/Cargo.toml --sync "$lib/Cargo.toml" \
  "$deps/vendor" > "$deps/offline/config.toml"
bash platform/windows/build-engine.sh
bash platform/windows/build-desktop.sh
bash platform/windows/build-installer.sh
(cd "$lab/packages" && shasum -a 256 -c SHA256SUMS.txt)
```

The packages are unsigned. The installer uses a per-user directory.
For UI tests run `npm run check` and `npm run test:e2e` in the prepared
desktop directory with Playwright Chromium installed.
