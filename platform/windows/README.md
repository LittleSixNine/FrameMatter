# FrameMatter Windows Build 2

[Download the installer or portable archive](https://github.com/LittleSixNine/FrameMatter/releases/tag/windows-v0.2.0)
for Windows x64. The version used for updates is `0.2.0`.
See the [release notes](../../docs/releases/windows-build-2.md).

Both packages are unsigned. Compare the SHA-256 of your download with
`SHA256SUMS.txt` using `Get-FileHash -Algorithm SHA256`. For the portable
version, extract the complete ZIP to a writable folder and run
`FrameMatter.exe` there. Leave the DLLs, host and resources in place.

The installer defaults to a separate per-user folder for Build 2.
Existing Windows 0.1.1 settings and edits use the same application profile.
In an existing installation folder, confirm the upgrade to keep the previous
directory as a backup. Close the editor before upgrading.

The Windows desktop uses Tauri, WebView2 and a Vulkan host. The files under
`overlay/` replace or extend the corresponding repository files only inside
`build/win-lab/snapshot`. Run the preparation script from a clean checkout.
It refuses to overwrite an existing snapshot. Keep the generated host,
resources and DLLs together. See [half-frame exchange](PairTransfer.md).

## Compatibility

The x64 build needs WebView2 and a Vulkan driver. The application ID is `app.framematter.windows`. If a current
edit is missing, a matching validation profile edit takes precedence over
an adjacent settings file. Adjacent records are copied, never deleted.
Keep older profiles for recovery. WebView preferences are profile-specific.

For an image without a current edit or a neighbouring
sidecar, Windows can import an older edit from the 0.1 app profile. It checks
the original path and file size and rejects files created or modified after
the record was saved. Version 0.1 did not store a Windows file ID. Its record
stays in place. Renames on the same volume use file identity for new edits.
Two copies with the same bytes on different disks remain separate photographs.

The Windows renderer measures glyph positions in device pixels. Edge letter
spacing and bounds follow the Mac layout, with outlines from local Windows
fonts. CoreText and Windows outlines can produce visibly different letters.
Changing the text rasterizer invalidates the print cache.

The engine build runs `build-photo.sh` for hash-pinned Exiv2 and Lensfun
dependencies. Corrections require a matching RAW lens profile. By default,
exports retain supported camera, date and author fields. GPS requires an explicit opt-in.

## Cross-build from Apple silicon

Install Xcode command-line tools, Python 3, Node 24 with npm, CMake 3.20 or later, Ninja, MinGW-w64
(POSIX threads), Vulkan Headers, glslang, SPIR-V Tools, NSIS and Rust with
rust-src. The scripts use the Homebrew prefix /opt/homebrew. The release
build uses Rust 1.98.1 and builds the standard library for x86_64-pc-windows-gnu.
Put the current Node and CMake tools first on PATH. Run these commands from the repository root.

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
For unit tests in a fresh snapshot, run `npm run gen:assets` before
`npm run check` in the prepared desktop directory. The end-to-end suite
uses `npm run test:e2e` with Playwright Chromium installed.


Run the standalone regression checks for the transfer tool and metering on macOS.

```sh
python3 platform/windows/validation/test_pair_transfer.py
python3 platform/windows/validation/test-meter-key.py
```
