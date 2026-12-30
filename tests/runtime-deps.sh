#!/usr/bin/env bash
# Offline Wine/FreeType checks with synthetic libraries and a private PATH.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/csp-runtime.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
trap 'echo "Failed at line $LINENO" >&2; cat "$tmp/out" "$tmp/calls" >&2' ERR
export HOME="$tmp/test home" SYS="$tmp/sys" CALLS="$tmp/calls"
export XDG_CACHE_HOME="$HOME/.cache" WINEPREFIX="$HOME/.wine-csp"
unset LD_LIBRARY_PATH WAYLAND_DISPLAY DISPLAY
wine="$HOME/.local/share/cspenguin/wine-11.4"
ft="$wine/lib/freetype2-2.13.2"
export X11="$wine/lib/wine/i386-unix/winex11.so"
mkdir -p "$tmp/bin" "$SYS"/{usr/lib,usr/lib64,lib,run} "$wine/bin" "${X11%/*}" "$ft"/lib{32,64}
for tool in bash awk cat chmod date dirname grep head ln mkdir readlink rm sed; do
    ln -s "$(command -v "$tool")" "$tmp/bin/$tool"
done
export PATH="$tmp/bin"
cd "$tmp"

# Keep the real installer functions, replacing only host paths and the tty.
# Stop before menus, prefix setup, launcher generation and desktop integration.
fixture() {
    # Expand SYS when the generated script runs.
    # shellcheck disable=SC2016
    sed -e 's@ /usr/lib{64,32,}@ "$SYS"/usr/lib{64,32,}@g' \
        -e 's@ /lib{64,32,}@ "$SYS"/lib{64,32,}@g' \
        -e 's@-x /lib/ld-linux.so.2@-x "$SYS"/lib/ld-linux.so.2@g' \
        -e 's@/run/ostree-booted@"$SYS"/run/ostree-booted@g' -e 's@</dev/tty@</dev/stdin@g'
}
sed '/^_bundle_freetype() {$/,/^}$/ { /^}$/q; }' "$root/install.sh" | fixture > "$tmp/install"
cat >> "$tmp/install" <<'EOF'
_bundle_freetype
if (( ! DRY_RUN )); then "$WINE_BIN" --version; fi
EOF
sed -n '1,/^echo ""$/p; /^echo "\[bundled wine\]"/,/^_sys_wine=/{ /^_sys_wine=/!p; }' "$root/debug.sh" | fixture > "$tmp/debug"

cat > "$tmp/bin/file" <<'EOF'
#!/bin/bash
echo "file ${!#}" >> "$CALLS"
echo "ELF $(cat "${!#}")-bit LSB shared object"
EOF
cat > "$tmp/bin/ldd" <<'EOF'
#!/bin/bash
echo "ldd $1" >> "$CALLS"
if [[ $1 == "$X11" && ${DIAGNOSTICS:-0} == 1 ]]; then EXPECTED="${X11%/*}:$EXPECTED"; fi
[[ $# == 1 && $LC_ALL == C && $LD_LIBRARY_PATH == "$EXPECTED" ]] || echo 'bad ldd environment' >> "$CALLS"
while read -r lib; do
    [[ $lib != ok ]] || continue
    if [[ $lib == libbz2.so.1.0 && -L ${1%/*}/$lib ]]; then
        bits=$(cat "${1%/*}/$lib")
        [[ $1 != */lib"$bits"/* ]] || continue
    fi
    echo "    $lib => not found"
done < "$1"
EOF
cat > "$wine/bin/wine" <<'EOF'
#!/bin/bash
echo "wine $LD_LIBRARY_PATH" >> "$CALLS"
echo wine-11.4
EOF
cat > "$tmp/bin/sudo" <<'EOF'
#!/bin/bash
echo "sudo $*" >> "$CALLS"
case "$*" in
    'dpkg --add-architecture i386') echo i386 > "$SYS/foreign" ;;
    'apt update') ;;
    *glibc.i686|*libc6:i386|*lib32-glibc) chmod +x "$SYS/lib/ld-linux.so.2" ;;
    *libXext.i686|*libxext6:i386|*lib32-libxext) [[ -e $SYS/stuck ]] || echo ok > "$X11" ;;
    'dnf install -y bzip2-libs.i686') echo 32 > "$SYS/usr/lib/libbz2.so.1" ;;
    *) exit 1 ;;
esac
EOF
cat > "$tmp/bin/dpkg" <<'EOF'
#!/bin/bash
cat "$SYS/foreign"
EOF
chmod +x "$tmp/bin/"{ldd,file,sudo,dpkg} "$wine/bin/wine"
ln -s "$tmp/bin/sudo" "$tmp/bin/dnf"
: > "$SYS/foreign"
: > "$SYS/lib/ld-linux.so.2"
echo 64 > "$SYS/usr/lib64/libbz2.so.1"
echo 32 > "$SYS/usr/lib/libbz2.so.1"
for bits in 64 32; do echo libbz2.so.1.0 > "$ft/lib$bits/libfreetype.so.6"; done
echo ok > "$X11"
export EXPECTED="$ft/lib64:$ft/lib32"

run() {
    : > "$CALLS"
    bash "$tmp/$1" "${@:2}" > "$tmp/out" 2>&1
}
no_calls() { if grep -Eq "$1" "$CALLS"; then return 1; fi; }
run install --dry-run
[[ ! -s $CALLS && ! -e $XDG_CACHE_HOME && ! -L $ft/lib32/libbz2.so.1.0 && ! -L $ft/lib64/libbz2.so.1.0 ]]
DIAGNOSTICS=1 run debug
grep -q '32-bit loader MISSING' "$tmp/out"
grep -q 'glibc.i686.*libc6:i386.*lib32-glibc' "$tmp/out"
no_calls '^ldd .*(winex11.so|lib32/)|^sudo|^bad'
echo 'ok: dry run and diagnostics without a 32-bit loader'

profile="$WINEPREFIX/drive_c/users/test user"
mkdir -p "$profile" "$HOME/docs"
ln -s "$HOME/missing" "$profile/Desktop"
ln -s "$HOME/docs" "$profile/Documents"
printf '\ncheck_shell_folders\n' >> "$tmp/debug"
DIAGNOSTICS=1 run debug
grep -Fq 'Wine Desktop link has no accessible directory' "$tmp/out"
if grep -Fq 'Wine Documents link' "$tmp/out"; then exit 1; fi
[[ -L $profile/Desktop && ! -e $HOME/missing ]]
mkdir "$HOME/missing"
DIAGNOSTICS=1 run debug
if grep -Fq 'link has no accessible directory' "$tmp/out"; then exit 1; fi
echo 'ok: Save As diagnostics identify broken Wine folder links without changing them'

sed -n '/^echo "\[vulkan\]"$/,/^fi$/p' "$root/debug.sh" >> "$tmp/debug"
cat > "$tmp/bin/vulkaninfo" <<'EOF'
#!/bin/bash
case $VK_TEST in
    failure) exit 1 ;;
    empty) echo 'Vulkan Instance Version: 1.3' ;;
    legacy) [[ $# == 0 ]] || exit 1; echo 'deviceName = Test GPU' ;;
    summary) [[ $1 == --summary ]] || exit 1; echo 'deviceName = Test GPU' ;;
esac
EOF
chmod +x "$tmp/bin/vulkaninfo"
VK_TEST=failure DIAGNOSTICS=1 run debug
grep -Fq 'vulkaninfo failed' "$tmp/out"
VK_TEST=empty DIAGNOSTICS=1 run debug
grep -Fq 'vulkaninfo returned no device info' "$tmp/out"
for mode in legacy summary; do
    VK_TEST=$mode DIAGNOSTICS=1 run debug
    grep -Fq 'deviceName = Test GPU' "$tmp/out"
done
echo 'ok: Vulkan diagnostics report failures and handle current and legacy tools'

chmod +x "$SYS/lib/ld-linux.so.2"
for bits in 64 32; do echo ok > "$ft/lib$bits/libfreetype.so.6"; done
run install
[[ ! -L $ft/lib32/libbz2.so.1.0 && ! -L $ft/lib64/libbz2.so.1.0 ]]
no_calls '^file|^sudo|^bad'
for bits in 64 32; do echo libbz2.so.1.0 > "$ft/lib$bits/libfreetype.so.6"; done
run install
[[ $(readlink "$ft/lib64/libbz2.so.1.0") == "$SYS/usr/lib64/libbz2.so.1" ]]
[[ $(readlink "$ft/lib32/libbz2.so.1.0") == "$SYS/usr/lib/libbz2.so.1" ]]
[[ $(grep -c '^ldd .*libfreetype' "$CALLS") == 4 ]]
grep -Fxq "wine $EXPECTED" "$CALLS"
no_calls '^sudo|^bad'
export EXPECTED="$EXPECTED:/extra path:/other"
export LD_LIBRARY_PATH=":/extra path::;/other:"
run install
grep -Fxq "wine $EXPECTED" "$CALLS"
no_calls '^file|^sudo|^bad'
echo 'ok: local libbz2 aliases, per-ABI ldd recheck, clean inherited path and idempotence'

rm "$ft/lib32/libbz2.so.1.0" "$SYS/usr/lib/libbz2.so.1"
echo 32 > "$SYS/usr/lib/libbz2.so.99"
if run install <<< n; then exit 1; fi
grep -Fq 'required packages: bzip2-libs.i686' "$tmp/out"
[[ ! -L $ft/lib32/libbz2.so.1.0 ]]
no_calls '^sudo|^wine|^bad'
run install <<< y
[[ $(grep -c '^sudo ' "$CALLS") == 1 && -L $ft/lib32/libbz2.so.1.0 ]]
echo libother.so.7 > "$ft/lib32/libfreetype.so.6"
echo 32 > "$SYS/usr/lib/libother.so.1"
if run install <<< y; then exit 1; fi
grep -Fq '32-bit libother.so.7' "$tmp/out"
[[ ! -L $ft/lib32/libother.so.7 && ! -L $SYS/usr/lib/libother.so.7 ]]
no_calls '^sudo|^wine|^bad'
echo ok > "$ft/lib32/libfreetype.so.6"
echo 'ok: wrong ELF class, unexpected SONAME, declined install, local alias after package installation'

for pm in dnf apt pacman; do
    rm -f "$tmp/bin/"{dnf,apt,pacman}
    ln -s "$tmp/bin/sudo" "$tmp/bin/$pm"
    case $pm in
        dnf) loader='dnf install -y glibc.i686'; libs='dnf install -y libX11.i686 libXext.i686' ;;
        apt) loader='apt install -y libc6:i386'; libs='apt install -y libx11-6:i386 libxext6:i386' ;;
        pacman) loader='pacman -S --needed --noconfirm lib32-glibc'; libs='pacman -S --needed --noconfirm lib32-libx11 lib32-libxext' ;;
    esac
    chmod -x "$SYS/lib/ld-linux.so.2"
    printf '%s\n' libX11.so.6 libXext.so.6 > "$X11"
    if run install <<< n; then exit 1; fi
    grep -Fq '32-bit /lib/ld-linux.so.2' "$tmp/out"
    no_calls '^ldd|^sudo|^wine'
    run install <<< $'y\ny'
    grep -Fq '32-bit winex11.so' "$tmp/out"
    grep -Fxq "sudo $loader" "$CALLS"
    grep -Fxq "sudo $libs" "$CALLS"
    [[ $(grep -c '^ldd .*winex11.so' "$CALLS") == 2 ]]
    no_calls '^bad'
    if [[ $pm == apt ]]; then
        [[ $(grep -c '^sudo apt update' "$CALLS") == 1 ]]
        [[ $(grep -c '^sudo dpkg --add-architecture i386' "$CALLS") == 1 ]]
    fi
    echo "ok: $pm loader and i386 X11 packages, explicit consent and recheck"
done

echo libXext.so.6 > "$X11"
: > "$SYS/stuck"
if run install <<< y; then exit 1; fi
grep -Fq 'still missing Wine/FreeType dependencies: 32-bit libXext.so.6' "$tmp/out"
grep -Fxq 'sudo pacman -S --needed --noconfirm lib32-libxext' "$CALLS"
no_calls '^wine|^bad'
: > "$SYS/run/ostree-booted"
if run install <<< y; then exit 1; fi
grep -Fq 'libXext.i686' "$tmp/out"
no_calls '^sudo|^wine|^bad'
printf '%s\n' libX11.so.6 libXext.so.6 > "$X11"
DIAGNOSTICS=1 run debug
grep -Fq '32-bit winex11.so missing dependencies: libX11.so.6, libXext.so.6' "$tmp/out"
grep -Fq '64-bit FreeType dependencies' "$tmp/out"
grep -Fxq "wine $EXPECTED" "$CALLS"
no_calls '^sudo|^bad'
echo 'ok: unresolved libraries after installation, immutable host and debug hints'
