#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here/../../build/win-lab"
packages="$PWD/packages"
mkdir -p "$packages"
stage="$(mktemp -d "$PWD/ui-stage.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
name=FrameMatter-Windows-0.2.0-x64
profile="$(python3 - <<'PY_PROFILE'
import json
from pathlib import Path
app = json.loads(Path("snapshot/desktop/src-tauri/tauri.conf.json").read_text())
if app["version"] != "0.2.0" or app["identifier"] not in {"app.framematter.windows", "app.framematter.windows.lab26"}:
    raise SystemExit("Unexpected Windows application version or profile")
print(app["identifier"])
PY_PROFILE
)"
if test "$profile" = app.framematter.windows.lab26; then
    name=FrameMatter-Windows-Lab26-x64
    packages="$PWD/validation-packages"
    mkdir -p "$packages"
fi
dir="$stage/$name"
mkdir -p "$dir/host"
cp snapshot/desktop/src-tauri/target/x86_64-pc-windows-gnu/release/framematter.exe "$dir/FrameMatter.exe"
cp out/engine/host/spektralab-host.exe "$dir/"
cp meter/x86_64-pc-windows-gnu/release/fm_meter.dll "$dir/"
cp -R out/engine/resources "$dir/host/engine"
cp -R ../../modern_UI/Spektrafilm/Spektrafilm/Resources/DI "$dir/host/engine/DI"
cp -R out/engine/licenses "$dir/"
photo=deps/photo/mingw64
for dll in liblensfun libglib-2.0-0 libiconv-2 libintl-8 libgcc_s_seh-1 libstdc++-6 libsystre-0 libtre-5 libwinpthread-1 libpcre2-8-0; do
    cp "$photo/bin/$dll.dll" "$dir/"
done
cp -R "$photo/share/lensfun/version_1" "$dir/host/engine/lensfun"
cp -R "$photo/share/licenses" "$dir/licenses/photo"
cp "$here/photo.sha256" "$dir/licenses/photo/"
test -s "$dir/host/engine/lensfun/mil-tamron.xml"
test -s "$dir/licenses/photo/Exiv2-COPYING.txt"
cp ../../modern_UI/Spektrafilm/Spektrafilm/Resources/Licenses/*.txt "$dir/licenses/"
cp deps/LibRaw-0.22.2/COPYRIGHT "$dir/licenses/LibRaw-COPYRIGHT.txt"
cp deps/LibRaw-0.22.2/LICENSE.LGPL "$dir/licenses/LibRaw-LGPL-2.1.txt"
cp "$here/LibRaw-SOURCE.txt" "$dir/licenses/"
cp snapshot/engine/third_party/volk/LICENSE.md "$dir/licenses/volk-LICENSE.md"
cp /opt/homebrew/opt/vulkan-headers/LICENSE.md "$dir/licenses/Vulkan-Headers-LICENSE.md"
test "$(find "$dir/host/engine/textures" -name '*.spkleak' | wc -l)" -eq 46
test -f "$dir/host/engine/fonts/DSEG7ClassicMini-BoldItalic.ttf"
cp deps/vendor/webview2-com-sys-0.39.1/x64/WebView2Loader.dll "$dir/"
file "$dir/WebView2Loader.dll" | grep 'x86-64'
cp snapshot/engine/third_party/stb/LICENSE "$dir/licenses/stb-LICENSE.txt"
cat > "$dir/README.txt" <<'TXT'
FrameMatter Windows Build 2 · 0.2.0 · x64
完整解压到可写的本地目录，运行 FrameMatter.exe。请保留同目录的 fm_meter.dll、spektralab-host.exe 和 host 文件夹。
需要 Microsoft Edge WebView2 运行时、支持 Vulkan 的显卡和驱动。
片边字体和日期抗锯齿与 Mac 有差异。此版本未签名。
首次使用请在照片副本上操作。老化与漏光纹理见 licenses 中的来源声明。
TXT
if test "$name" = FrameMatter-Windows-Lab26-x64; then
    printf '%s\n' 'Lab26 · 隔离验证包，版本资源 0.2.0。仅用于独立样本。未经 Windows 真机验收。' >> "$dir/README.txt"
fi
cd "$dir"
for exe in *.exe; do
    file "$exe" | grep 'PE32+.*x86-64'
    x86_64-w64-mingw32-objdump -p "$exe" | grep 'DLL Name' > "$stage/$exe.imports"
    if grep -Eiq 'libgcc|libstdc|winpthread' "$stage/$exe.imports"; then exit 1; fi
done
test -s host/engine/io/sRGB.icc
test -s host/engine/spektrafilm_constants.bin
set -- host/engine/vulkan/*.spv
test "$#" -eq 47
for shader in "$@"; do spirv-val --target-env vulkan1.0 "$shader"; done
cd "$stage"
zip -q -X -r "$name.zip" "$name" -x '*.DS_Store' '*/._*'
unzip -tq "$name.zip"
cp "$name.zip" "$packages/"
shasum -a 256 "$name.zip"
