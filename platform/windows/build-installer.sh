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
packages="$PWD/packages"
name=FrameMatter-Windows-0.2.0-x64
installer="$here/installer.nsi"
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
  sed -e 's/FrameMatter Windows Build 2/FrameMatter Lab26/g' -e 's/Programs\\FrameMatter\\0\.2\.0/Programs\\FrameMatterLab26\\Test/g' "$installer" > "$work/lab.nsi"
  installer="$work/lab.nsi"
  grep -Fq 'Programs\FrameMatterLab26\Test' "$installer"
fi
unzip -q "$packages/$name.zip" -d "$work"
app="$work/$name"
python3 - "$app" > "$work/files.nsh" <<'PY'
from pathlib import Path
import sys
base=Path(sys.argv[1])
for p in sorted(base.rglob('*'),reverse=True):
    rel=str(p.relative_to(base)).replace('/','\\')
    assert '$' not in rel and '"' not in rel
    print(('RMDir' if p.is_dir() else 'Delete')+' "$INSTDIR\\'+rel+'"')
PY
out="$packages/$name-Setup.exe"
makensis -V2 -DAPPDIR="$app" -DOUTFILE="$out" -DMANIFEST="$work/files.nsh" -DICON="$PWD/snapshot/desktop/src-tauri/icons/icon.ico" "$installer"
file "$out"
shasum -a 256 "$out"
cd "$packages"
shasum -a 256 "$name-Setup.exe" "$name.zip" > SHA256SUMS.txt
