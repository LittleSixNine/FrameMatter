#!/bin/sh
# SPDX-FileCopyrightText: 2026 LittleSixNine
# SPDX-License-Identifier: GPL-3.0-or-later
# Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

# check-bundle-resources.sh -- a pre-build check, run by the app target.
#
# Two things must be in `Spektrafilm/Resources/` before a build is worth
# shipping, and both are produced by a script rather than by Xcode:
#
#   engine/    the baked constants, the film profiles, the print-preview LUT
#              index and the Metal library -- `engine/build.sh bundle`.
#              This does not build them: making an Xcode build depend on a
#              bake step would put back exactly the thing RFC-014 exists to
#              remove. It only says what to run. Note that `engine/resources/`
#              is *tracked* in this repository, so the inputs are always here;
#              only the rsync into the app folder has to happen.
#
#   Licenses/  the GPL-3.0, CC BY-SA 4.0 and Apache-2.0 texts the .app is
#              obliged to carry -- `Tools/bundle-licenses.sh`. This is
#              checked here rather than trusted because a bundle that ships
#              without them is not licensed to ship, and nothing else in a
#              build would notice (HANDOFF-DISTRIBUTION §2.3).
#
# The dangerous case for the engine resources is **stale**, not absent: the
# pre-build check cannot tell a re-baked constants file from an old one. Re-run
# `engine/build.sh bundle` after changing anything under `engine/resources`.
set -eu
root=${SRCROOT:-$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)}
res="$root/Spektrafilm/Resources"

missing=""
for f in spektrafilm_constants.bin spektrafilm.metallib neutral_print_filters.json neutral_print_filters_colour.json profiles/kodak_portra_160nc.json profiles/kodak_portra_160vc.json profiles/kodak_portra_400nc.json profiles/kodak_portra_400vc.json print_luts.json fonts/DSEG7ClassicMini-BoldItalic.ttf fonts/DSEG7ClassicMini-Italic.ttf fonts/DSEG7ClassicMini-Regular.ttf fonts/DSEG7Classic-Regular.ttf fonts/DSEG-LICENSE.txt; do
  [ -f "$res/engine/$f" ] || missing="$missing engine/$f"
done
[ -d "$res/engine/profiles" ] || missing="$missing engine/profiles/"

if [ -n "$missing" ]; then
  echo "error: the engine's resources are incomplete under $res" >&2
  echo "error: missing:$missing" >&2
  echo "error: run \`engine/build.sh bundle\`, which rsyncs the tracked" >&2
  echo "error: \`engine/resources/\` into the app's Resources folder" >&2
  exit 1
fi

# Optional on older bundles: the engine computes the exact serial table on a miss.
if [ -d "$res/engine/cam16" ]; then
  (cd "$res/engine/cam16" && shasum -a 256 -c SHA256SUMS) || {
    echo "error: CAM16 artifacts are incomplete or stale; run engine/build.sh bundle" >&2
    exit 1
  }
fi

(cd "$root/../../vendor/libraw/macos" && shasum -a 256 -c spkraw-host.sha256) || exit 1

licences=""
for f in LibRaw-LGPL-2.1.txt LibRaw-COPYRIGHT.txt LibRaw-SOURCE.txt README.txt Effect-Textures-NOTICE.txt PhotoTrail-Metadata-NOTICE.txt FrameMatter-COPYRIGHT.txt DSEG-OFL-1.1.txt FrameMatter-GPL-3.0.txt Profiles-and-LUTs-CC-BY-SA-4.0.txt \
         Profiles-and-LUTs-CHANGELOG.txt metal-cpp-Apache-2.0.txt \
         FilmDamageSimulator-Data-CC-BY-4.0.txt FilmDamageSimulator-Dust-Attribution.txt; do
  [ -f "$res/Licenses/$f" ] || licences="$licences $f"
done

if [ -n "$licences" ]; then
  echo "error: the bundle is missing licence texts it is obliged to carry:$licences" >&2
  echo "error: run \`Tools/bundle-licenses.sh\`" >&2
  echo "error: (GPL-3.0 for the app and engine, CC BY-SA 4.0 for the profiles and the" >&2
  echo "error:  LUTs derived from them, Apache-2.0 for the vendored metal-cpp)" >&2
  exit 1
fi

# Effect resources are required, just like profiles and fonts.
python3 "$root/Tools/check-texture-resources.py" "$res/engine"
