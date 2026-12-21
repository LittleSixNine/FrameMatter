#!/bin/bash
# Locked MinGW packages and the Exiv2 static build. No system-wide installation.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$here/../../build/win-lab/deps/photo"
cd "$here/../../build/win-lab/deps/photo"
fingerprint="$(cat "$here/photo.sha256" "$here/build-photo.sh" | shasum -a 256)"
if test -f mingw64/lib/libexiv2.a && test -f .built && test "$(cat .built)" = "$fingerprint"; then exit 0; fi
while read -r sha name; do
    url="https://repo.msys2.org/mingw/mingw64/$name"
    if test "$name" = exiv.tar.gz; then url="https://codeload.github.com/Exiv2/exiv2/tar.gz/refs/tags/v0.28.7"; fi
    if ! test -s "$name"; then
        curl --retry 3 -fLsS "$url" -o "$name.part"
        mv "$name.part" "$name"
    fi
    printf '%s  %s\n' "$sha" "$name" | shasum -a 256 -c -
    if test "$name" = exiv.tar.gz; then tar -xzf "$name"; else tar -xf "$name" mingw64; fi
done < "$here/photo.sha256"
root=$PWD/mingw64
cmake -S exiv2-0.28.7 -B exbuild -G Ninja -DCMAKE_SYSTEM_NAME=Windows -DCMAKE_C_COMPILER=x86_64-w64-mingw32-gcc -DCMAKE_CXX_COMPILER=x86_64-w64-mingw32-g++ -DCMAKE_RC_COMPILER=x86_64-w64-mingw32-windres -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$root" -DCMAKE_DISABLE_FIND_PACKAGE_Iconv=ON -DEXIV2_ENABLE_INIH=OFF -DEXIV2_ENABLE_BROTLI=OFF -DBUILD_SHARED_LIBS=OFF -DEXIV2_BUILD_EXIV2_COMMAND=OFF -DBUILD_WITH_STACK_PROTECTOR=OFF -DZLIB_LIBRARY="$root/lib/libz.a" -DZLIB_INCLUDE_DIR="$root/include" -DEXPAT_LIBRARY="$root/lib/libexpat.a" -DEXPAT_INCLUDE_DIR="$root/include" -DCMAKE_CXX_FLAGS="-DXML_STATIC -O2 -ffile-prefix-map=$PWD=."
cmake --build exbuild --parallel 6
cmake --install exbuild
cp exiv2-0.28.7/COPYING mingw64/share/licenses/Exiv2-COPYING.txt
printf '%s\n' "$fingerprint" >.built
