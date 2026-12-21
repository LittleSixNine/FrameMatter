#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
cd "$here/../../build/win-lab"
tool="$PWD/nsis/makensis/3.13"
if test -x "$tool/bin/makensis"; then
  export NSISDIR="$tool/share/nsis"
  export PATH="$tool/bin:$PATH"
fi
work="$(mktemp -d "$PWD/setup.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
unzip -q "$PWD/packages/FrameMatter-Windows-0.1.1-x64.zip" -d "$work"
app="$work/FrameMatter-Windows-0.1.1-x64"
python3 - "$app" > "$work/files.nsh" <<'PY'
from pathlib import Path
import sys
base=Path(sys.argv[1])
for p in sorted(base.rglob('*'),reverse=True):
    rel=str(p.relative_to(base)).replace('/','\\')
    assert '$' not in rel and '"' not in rel
    print(('RMDir' if p.is_dir() else 'Delete')+' "$INSTDIR\\'+rel+'"')
PY
out="$PWD/packages/FrameMatter-Windows-0.1.1-x64-Setup.exe"
makensis -V2 -DAPPDIR="$app" -DOUTFILE="$out" -DMANIFEST="$work/files.nsh" -DICON="$PWD/snapshot/desktop/src-tauri/icons/icon.ico" "$here/installer.nsi"
file "$out"
shasum -a 256 "$out"
cd packages
shasum -a 256 *.exe *.zip > SHA256SUMS.txt
