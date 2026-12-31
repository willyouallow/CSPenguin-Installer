#!/usr/bin/env bash
# Build only the two native components used by --paint-ui. Never run Wine here.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/csp-wine-build.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
if [[ $# == 1 ]]; then
    archive=$(realpath "$1")
elif [[ $# == 0 ]]; then
    archive="$stage/wine-11.4.tar.xz"
    curl -fLsS -o "$archive" https://dl.winehq.org/wine/source/11.x/wine-11.4.tar.xz
else
    echo "usage: $0 [wine-11.4.tar.xz]" >&2
    exit 2
fi
sum=$(sha256sum < "$archive")
[[ ${sum%% *} == 1970a46381d3bc2c44d651d08336370e499eeb8b53dc93cbd1ce544f7115e598 ]] || {
    echo 'Wine source checksum mismatch' >&2
    exit 1
}
cd "$stage"
tar xf "$archive"
patch -d wine-11.4 -p1 --fuzz=0 < "$here/wine-11.4.patch"
mkdir build
cd build
../wine-11.4/configure --enable-win64 --disable-tests --disable-win16 --without-wayland 'CFLAGS=-O2 -g0'
for feature in HAVE_LINUX_NTSYNC_H SONAME_LIBFREETYPE SONAME_LIBFONTCONFIG SONAME_LIBVULKAN SONAME_LIBEGL; do
    grep -q "^#define $feature " include/config.h || { echo "Missing feature: $feature" >&2; exit 1; }
done
make -j"${JOBS:-3}" server/wineserver dlls/win32u/win32u.so
install -m755 server/wineserver dlls/win32u/win32u.so "$here/"
sha256sum "$here/wineserver" "$here/win32u.so"
