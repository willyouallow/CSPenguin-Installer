#!/usr/bin/env bash
# Offline integration tests. Never call the user's Wine, service manager or sudo.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/cspenguin-test.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
trap 'echo "Failed at line $LINENO" >&2' ERR
export HOME="$tmp/test home" PATH="$tmp/bin:/usr/bin:/bin"
export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
export XDG_CURRENT_DESKTOP=niri DISPLAY=:123 WINEPREFIX="$HOME/.wine-csp"
export DBUS_SESSION_BUS_ADDRESS=unix:path="$tmp/no-bus" XDG_RUNTIME_DIR="$tmp/run"
export CALLS="$tmp/calls"
unset WAYLAND_DISPLAY MAGIC
mkdir -p "$tmp/bin" "$HOME" "$XDG_RUNTIME_DIR"
cd "$root"
# The runtime libraries in this suite are placeholders. runtime-deps.sh tests ldd.
ln -s /usr/bin/true "$tmp/bin/ldd"
for cmd in sudo curl wget systemctl qdbus dbus-send kbuildsycoca5 kbuildsycoca6 \
           fc-cache update-mime-database update-desktop-database gtk-update-icon-cache \
           gst-inspect-1.0 wine wineserver winetricks; do
    cat > "$tmp/bin/$cmd" <<'EOF'
#!/bin/bash
echo "${0##*/} $*" >> "$CALLS"
if [[ ${0##*/} == wget && -n ${TEST_ASSET_URL:-} && $2 == -O && $4 == "$TEST_ASSET_URL" ]]; then
    exec cp -- "$TEST_ASSET_BODY" "$3"
fi
case ${0##*/} in
    systemctl)
        if [[ $2 == show ]]; then echo "${NEED_RELOAD:-yes}"; fi
        if [[ $2 == is-active ]]; then exit "${SERVICE_STATUS:-0}"; fi
        if [[ $2 == stop ]]; then exit "${STOP_STATUS:-0}"; fi ;;
    wget|sudo|curl|wine|wineserver|winetricks|gst-inspect-1.0) exit 1 ;;
esac
EOF
    chmod +x "$tmp/bin/$cmd"
done

./install.sh --dry-run > "$tmp/plan"
grep -q 'dry run complete' "$tmp/plan"
[[ ! -e "$CALLS" && -z $(ls -A "$HOME") ]]
if ./install.sh --dry-rnu &>/dev/null; then exit 1; fi
if ./install.sh --update --update-wine &>/dev/null; then exit 1; fi
if ./install.sh --file-magic --update-wine &>/dev/null; then exit 1; fi
if ./install.sh --dry-run --update &>/dev/null; then exit 1; fi
echo 'ok: fresh dry run, invalid flags and missing installation'

(
    prefix="$tmp/compat test"
    mkdir -p "$prefix"
    cat > "$prefix/user.reg" <<'EOF'
[Software\\Wine] 123
"Version"="win10"
[Software\\Wine\\AppDefaults\\clipstudio.EXE] 124
"VERSION"="win81"
[Software\\Wine\\AppDefaults\\msedgewebview2.exe] 125
"Version"="win7"
[Software\\Other] 126
"Version"="never-print-this"
EOF
    cat > "$tmp/bin/xdg-mime" <<'EOF'
#!/bin/bash
echo "$*" >> "$HOME/handlers"
case $3 in
    x-scheme-handler/https) echo browser.desktop ;;
    x-scheme-handler/clipstudio) echo studio.desktop ;;
    *) exit 1 ;;
esac
EOF
    chmod +x "$tmp/bin/xdg-mime"
    cp "$prefix/user.reg" "$tmp/before.reg"
    WINEPREFIX="$prefix" bash debug.sh --compat > "$tmp/compat"
    cmp "$prefix/user.reg" "$tmp/before.reg"
    [[ ! -e $CALLS && $(wc -l < "$HOME/handlers") == 3 ]]
    [[ $(grep -c '^query default x-scheme-handler/' "$HOME/handlers") == 3 ]]
    for item in 'Saved Wine default: win10' 'CLIPStudio.exe: win81' 'CLIPStudioPaint.exe: inherits default' \
        'msedgewebview2.exe: win7' 'https: Linux handler browser.desktop' 'clipstudio: Linux handler studio.desktop' \
        'clipstudiopaint: no default Linux handler detected'; do grep -Fq "$item" "$tmp/compat"; done
    if grep -q 'never-print' "$tmp/compat"; then exit 1; fi
    rm "$tmp/bin/xdg-mime" "$HOME/handlers"
)
echo 'ok: compatibility diagnostic reads only saved profiles and desktop handler names'

launcher="$XDG_DATA_HOME/cspenguin"
runtime="$launcher/wine-11.4"
sys32="$WINEPREFIX/drive_c/windows/system32"
csp="$WINEPREFIX/drive_c/Program Files/CELSYS/CLIP STUDIO 1.5/CLIP STUDIO PAINT/CLIPStudioPaint.exe"
studio="${csp%/CLIP STUDIO PAINT/*}/CLIP STUDIO/CLIPStudio.exe"
ft="$runtime/lib/freetype2-2.13.2"
mkdir -p "$runtime/bin" "$ft"/{lib32,lib64} "$runtime/lib/wine/"x86_64-{windows,unix} \
    "$sys32/gecko/2.47.4/wine_gecko" "${csp%/*}" "$HOME/.local/bin" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME/csp-install"
touch "$csp" "$XDG_CACHE_HOME/csp-install/unrelated.part"
echo ELF > "$runtime/lib/wine/x86_64-unix/ntdll.so"
echo ELF > "$runtime/lib/wine/x86_64-unix/winex11.so"
echo ELF > "$runtime/lib/wine/x86_64-unix/win32u.so"
echo MZ > "$runtime/lib/wine/x86_64-windows/kernel32.dll"
echo MZ > "$runtime/lib/wine/x86_64-windows/winepath.exe"
echo custom > "$WINEPREFIX/dxvk.conf"
echo 'custom launcher wine-11.4' > "$launcher/csp-launch.sh"
for lib in lib32 lib64; do echo kept > "$ft/$lib/libfreetype.so.6"; done
cat > "$runtime/bin/wine" <<'EOF'
#!/bin/bash
echo "wine $*" >> "$CALLS"
if [[ $1 == regedit ]]; then
    [[ $* == 'regedit /S -' ]] || exit 98
    cat > "$HOME/import.reg"
    exit "${IMPORT_STATUS:-0}"
fi
if [[ $1 == *CLIPStudioPaint.exe || $1 == *CLIPStudio.exe ]]; then
    printf '%s' "${WINEDLLOVERRIDES:-}" > "$HOME/overrides"
    [[ $LD_LIBRARY_PATH != *: && $WINEDLLPATH != *: ]] || exit 97
    printf '%s\n' "$#" "${@:2}" > "$HOME/args"
    if [[ ${WAIT_HELPER:-0} == 1 ]]; then
        for ((i=0; i<100; i++)); do
            grep -q '^helper ' "$CALLS" && break
            sleep 0.01
        done
    fi
    if [[ ${TEST_WATCHER:-0} == mapped ]]; then
        # Simulate Wine 11 starting Paint through a separate start.exe PID.
        python3 -I - "$1" <<'PY'
import mmap, os, sys, time
from pathlib import Path
with open(sys.argv[1], 'rb') as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ):
    (Path.home() / 'pid').write_text(str(os.getpid()))
    for i in range(100):
        if (Path.home() / 'fullscreen').exists():
            sys.exit(19)
        time.sleep(0.02)
    sys.exit(98)
PY
        exit $?
    fi
    echo "$$" > "$HOME/pid"
    if [[ ${TEST_WATCHER:-0} == 1 ]]; then
        for ((i=0; i<100; i++)); do
            [[ ! -e "$HOME/fullscreen" ]] || exit 19
            sleep 0.02
        done
    fi
    exit "${WINE_STATUS:-0}"
fi
EOF
cp "$tmp/bin/wineserver" "$runtime/bin/wineserver"
cat > "$runtime/bin/winepath" <<'EOF'
#!/bin/bash
echo "winepath $*" >> "$CALLS"
[[ $1 == --windows && $2 == -0 && $3 == -- ]] || exit 98
shift 3
case ${CONVERT_FAIL:-} in
    missing) shift ;;
    empty) printf '\0'; shift ;;
esac
for path in "$@"; do
    if [[ $path == /* && ! -L $WINEPREFIX/dosdevices/d: && -L $WINEPREFIX/dosdevices/z: ]]; then
        path=${path//\//\\}
    fi
    printf 'Z:%s\0' "$path"
done
if [[ ${CONVERT_FAIL:-} == status ]]; then exit 18; fi
EOF
chmod +x "$runtime/bin/"*
install -m755 patches/thumbnailer/clip-thumbnailer "$HOME/.local/bin/clip-thumbnailer"
for flag in --update --update-wine; do
    ./install.sh "$flag" -n > "$tmp/plan"
    grep -q 'dry run' "$tmp/plan"
done
[[ ! -e "$CALLS" && ! -e "$XDG_CACHE_HOME/csp-install/csp-install.log" ]]
[[ $(<"$WINEPREFIX/dxvk.conf") == custom && $(<"$ft/lib32/libfreetype.so.6") == kept ]]
echo 'ok: update previews leave the prefix, runtime and cache untouched'

# The launcher alone cannot identify the prefix to upgrade.
wrong="$tmp/other prefix"
if WINEPREFIX="$wrong" ./install.sh --update-wine -n &> "$tmp/error"; then exit 1; fi
grep -Fq 'check WINEPREFIX' "$tmp/error"
[[ ! -e $XDG_CACHE_HOME/csp-install/csp-install.log ]]
if WINEPREFIX="$wrong" ./install.sh --update-wine &> "$tmp/error"; then exit 1; fi
grep -Fq 'check WINEPREFIX' "$tmp/error"
[[ ! -e $wrong && ! -e $CALLS && $(<"$launcher/csp-launch.sh") == 'custom launcher wine-11.4' ]]
echo 'ok: Wine update rejects a missing CSP prefix before any network or service calls'

for nested in "$runtime/prefix" "$launcher/wine-10.20/prefix" "$XDG_CACHE_HOME/csp-install/prefix"; do
    mkdir -p "$nested"
    echo artwork > "$nested/drawing.clip"
    ln -s "$nested" "$tmp/alias"
    for prefix in "$nested" "$tmp/alias" "${nested%/*}/./prefix/../prefix"; do
        if WINEPREFIX="$prefix" ./install.sh --update-wine > "$tmp/error"; then exit 1; fi
        grep -q 'Unsafe WINEPREFIX' "$tmp/error"
        if WINEPREFIX="$prefix" bash uninstall.sh <<< y > "$tmp/error"; then exit 1; fi
        grep -q 'Unsafe WINEPREFIX' "$tmp/error"
        [[ $(<"$nested/drawing.clip") == artwork && -x $runtime/bin/wine && ! -e $CALLS ]]
    done
    rm "$tmp/alias"
    mkdir "$nested/drive_c"
    if ./install.sh --update-wine -n > "$tmp/error"; then exit 1; fi
    grep -q 'Unsafe WINEPREFIX' "$tmp/error"
    if bash uninstall.sh <<< y > "$tmp/error"; then exit 1; fi
    grep -q 'Unsafe WINEPREFIX' "$tmp/error"
    [[ $(<"$nested/drawing.clip") == artwork && -x $runtime/bin/wine ]]
    rm -rf -- "$nested"
done
echo 'ok: nested prefixes and aliases block upgrade and removal before any service changes'

# Simulate a damaged runtime and bad cached download. Neither an unreadable
# archive nor a valid archive with missing binaries may destroy the runtime.
mv "$runtime/bin/wineserver" "$tmp/server"
archive="$XDG_CACHE_HOME/csp-install/wine-11.4-amd64.tar.xz"
echo broken > "$archive"
if ./install.sh --update-wine &> "$tmp/error"; then exit 1; fi
grep -Fq 'Wine 11.4 checksum mismatch (SHA-256)' "$tmp/error"
if grep -Fq 'extracting Wine' "$tmp/error"; then exit 1; fi
[[ -x "$runtime/bin/wine" && -f "$ft/lib32/libfreetype.so.6" ]]

# Pin synthetic archives in a temporary checkout to exercise extraction.
ln -s "$root/patches" "$tmp/patches"
pin_archive() {
    local sum dxgi d3d
    sum=$(sha256sum < "$archive")
    dxgi=$(printf dxgi | sha256sum)
    d3d=$(printf d3d11 | sha256sum)
    sed -e "s/^WINE_SHA256=.*/WINE_SHA256=${sum%% *}/" \
        -e "s/e3c1178eb7f0dd59f91bcfcc257549e5b9cfdb5e8508719293de7f8704f53160/${dxgi%% *}/" \
        -e "s/0a203b6255c893430f0a8461c618962df04e62aa41538d5a875b21868317cf9f/${d3d%% *}/" \
        install.sh > "$tmp/install.sh"
    chmod +x "$tmp/install.sh"
}
for kind in corrupt partial; do
    expected='Cannot extract'
    if [[ $kind == partial ]]; then
        tar -cf "$archive" -C "$launcher" wine-11.4/bin/wine
        expected='wine, wineserver, winepath'
    fi
    pin_archive
    if "$tmp/install.sh" --update-wine &> "$tmp/error"; then exit 1; fi
    grep -Fq "$expected" "$tmp/error"
    [[ -x "$runtime/bin/wine" && -f "$ft/lib32/libfreetype.so.6" ]]
done
mv "$tmp/server" "$runtime/bin/wineserver"
echo 'ok: corrupt and incomplete Wine archives leave the previous runtime in place'

echo old > "$sys32/dcomp.dll"
echo old > "$launcher/dcomp.dll"
if (trap '' XFSZ; ulimit -f 20; ./install.sh -u) &> "$tmp/error"; then exit 1; fi
[[ $(<"$sys32/dcomp.dll") == old && $(<"$launcher/dcomp.dll") == old ]]
if IMPORT_STATUS=3 ./install.sh -u > "$tmp/error"; then exit 1; fi
[[ $(<"$sys32/dcomp.dll") == old && $(<"$launcher/dcomp.dll") == old ]]
[[ $(<"$launcher/csp-launch.sh") == 'custom launcher wine-11.4' && ! -e $launcher/csp-dialogs.py ]]
[[ ! -e $sys32/mfplat.dll && -z $(find "$HOME" -name '.csp-update.*' -print -quit) ]]
echo 'ok: incomplete copies and late registry failures preserve both DLLs and remove new files'

fonts="$WINEPREFIX/drive_c/windows/Fonts"
mkdir -p "$fonts"
echo personal > "$fonts/sourcehansans.ttc"
printf '%s\n' '[Software\\Wine\\Fonts\\Replacements] 123' '"Meiryo"="Personal font"' > "$WINEPREFIX/user.reg"
: > "$CALLS"
./install.sh --update > "$tmp/update"
[[ $(grep -c '^wine ' "$CALLS") == 1 ]]
grep -Fxq 'REGEDIT4' "$HOME/import.reg"
grep -Fxq '"mfplat"="native,builtin"' "$HOME/import.reg"
grep -Fxq '"dcomp"="native,builtin"' "$HOME/import.reg"
if grep -Eq 'Source Han Sans|Meiryo|ClientSideAntiAlias|"Cache"=' "$HOME/import.reg"; then exit 1; fi
[[ $(<"$fonts/sourcehansans.ttc") == personal ]]
rm "$WINEPREFIX/user.reg"
[[ $(grep -c '^"Start"=dword:00000004$' "$HOME/import.reg") == 2 ]]
if grep -Eq '^"(concrt140|Version)"=' "$HOME/import.reg"; then exit 1; fi
if IMPORT_STATUS=3 ./install.sh -u > "$tmp/failed-import"; then exit 1; fi
grep -q 'could not apply Wine registry settings' "$tmp/failed-import"
echo 'ok: update imports registry settings once and reports import failures'
grep -q 'custom launcher' "$launcher"/csp-launch.sh.bak.*
[[ -s "$XDG_DATA_HOME/mime/packages/clip.xml" && -s "$XDG_DATA_HOME/thumbnailers/clip.thumbnailer" ]]
[[ -e "$XDG_CACHE_HOME/csp-install/unrelated.part" && $(<"$WINEPREFIX/dxvk.conf") == custom ]]
cmp patches/dcomp/dcomp.dll "$sys32/dcomp.dll"
cmp patches/x86_64-windows-wine11.4/mfplat.dll "$sys32/mfplat.dll"
cmp patches/x86_64-unix-wine11.4/winegstreamer.so "$runtime/lib/wine/x86_64-unix/winegstreamer.so"
grep -Fq "Exec=\"$launcher/csp-launch.sh\" %F" "$XDG_DATA_HOME/applications/clipstudiopaint.desktop"
unit="$XDG_CONFIG_HOME/systemd/user/csp-wineserver.service"
grep -q '^Restart=on-failure$' "$unit"
grep -Fq "ExecStartPost=-/usr/bin/nice -n 15 \"$launcher/csp-prewarm.sh\" %u" "$unit"
if grep -Eq 'wineserver -k|^ExecStartPre=' "$unit"; then exit 1; fi
profile="$WINEPREFIX/drive_c/users/test user"
roaming="$profile/AppData/Roaming"
data="$roaming/CELSYSUserData/CELSYS"
tools="$data/CLIPStudioPaintVer1_5_0/Tool"
preview="$roaming/CELSYS/CLIPStudioPaint/1.5.0/CacheData"
legacy="$profile/Documents/CELSYS/CLIPStudioCommon/MaterialDB"
mkdir -p "$tools" "$preview/EBWebView" "$legacy" "$tmp/warm-test"
touch "$preview"/{SubToolPreview,PostScriptMap}.sqlite "$preview/EBWebView/cache.db" "$tools/EditImageTool.todb" "$legacy/CatalogMaterial.cmdb"
ln -s "$preview/EBWebView/cache.db" "$tools/EditImageToolDownloadTool.dtdb"
cat > "$tmp/warm-test/head" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" >> "$HOME/warmed"
EOF
chmod +x "$tmp/warm-test/head"
PATH="$tmp/warm-test:/usr/bin" "$launcher/csp-prewarm.sh" 'test user'
diff -u <(printf '%s\n' -q -c 8M -- "$tools/EditImageTool.todb" "$preview"/{SubToolPreview,PostScriptMap}.sqlite) "$HOME/warmed"
mv "$data" "$data.bak"
: > "$HOME/warmed"
PATH="$tmp/warm-test:/usr/bin" "$launcher/csp-prewarm.sh" 'test user'
grep -Fxq "$legacy/CatalogMaterial.cmdb" "$HOME/warmed"
mv "$data.bak" "$data"
for i in {1..9}; do
    mkdir -p "$roaming/CELSYS/CLIPStudioPaint/$i/CacheData"
    touch "$roaming/CELSYS/CLIPStudioPaint/$i/CacheData/SubToolPreview.sqlite"
done
: > "$HOME/warmed"
PATH="$tmp/warm-test:/usr/bin" "$launcher/csp-prewarm.sh" 'test user'
[[ $(grep -c '^/' "$HOME/warmed") == 8 ]]
grep -Fxq "$tools/EditImageTool.todb" "$HOME/warmed"
echo 'ok: bounded database preloading prioritizes brush data, previews and legacy catalogs'

# The login service can cache Paint without starting Wine, loading arbitrary
# plugins or following DLL symlinks. Keep the database budget independent.
paint_dir=${csp%/*}
echo MZ > "$csp"
touch "$paint_dir"/{QmPdkDll,ailia,skia,libfbxsdk,unrelated}.dll
ln -s "$preview/EBWebView/cache.db" "$paint_dir/icuuc65.dll"
cp "$HOME/warmed" "$HOME/databases"
: > "$HOME/warmed"
PATH="$tmp/warm-test:/usr/bin" "$launcher/csp-prewarm.sh" 'test user'
{
    cat "$HOME/databases"
    printf '%s\n' -q -c 96M -- "$csp"
    printf '%s\n' -q -c 8M -- "$paint_dir"/{QmPdkDll,ailia,libfbxsdk,skia}.dll
} > "$HOME/expected"
diff -u "$HOME/expected" "$HOME/warmed"
: > "$HOME/warmed"
CSP_PRELOAD_PAINT=0 PATH="$tmp/warm-test:/usr/bin" "$launcher/csp-prewarm.sh" 'test user'
cmp "$HOME/databases" "$HOME/warmed"
mv "$csp" "$tmp/paint.exe"
ln -s "$tmp/paint.exe" "$csp"
: > "$HOME/warmed"
PATH="$tmp/warm-test:/usr/bin" "$launcher/csp-prewarm.sh" 'test user'
cmp "$HOME/databases" "$HOME/warmed"
mv -fT "$tmp/paint.exe" "$csp"
echo 'ok: login cache reads only the bounded Paint executable and known local DLLs, with an opt-out'
rm "$sys32/mfplat.dll" "$XDG_DATA_HOME/thumbnailers/clip.thumbnailer"
: > "$CALLS"
./install.sh -u > "$tmp/update"
[[ -s "$XDG_DATA_HOME/thumbnailers/clip.thumbnailer" && -s "$sys32/mfplat.dll" ]]
if grep -Eq '^(fc-cache|sudo|wineserver) ' "$CALLS"; then exit 1; fi
backups=("$launcher"/csp-launch.sh.bak.*)
[[ ${#backups[@]} == 1 ]]
echo 'ok: update repairs patches and previews, preserves configuration and skips repeated font caching'

mv "$WINEPREFIX/dxvk.conf" "$tmp/config"
mv "$fonts/wqy-microhei.ttc" "$tmp/font"
echo custom > "$fonts/WQY-MicroHei.TTC"
for kind in empty linked dangling; do
    case $kind in
        empty) : > "$WINEPREFIX/dxvk.conf" ;;
        linked) : > "$tmp/user"; ln -s "$tmp/user" "$WINEPREFIX/dxvk.conf" ;;
        dangling) ln -s "$tmp/dangling" "$WINEPREFIX/dxvk.conf" ;;
    esac
    ./install.sh -u > "$tmp/update"
    [[ ! -s $WINEPREFIX/dxvk.conf && ! -s $tmp/user && ! -e $tmp/dangling ]]
    [[ $kind == empty || -L $WINEPREFIX/dxvk.conf ]]
    [[ $(<"$fonts/WQY-MicroHei.TTC") == custom && ! -e $fonts/wqy-microhei.ttc ]]
    rm "$WINEPREFIX/dxvk.conf"
done
mv "$tmp/config" "$WINEPREFIX/dxvk.conf"
rm "$fonts/WQY-MicroHei.TTC"
mv "$tmp/font" "$fonts/wqy-microhei.ttc"
echo 'ok: custom fonts, empty DXVK configs and live or broken symlinks survive updates'

# Check each executable independently, including a standalone winepath.
expect_incomplete_wine() {
    if "${1:-./install.sh}" --update -n &> "$tmp/error"; then exit 1; fi
    grep -Fq 'run --update-wine' "$tmp/error"
}
for exe in "$runtime"/bin/{wine,wineserver,winepath}; do
    cp -p "$exe" "$tmp/saved"
    : > "$exe"
    expect_incomplete_wine
    mv "$tmp/saved" "$exe"
    chmod a-x "$exe"
    expect_incomplete_wine
    chmod +x "$exe"
done
echo 'ok: update rejects empty or non-executable wine, wineserver and winepath'

# Wine 11.4 ships winepath as a relative symlink to wine.
winepath="$runtime/bin/winepath"
mv "$winepath" "$tmp/winepath"
ln -s wine "$winepath"
mkdir -p "$runtime/lib64"
mv "$runtime/lib/wine" "$runtime/lib64/"
: > "$CALLS"
./install.sh --update -n > "$tmp/plan"
ntdll="$runtime/lib64/wine/x86_64-unix/ntdll.so"
rm "$ntdll"
if ./install.sh --update &> "$tmp/error"; then exit 1; fi
grep -Fq 'run --update-wine' "$tmp/error"
./install.sh --update-wine -n > "$tmp/plan"
[[ ! -s $CALLS && ! -e $ntdll ]]
tar -cf "$archive" -C "$launcher" wine-11.4/bin wine-11.4/lib64
pin_archive
if "$tmp/install.sh" --update-wine &> "$tmp/error"; then exit 1; fi
grep -Fq '64-bit component (ntdll.so, winex11.so, win32u.so, kernel32.dll, winepath.exe)' "$tmp/error"
[[ -s $ft/lib32/libfreetype.so.6 ]]
echo ELF > "$ntdll"
client="${ntdll%/*}/win32u.so"
tar -cf "$archive" -C "$launcher" wine-11.4/bin wine-11.4/lib64
pin_archive
rm "$client"
echo previous > "$runtime/marker"
if "$tmp/install.sh" --update-wine &> "$tmp/error"; then exit 1; fi
grep -q 'FreeType' "$tmp/error"
[[ $(<"$runtime/marker") == previous && ! -e $client && -s $ft/lib32/libfreetype.so.6 ]]
rm "$runtime/marker"
echo ELF > "$client"
tar -cf "$archive" -C "$launcher" wine-11.4
pin_archive
rm "$client"
echo previous > "$runtime/marker"
: > "$CALLS"
if IMPORT_STATUS=3 "$tmp/install.sh" --update-wine &> "$tmp/error"; then exit 1; fi
grep -q 'could not apply Wine registry' "$tmp/error"
[[ $(<"$runtime/marker") == previous && ! -e $client && -z $(find "$launcher" -name '.wine-extract.*' -print -quit) ]]
diff -u - <(grep -E '^systemctl --user (start|stop) |^wine regedit' "$CALLS") <<'EOF'
systemctl --user stop csp-wineserver.service
wine regedit /S -
systemctl --user start csp-wineserver.service
EOF
: > "$CALLS"
if SERVICE_STATUS=3 IMPORT_STATUS=3 "$tmp/install.sh" --update-wine &> "$tmp/error"; then exit 1; fi
grep -q '^wine regedit' "$CALLS"
if grep -Eq '^systemctl --user (start|stop) ' "$CALLS"; then exit 1; fi
[[ $(<"$runtime/marker") == previous && ! -e $client ]]
echo 'ok: an inactive pre-warm service stays inactive during Wine rollback'
: > "$CALLS"
if STOP_STATUS=1 "$tmp/install.sh" --update-wine &> "$tmp/error"; then exit 1; fi
grep -Fq 'Could not stop the wineserver service' "$tmp/error"
if grep -Eq '^(wine|wineserver) ' "$CALLS"; then exit 1; fi
[[ $(<"$runtime/marker") == previous && ! -e $client && -z $(find "$launcher" -name '.wine-extract.*' -print -quit) ]]
echo 'ok: a failed service stop leaves the current Wine in place and skips registry changes'
cat > "$tmp/bin/mv" <<'EOF'
#!/bin/bash
/usr/bin/mv "$@" || exit 1
if [[ ${!#} == "$FAIL_AFTER" ]]; then kill -s "$SIGNAL" "$PPID"; fi
EOF
chmod +x "$tmp/bin/mv"
echo 'previous wine-11.4' > "$launcher/csp-launch.sh"
for sig in HUP TERM; do
    : > "$CALLS"
    if FAIL_AFTER="$launcher/csp-launch.sh" SIGNAL=$sig "$tmp/install.sh" --update-wine &> "$tmp/error"; then exit 1; fi
    [[ $(<"$runtime/marker") == previous && ! -e $client && $(<"$launcher/csp-launch.sh") == 'previous wine-11.4' ]]
    grep -q '^systemctl --user start ' "$CALLS"
    if grep -q '^wine regedit' "$CALLS"; then exit 1; fi
done
rm "$tmp/bin/mv"
echo 'ok: interrupted launcher generation rolls back Wine, defers registry changes and resumes the service'
echo 'ok: FreeType and registry failures after extraction restore the old Wine bundle'
idle_dll="${csp%/*}/dxgi.dll"
cp patches/paint-idle/dxgi.dll "$idle_dll"
printf dxgi > "$sys32/dxgi.dll"
printf d3d11 > "$sys32/d3d11.dll"
for target in "$client" "$ntdll" "$winepath" "$runtime/lib64/wine/x86_64-windows/winepath.exe" "$runtime/lib64/wine/x86_64-unix/winex11.so"; do
    case $target in
        "$winepath") ln -sfn missing "$winepath" ;;
        "$ntdll") rm "$ntdll" ;;
        *) : > "$target" ;;
    esac
    expect_incomplete_wine "$tmp/install.sh"
    : > "$HOME/import.reg"
    "$tmp/install.sh" --update-wine > "$tmp/update"
    if grep -Eq '^"Version"=|AppDefaults' "$HOME/import.reg"; then exit 1; fi
    cmp patches/paint-idle/dxgi.dll "$idle_dll"
    grep -Fq 'repairing incomplete Wine' "$tmp/update"
    [[ -s $target && -L $winepath && $winepath -ef $runtime/bin/wine ]]
done
mv -T "$tmp/winepath" "$winepath"
rm "$idle_dll"
mv "$runtime/lib64/wine" "$runtime/lib/"
echo 'ok: Wine repair restores win32u.so, ntdll.so, winepath, winepath.exe and winex11.so from a complete lib64 archive'

icons="$XDG_DATA_HOME/icons/hicolor"
entries="$XDG_DATA_HOME/applications"
mkdir -p "$icons/512x512/apps"
printf '\211PNG\r\n\032\n\0\0\0\rIHDR\0\0\0\1\0\0\0\1\010\006\0\0\0' > "$icons/512x512/apps/clipstudio.png"
: > "$CALLS"
./install.sh -u > "$tmp/update"
cmp "$icons/512x512/apps/clipstudio.png" "$icons/512x512/apps/clipstudiopaint.png"
if grep -q '^wget ' "$CALLS"; then exit 1; fi
printf 'application/x-clip=other.desktop;clipstudiopaint.desktop;\n' > "$entries/mimeinfo.cache"
echo clipstudiopaint > "$icons/icon-theme.cache"
echo application/x-clip > "$XDG_DATA_HOME/mime/mime.cache"
templates=("$entries/clipstudiopaint.desktop" "$entries/clipstudio.desktop" "$unit" "$launcher/csp-launch.sh")
before=$(stat -c '%i:%y' "${templates[@]}")
: > "$CALLS"
NEED_RELOAD=no ./install.sh -u > "$tmp/update"
[[ $before == "$(stat -c '%i:%y' "${templates[@]}")" ]]
grep -Fxq 'systemctl --user start csp-wineserver.service' "$CALLS"
if grep -q 'daemon-reload' "$CALLS"; then exit 1; fi
if grep -Eq '^(update-desktop-database|gtk-update-icon-cache|update-mime-database|wget) ' "$CALLS"; then exit 1; fi
echo damaged > "$entries/mimeinfo.cache"
echo damaged > "$icons/icon-theme.cache"
echo damaged > "$XDG_DATA_HOME/mime/mime.cache"
chmod a-x "$entries/clipstudiopaint.desktop"
./install.sh -u > "$tmp/update"
[[ -x $entries/clipstudiopaint.desktop ]]
grep -Fxq 'systemctl --user daemon-reload' "$CALLS"
for cmd in update-desktop-database gtk-update-icon-cache update-mime-database; do grep -q "^$cmd " "$CALLS"; done
echo 'ok: unchanged templates and caches stay put; missing icons, modes and cache entries are repaired'

# Standalone (curl | bash) updates must verify even a complete cache.
cache="$XDG_CACHE_HOME/csp-install"
mkdir -p "$cache/patches/thumbnailer"
assets=(patches/dcomp/{dcomp,libwinpthread-1}.dll patches/fonts/wqy-microhei.ttc
        patches/x86_64-windows-wine11.4/{mfplat,mfreadwrite,winegstreamer}.dll
        patches/x86_64-unix-wine11.4/winegstreamer.so)
cp --parents "${assets[@]}" "$cache/"
rev=$(sed -n 's/^ASSET_REV=//p' install.sh)
cp patches/thumbnailer/clip-thumbnailer "$cache/patches/thumbnailer/clip-thumbnailer-$rev"
rel=patches/dcomp/dcomp.dll
echo old > "$cache/$rel"
echo old > "$sys32/dcomp.dll"
echo old > "$launcher/dcomp.dll"
url="https://raw.githubusercontent.com/willyouallow/CSPenguin-Installer/$rev/$rel"
TEST_ASSET_URL="$url" TEST_ASSET_BODY="$rel" bash -s -- -u < install.sh > "$tmp/update"
cmp "$rel" "$cache/$rel-$rev"
cmp "$rel" "$sys32/dcomp.dll"
cmp "$rel" "$launcher/dcomp.dll"
echo 'ok: standalone update skips the old dcomp cache and upgrades both DLL copies'

for rel in "${assets[@]}"; do
    case $rel in
        *.ttc) target="$WINEPREFIX/drive_c/windows/Fonts/${rel##*/}" ;;
        *.so) target="$runtime/lib/wine/x86_64-unix/${rel##*/}" ;;
        *.dll) target="$sys32/${rel##*/}" ;;
    esac
    cached="$cache/$rel"
    if [[ $rel == patches/dcomp/dcomp.dll ]]; then cached+="-$rev"; fi
    echo corrupt > "$cached"
    if bash -s -- -u < install.sh &> "$tmp/error"; then exit 1; fi
    grep -Fq "$rel checksum mismatch (SHA-256)" "$tmp/error"
    cmp "$rel" "$target"
    cp "$rel" "$cached"
done
echo 'ok: standalone update rejects corrupt cached DLLs, shared library and font before copying'

# A bad download of the last optional patch must abort before copying the set.
rel=patches/x86_64-unix-wine11.4/winegstreamer.so
url="https://raw.githubusercontent.com/willyouallow/CSPenguin-Installer/$rev/$rel"
rm "$cache/$rel" "$sys32/mfplat.dll"
echo corrupt > "$tmp/bad-download"
if TEST_ASSET_URL="$url" TEST_ASSET_BODY="$tmp/bad-download" bash -s -- -u < install.sh &> "$tmp/error"; then exit 1; fi
grep -Fq "$rel checksum mismatch (SHA-256)" "$tmp/error"
[[ ! -e "$cache/$rel" && ! -e "$sys32/mfplat.dll" ]]
cmp "$rel" "$runtime/lib/wine/x86_64-unix/winegstreamer.so"

# Local builds are allowed; missing checkout files still use verified downloads.
mkdir -p "$tmp/checkout/patches/dcomp"
cp install.sh "$tmp/checkout/"
echo 'local build' > "$tmp/checkout/patches/dcomp/dcomp.dll"
TEST_ASSET_URL="$url" TEST_ASSET_BODY="$rel" bash "$tmp/checkout/install.sh" -u > "$tmp/update"
[[ $(<"$sys32/dcomp.dll") == 'local build' && ! -e "$tmp/checkout/$rel" ]]
cmp "$rel" "$cache/$rel"
cmp patches/x86_64-windows-wine11.4/mfplat.dll "$sys32/mfplat.dll"
echo 'ok: bad patch download stops the set; verified fallback and local builds work'

# Standalone updates must not reinstall a cached older helper.
helper="$cache/patches/thumbnailer/clip-thumbnailer"
echo outdated > "$helper"
echo corrupt > "$helper-$rev"
if bash -s -- -u < install.sh > "$tmp/error"; then exit 1; fi
grep -Fq 'thumbnailer checksum mismatch' "$tmp/error"
[[ ! -f "$helper-$rev" ]]
cmp patches/thumbnailer/clip-thumbnailer "$HOME/.local/bin/clip-thumbnailer"
cp patches/thumbnailer/clip-thumbnailer "$helper-$rev"
echo outdated > "$HOME/.local/bin/clip-thumbnailer"
bash -s -- -u < install.sh > "$tmp/update"
cmp patches/thumbnailer/clip-thumbnailer "$HOME/.local/bin/clip-thumbnailer"
echo 'ok: standalone update rejects corrupt downloads and replaces the old thumbnailer'

bash -n "$launcher/csp-launch.sh"
bash -n "$launcher/clipstudio-launch.sh"
cat > "$tmp/bin/xprop" <<'EOF'
#!/bin/bash
echo "xprop $*" >> "$CALLS"
echo "_NET_SUPPORTED(ATOM) = _NET_WM_STATE, _NET_CLIENT_LIST_STACKING"
echo "_NET_CLIENT_LIST:  no such atom on any window."
EOF
ln -s /usr/bin/false "$tmp/bin/wmctrl"
chmod +x "$tmp/bin/xprop"
file="$HOME/drawing 01.clip"
printf '%s\n' '[Other]' '"Desktop"="Unrelated"' > "$WINEPREFIX/user.reg"
"$launcher/csp-launch.sh" "$file"
[[ $(<"$HOME/args") == $'2\nZ:'"$file" && $(grep -c '^xprop ' "$CALLS") == 1 ]]
status=0
DISPLAY='' WINE_STATUS=17 "$launcher/csp-launch.sh" || status=$?
[[ $status == 17 && $(<"$HOME/args") == 1 ]]
echo 'ok: XWayland without a window list, filenames with spaces and Wine exit status'

mkdir -p "$WINEPREFIX/dosdevices"
ln -s ../drive_c "$WINEPREFIX/dosdevices/c:"
ln -s / "$WINEPREFIX/dosdevices/z:"
file="$HOME/Тест & 01.clip"
: > "$CALLS"
CSP_WINDOW_FIXES=0 "$launcher/csp-launch.sh" "$file"
[[ $(<"$HOME/args") == $'2\nZ:'"${file//\//\\}" ]]
if grep -Eq '^(winepath|xprop) ' "$CALLS"; then exit 1; fi
: > "$CALLS"
other="$HOME/100% #2.clip"
mkdir "$HOME/drawing folder"
ln -s "$HOME/drawing folder" "$HOME/shortcut"
relative="$HOME/drawing folder/relative drawing.clip"
(cd "$HOME/shortcut" && DISPLAY='' "$launcher/csp-launch.sh" "$file" "./relative drawing.clip" "$other")
diff -u <(printf '%s\n' 4 "Z:${file//\//\\}" "Z:${relative//\//\\}" "Z:${other//\//\\}") "$HOME/args"
[[ $(grep -c '^wine ' "$CALLS") == 1 ]]
if grep -q '^winepath ' "$CALLS"; then exit 1; fi
echo 'ok: a mixed file selection reaches one Paint process with separate arguments'
ln -s "$HOME" "$WINEPREFIX/dosdevices/d:"
DISPLAY='' "$launcher/csp-launch.sh" "$file"
grep -Fxq "winepath --windows -0 -- $file" "$CALLS"
: > "$CALLS"
DISPLAY='' "$launcher/csp-launch.sh" "$file" '-dash.clip' $'line\nbreak.clip' "$other"
diff -u <(printf '%s\n' 5 "Z:$file" 'Z:-dash.clip' $'Z:line\nbreak.clip' "Z:$other") "$HOME/args"
[[ $(grep -c '^winepath ' "$CALLS") == 1 ]]
for fail in missing empty status; do
    : > "$CALLS"
    if DISPLAY='' CONVERT_FAIL=$fail "$launcher/csp-launch.sh" "$file" "$other"; then exit 1; fi
    if grep -q '^wine ' "$CALLS"; then exit 1; fi
done
echo 'ok: remapped selections use one converter and never open a partial result'
rm "$WINEPREFIX/dosdevices/d:"
DISPLAY='' "$launcher/csp-launch.sh" "$WINEPREFIX/drive_c/test.clip"
grep -Fxq "winepath --windows -0 -- $WINEPREFIX/drive_c/test.clip" "$CALLS"
DISPLAY='' "$launcher/csp-launch.sh" '../relative.clip'
grep -Fxq 'winepath --windows -0 -- ../relative.clip' "$CALLS"
"$launcher/csp-launch.sh" --winecfg
grep -Fxq 'wine winecfg.exe' "$CALLS"
grep -Fq "Exec=\"$launcher/csp-launch.sh\" --winecfg" "$XDG_DATA_HOME/applications/clipstudiopaint.desktop"
echo 'ok: default Wine drives skip winepath; remapped drives, relative paths and winecfg use the bundle'

grep -Fq "Exec=\"$launcher/csp-launch.sh\" --wined3d" "$entries/clipstudiopaint.desktop"
WINEDLLOVERRIDES='example=n;*dxgi=n' DISPLAY='' "$launcher/csp-launch.sh" --wined3d "$file" "$other"
[[ $(<"$HOME/overrides") == 'example=n;*dxgi=n;dxgi,*dxgi,d3d11,d3d10core=b' ]]
diff -u <(printf '%s\n' 3 "Z:${file//\//\\}" "Z:${other//\//\\}") "$HOME/args"
CSP_RENDERER=wined3d WINEDLLOVERRIDES='' DISPLAY='' "$launcher/csp-launch.sh"
[[ $(<"$HOME/overrides") == 'dxgi,*dxgi,d3d11,d3d10core=b' ]]
WINEDLLOVERRIDES='example=n' DISPLAY='' "$launcher/csp-launch.sh"
[[ $(<"$HOME/overrides") == 'example=n' ]]
echo 'ok: WineD3D is opt-in, keeps unrelated overrides and passes drawings through'

if command -v python3 >/dev/null; then
    printf '%s\n' '[Software\\Wine\\Explorer] 123' '"Desktop"="CSP"' > "$WINEPREFIX/user.reg"
    # A missing python-xlib must leave the Wine exit status intact.
    python3 -I -S "$launcher/csp-dialogs.py" "$csp"
    : > "$CALLS"
    cat > "$tmp/bin/python3" <<'EOF'
#!/bin/bash
echo "helper $*" >> "$CALLS"
exit 0
EOF
    chmod +x "$tmp/bin/python3"
    status=0
    WAIT_HELPER=1 WINE_STATUS=13 "$launcher/csp-launch.sh" || status=$?
    [[ $status == 13 ]]
    grep -Fxq "helper -I $launcher/csp-dialogs.py $csp" "$CALLS"
    CSP_WINDOW_FIXES=0 "$launcher/csp-launch.sh"
    [[ $(grep -c '^helper ' "$CALLS") == 1 ]]
    if grep -q '^xprop ' "$CALLS"; then exit 1; fi
    : > "$CALLS"
    status=0
    WAIT_HELPER=1 WINE_STATUS=23 "$launcher/clipstudio-launch.sh" || status=$?
    [[ $status == 23 && $(<"$HOME/args") == 1 ]]
    grep -Fxq "helper -I $launcher/csp-dialogs.py $studio" "$CALLS"
    grep -Fxq "wine $studio" "$CALLS"
    CSP_WINDOW_FIXES=0 "$launcher/clipstudio-launch.sh"
    DISPLAY='' "$launcher/clipstudio-launch.sh"
    printf '%s\n' '[Other]' '"Desktop"="Unrelated"' > "$WINEPREFIX/user.reg"
    "$launcher/clipstudio-launch.sh"
    [[ $(grep -c '^helper ' "$CALLS") == 1 && $(grep -c '^wine ' "$CALLS") == 4 ]]
    echo 'ok: CLIP STUDIO uses its own executable, propagates exit status and watches virtual desktops only'
    rm "$tmp/bin/python3" "$WINEPREFIX/user.reg"
    echo 'ok: virtual desktop helper is optional, follows the prefix and can be disabled'
fi

rm "$tmp/bin/wmctrl" "$HOME/pid"
cat > "$tmp/bin/wmctrl" <<'EOF'
#!/bin/bash
if [[ $1 == -lpx ]]; then
    # An existing window from the same executable may also pass the maps check.
    echo "0x0000002a 0 $(cat "$HOME/pid") clipstudiopaint.exe.clipstudiopaint.exe host old canvas"
    echo '0x25 0 1234567 clipstudiopaint.exe.clipstudiopaint.exe host another prefix'
    echo "0x27 0 $(cat "$HOME/pid") other.other host unrelated window"
    echo "0x28 0 $(cat "$HOME/pid") clipstudiopaint.exe.clipstudiopaint.exe host Save As"
    echo "0x26 0 $(cat "$HOME/pid") clipstudiopaint.exe.clipstudiopaint.exe host CSP"
else
    echo "$*" >> "$HOME/fullscreen"
fi
EOF
cat > "$tmp/bin/xprop" <<'EOF'
#!/bin/bash
case "$*" in
    '-root _NET_SUPPORTED'*)
        echo '_NET_SUPPORTED(ATOM) = _NET_CLIENT_LIST'
        if [[ $* == *' _NET_CLIENT_LIST' ]]; then
            echo '_NET_CLIENT_LIST(WINDOW): window id # 0x2, 0x2a, 0x26a'
        fi ;;
    '-root -spy _NET_CLIENT_LIST')
        while [[ ! -s "$HOME/pid" ]]; do sleep 0.01; done
        echo '_NET_CLIENT_LIST(WINDOW): window id # 0x2a, 0x25, 0x26'
        exec sleep 5 ;;
    *'-spy _NET_WM_STATE') echo '_NET_WM_STATE_FULLSCREEN'; exec sleep 5 ;;
    '-id 0x26 '*|'-id 0x0000002a '*) echo '_NET_WM_WINDOW_TYPE_NORMAL' ;;
    *) echo '_NET_WM_WINDOW_TYPE_DIALOG' ;;
esac
EOF
chmod +x "$tmp/bin/wmctrl"
status=0
TEST_WATCHER=1 timeout 4 "$launcher/csp-launch.sh" || status=$?
[[ $status == 19 && $(<"$HOME/fullscreen") == '-ir 0x26 -b remove,fullscreen' ]]
if command -v python3 >/dev/null; then
    rm "$HOME/pid" "$HOME/fullscreen"
    echo MZ > "$csp"
    status=0
    TEST_WATCHER=mapped timeout 4 "$launcher/csp-launch.sh" || status=$?
    [[ $status == 19 && $(<"$HOME/fullscreen") == '-ir 0x26 -b remove,fullscreen' ]]
fi
echo 'ok: EWMH events target only new Paint windows, including a separate Wine child PID'

# The interactive installer reads /dev/tty, including when invoked via curl.
# Supply a private terminal and exercise failure, installation and reinstall.
if command -v python3 >/dev/null; then
    for tool in cabextract unzstd gst-inspect-1.0; do
        ln -sf /usr/bin/true "$tmp/bin/$tool"
    done
    for exe in CSP_512w_setup.exe CSP_504w_setup.exe CSP_410w_setup.exe MicrosoftEdgeWebView2RuntimeInstallerX64.exe; do
        echo cached > "$XDG_CACHE_HOME/csp-install/$exe"
    done
    cat > "$runtime/bin/wine" <<'EOF'
#!/bin/bash
echo "${WINEDLLOVERRIDES:-} $*" >> "$CALLS"
case "$1" in
    wineboot.exe) if [[ -n ${BOOT_DELAY:-} ]]; then sleep "$BOOT_DELAY"; fi; exit "${BOOT_CODE:-0}" ;;
    regedit) cat >> "$HOME/full.reg" ;;
    *MicrosoftEdgeWebView2RuntimeInstallerX64.exe)
        dest="$WINEPREFIX/drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application/1.2.3.4"
        mkdir -p "$dest"
        echo installed > "$dest/msedgewebview2.exe" ;;
    reg) if [[ $2 == query ]]; then printf '    pv    REG_SZ    1.2.3.4\r\n'; fi ;;
esac
EOF
    # If the installer accidentally invokes the system's wineboot, fail locally.
    ln -s /usr/bin/false "$tmp/bin/wineboot"
    run_setup() {
        : > "$CALLS"
        timeout 15 python3 -I - "$@" > "$tmp/boot" <<'PY'
import os, pty, sys
pid, fd = pty.fork()
if not pid:
    os.execl('./install.sh', './install.sh', '--skip-winetricks', *sys.argv[2:])
choice = b'10\n' + os.fsencode(sys.argv[1]) if len(sys.argv) > 1 and sys.argv[1] else os.fsencode(os.environ.get('TEST_PRESET', '1'))
os.write(fd, b'3\n' + choice + b'\n\nn\n')
while True:
    try:
        data = os.read(fd, 8192)
    except OSError:
        break
    if not data:
        break
    os.write(1, data)
raise SystemExit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PY
    }
    for mode in normal delayed verbose; do
        args=() delay=''
        if [[ $mode == delayed ]]; then delay=0.25; fi
        if [[ $mode == verbose ]]; then args=('' --verbose); fi
        status=0
        BOOT_DELAY=$delay BOOT_CODE=53 run_setup "${args[@]}" || status=$?
        [[ $status == 1 ]]
        grep -Fxq 'mscoree,mshtml= wineboot.exe --init' "$CALLS"
        grep -Fq 'initialising prefix failed (exit 53)' "$tmp/boot"
        [[ $(grep -c 'ERROR:' "$tmp/boot") == 1 ]]
    done
    echo 'ok: bundled wineboot, no Mono/Gecko prompts, single diagnostic with exit code'
    personal="$XDG_DATA_HOME/applications/My CLIP STUDIO PAINT profile.desktop"
    echo custom > "$personal"
    tar -cf "$archive" -C "$launcher" wine-11.4
    pin_archive
    kernel32="$runtime/lib/wine/x86_64-windows/kernel32.dll"
    : > "$kernel32"
    (ulimit -Sn 1024; cd "$tmp"; run_setup)
    [[ -s $kernel32 ]]
    grep -Fq 'Wine 11.4 extracted' "$tmp/boot"
    [[ $(grep -c '^REGEDIT4$' "$HOME/full.reg") == 2 ]]
    grep -Fxq '"concrt140"="native,builtin"' "$HOME/full.reg"
    grep -FxA1 '[HKEY_CURRENT_USER\Software\Wine]' "$HOME/full.reg" | grep -Fxq '"Version"="win10"'
    check_profiles() {
        local pair
        for pair in "CLIPStudio.exe:$1" CLIPStudioPaint.exe:win81 msedgewebview2.exe:win7; do
            grep -FxA1 "[HKEY_CURRENT_USER\\Software\\Wine\\AppDefaults\\${pair%:*}]" "$HOME/full.reg" |
                grep -Fxq "\"Version\"=\"${pair#*:}\""
        done
        : > "$HOME/full.reg"
    }
    check_profiles win10
    [[ ! -e "$HOME/.config/systemd/user.conf.d/cspenguin-limits.conf" ]]
    if grep -q 'limits.d/cspenguin.conf' "$CALLS"; then exit 1; fi
    grep -Fq 'MicrosoftEdgeWebView2RuntimeInstallerX64.exe /silent /install' "$CALLS"
    grep -Fq 'all done!' "$tmp/boot"
    rm "$cache/MicrosoftEdgeWebView2RuntimeInstallerX64.exe"
    run_setup "$cache/CSP_512w_setup.exe"
    check_profiles win81
    grep -Fq 'WebView2 Runtime (already installed)' "$tmp/boot"
    if grep -q 'MicrosoftEdgeWebView2RuntimeInstallerX64.exe' "$CALLS"; then exit 1; fi
    [[ $(<"$WINEPREFIX/dxvk.conf") == custom && $(<"$personal") == custom ]]
    echo 'ok: reinstall from cache reuses WebView2, preserves DXVK and personal shortcuts'

    TEST_PRESET=2 run_setup
    check_profiles win10
    TEST_PRESET=3 run_setup
    check_profiles win81
    echo 'ok: only the Studio 5 presets change the manager to win10; Paint and WebView2 keep their profiles'

    echo different > "$HOME/CSP_512w_setup.exe"
    run_setup "$HOME/CSP_512w_setup.exe"
    grep -Fxq "winemenubuilder.exe=d $HOME/CSP_512w_setup.exe" "$CALLS"
    [[ $(<"$cache/CSP_512w_setup.exe") == cached ]]
    for release in 1 2; do
        url="https://example.invalid/CSP_512w_setup.exe?release=$release"
        digest=$(printf '%s' "$url" | sha256sum)
        path="$cache/custom-${digest%% *}.exe"
        echo "$release" > "$path"
        run_setup "$url"
        grep -Fxq "winemenubuilder.exe=d $path" "$CALLS"
    done
    echo 'ok: different local installers and URLs with identical basenames stay separate'

    # Populate a clean prefix from the Wine stub only after the installer
    # has decided whether it is safe to seed font replacements.
    fresh="$tmp/fresh prefix"
    cat > "$runtime/bin/wine" <<'EOF'
#!/bin/bash
case $1 in
    wineboot.exe)
        mkdir -p "$WINEPREFIX/drive_c/windows/system32/gecko/2.47.4/wine_gecko" "${FRESH_PAINT%/*}" "$WINEPREFIX/drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application/1.2.3.4"
        echo MZ > "$FRESH_PAINT"
        echo MZ > "$WINEPREFIX/drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application/1.2.3.4/msedgewebview2.exe" ;;
    regedit) cat >> "$HOME/fresh.reg" ;;
    reg) printf '    pv    REG_SZ    1.2.3.4\r\n' ;;
esac
EOF
    echo cached > "$cache/MicrosoftEdgeWebView2RuntimeInstallerX64.exe"
    fresh_paint="$fresh/${csp#"$WINEPREFIX"/}"
    FRESH_PAINT="$fresh_paint" WINEPREFIX="$fresh" run_setup
    grep -Fxq '"Meiryo"="WenQuanYi Micro Hei"' "$HOME/fresh.reg"
    if grep -q 'Source Han Sans' "$HOME/fresh.reg"; then exit 1; fi
    cmp patches/fonts/wqy-microhei.ttc "$fresh/drive_c/windows/Fonts/wqy-microhei.ttc"
    grep -q 'dxgi.deferSurfaceCreation' "$fresh/dxvk.conf"
    echo 'ok: fresh prefixes still receive the CJK mappings, font and DXVK defaults'
fi

[[ ! -e "$HOME/.magic" ]]
./install.sh -u --file-magic -n > "$tmp/plan"
[[ ! -e "$HOME/.magic" ]]
echo personal > "$HOME/.magic"
./install.sh -u --file-magic > "$tmp/update"
[[ $(<"$HOME/.magic") == personal ]]
mv "$HOME/.magic" "$tmp/my-magic"
ln -s "$tmp/my-magic" "$HOME/.magic"
./install.sh -u --file-magic > "$tmp/update"
[[ $(readlink "$HOME/.magic") == "$tmp/my-magic" ]]
rm "$HOME/.magic"
./install.sh -u --file-magic > "$tmp/update"
[[ $(readlink "$HOME/.magic") == "$launcher/clip.magic" ]]
grep -Fxq '!:mime application/x-clip' "$HOME/.magic"
echo 'ok: file(1) integration is opt-in and preserves existing rules and symlinks'

rc="$XDG_CONFIG_HOME/kwinrulesrc"
cat > "$rc" <<'EOF'
[General]
count=4
rules=alpha,cspenguin-first,cspenguin-second,omega
[alpha]
Description=Personal CSPenguin: notes
[cspenguin-first]
above=true
Description=CSPenguin: CSP subwindows on top
[cspenguin-second]
Description=CSPenguin: Hide Wine ghost windows
[omega]
Description=Keep me
EOF
cp "$rc" "$tmp/old"
limits="$HOME/.config/systemd/user.conf.d/cspenguin-limits.conf"
mkdir -p "${limits%/*}"
echo 'personal limits' > "$limits"
WINEPREFIX="$HOME" bash uninstall.sh <<< n >/dev/null
cmp "$rc" "$tmp/old"
WINEPREFIX="$HOME" bash uninstall.sh <<< y >/dev/null
[[ $(<"$limits") == 'personal limits' ]]
printf '[Manager]\nDefaultLimitNOFILE=524288\n' > "$limits"
cmp "$rc".cspenguin-backup.* "$tmp/old"
[[ -f "$csp" && ! -d "$launcher" && ! -L "$HOME/.magic" ]]
diff -u - "$rc" <<'EOF'
[General]
count=2
rules=alpha,omega
[alpha]
Description=Personal CSPenguin: notes
[omega]
Description=Keep me
EOF
ln -s "$tmp/my-magic" "$HOME/.magic"
bash uninstall.sh <<< y >/dev/null
[[ ! -e "$limits" ]]
[[ $(<"$HOME/.magic") == personal ]]
[[ ! -d "$WINEPREFIX" ]]
grep -Fxq 'rules=alpha,omega' "$rc"
echo 'ok: cancel, preserve custom prefix, remove only owned KWin groups and update their index'
