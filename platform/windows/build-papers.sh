#!/bin/bash
set -eu
cd "$(dirname "$0")/../../build/win-lab"
out="$PWD/snapshot/desktop/public/assets/PaperBorders"
mkdir -p "$out"
swift -module-cache-path "$PWD/paper-cache" ../../platform/windows/src/papers.swift ../../platform/windows/PaperBorders "$out"
for f in "$out"/*.rgba;do gzip -nf "$f";mv "$f.gz" "$f.bin";done
