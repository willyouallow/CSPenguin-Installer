#!/usr/bin/env bash
ok()   { echo "  + $1"; }
warn() { echo "  ! $1"; }
info() { echo "  - $1"; }

# Inspect device classes only. Do not start Wine or capture input events.
check_tablet() {
    local display=X11 devices
    echo "[tablet]"
    if [[ -n ${WAYLAND_DISPLAY:-} || ${XDG_SESSION_TYPE:-} == wayland ]]; then
        display=XWayland
    fi
    if [[ -z ${DISPLAY:-} ]]; then
        warn "DISPLAY is not set; cannot query XInput on $display"
    elif ! command -v xinput >/dev/null; then
        warn "xinput not found; install xinput to check tablet visibility on $display"
    elif ! devices=$(LC_ALL=C xinput list --long 2>&1); then
        warn "cannot query XInput on $display; check DISPLAY and access to the X server"
    else
        # A client with just DISPLAY can still get the XWayland warning on stderr.
        if [[ $devices == *'WARNING: running xinput against an Xwayland server.'* ]]; then
            display=XWayland
        fi
        ok "XInput available on $display"
        # Keep each axis with its own device. Pads and erasers can precede the pen.
        LC_ALL=C awk '
            function report() {
                if (id == "") return
                seen = 1
                printf "  %s Stylus candidate (id=%s): %s\n", (pressure ? "+" : "!"), id,
                    (pressure ? "pressure axis visible (Abs Pressure)" : "no labeled pressure axis")
            }
            /[[:space:]]id=[0-9]+[[:space:]]+\[/ {
                report()
                id = ""; pressure = 0
                if ($0 !~ /\[slave[[:space:]]+pointer/) next
                match($0, /id=[0-9]+/)
                name = tolower(substr($0, 1, RSTART-1))
                if (name ~ /(^|[^a-z])(pad|eraser|cursor|puck|mouse|finger)([^a-z]|$)/) next
                # "Pen and touch" can be part of the model name before the tool suffix.
                if (name ~ /touch/ && name !~ /(^|[^a-z])(pen|stylus)(:[0-9]+)?[[:space:]]*$/) next
                if (name !~ /(^|[^a-z])(stylus|pen|tablet|wacom|huion|uclogic)([^a-z]|$)/) next
                id = substr($0, RSTART+3, RLENGTH-3)
                next
            }
            /Type:[[:space:]]+XITouchClass/ { id = "" }
            /^[[:space:]]*Label:[[:space:]]+Abs Pressure[[:space:]]*$/ { pressure = 1 }
            END {
                report()
                if (!seen) print "  ! No stylus candidate visible in XInput"
            }
        ' <<< "$devices"
    fi
    if [[ $display == XWayland ]]; then
        info "Wayland: XWayland may expose virtual devices; native Wayland input is not checked"
    fi
    info "XInput cannot confirm Wintab support in Wine or working pen pressure in Paint."
    info "Check Wintab under Preferences > Tablet in Paint."
    info "With a physical pen and a pressure-sensitive brush, compare light and firm strokes."
}

if [[ ${1:-} == --tablet ]]; then
    check_tablet
    exit 0
fi

WINEPREFIX="${WINEPREFIX:-$HOME/.wine-csp}"
LAUNCHER_DIR="$HOME/.local/share/cspenguin"
LAUNCH_SCRIPT="$LAUNCHER_DIR/csp-launch.sh"
WINE_VERSION=$(grep -m1 -oE 'wine-[0-9]+\.[0-9]+' "$LAUNCH_SCRIPT" 2>/dev/null | head -1)
WINE_DIR="$LAUNCHER_DIR/${WINE_VERSION:-wine-11.4}"
WINE_BIN="$WINE_DIR/bin/wine"
FREETYPE_DIR="$WINE_DIR/lib/freetype2-2.13.2"
SYS32="$WINEPREFIX/drive_c/windows/system32"
CSP_EXE="$WINEPREFIX/drive_c/Program Files/CELSYS/CLIP STUDIO 1.5/CLIP STUDIO PAINT/CLIPStudioPaint.exe"

indent() {
    local text="${1:-none found}"
    printf '    %s\n' "${text//$'\n'/$'\n    '}"
}

check() {
    local label="$1" path="$2"
    if [[ -e "$path" ]]; then ok "$label"; else warn "$label MISSING ($path)"; fi
}

check_shell_folders() {
    local link
    # A missing Desktop target can leave the Save As folder list empty even
    # when the selected document directory is accessible.
    for link in "$WINEPREFIX"/drive_c/users/*/{Desktop,Documents}; do
        if [[ -L $link && ! -d $link ]]; then
            warn "Wine ${link##*/} link has no accessible directory: $link"
            info "check the link target or mount before reopening Save As"
        fi
    done
}

# Read only the saved Wine profiles. Starting Wine to query its registry can
# itself start the desktop and update the prefix. Never log incoming URLs.
check_compatibility() {
    local scheme handler
    echo "[CLIP STUDIO compatibility]"
    if [[ -r $WINEPREFIX/user.reg ]]; then
        LC_ALL=C awk '
            BEGIN {
                app[1]="CLIPStudio.exe"; app[2]="CLIPStudioPaint.exe"; app[3]="msedgewebview2.exe"
            }
            /^\[/ { section=tolower($1); next }
            tolower($0) ~ /^"version"="[a-z0-9.]+"$/ { split($0, fields, "\""); version[section]=fields[4] }
            END {
                base=version["[software\\\\wine]"]
                print "  - Saved Wine default: " (base ? base : "no override")
                for (i=1; i<=3; i++) {
                    value=version["[software\\\\wine\\\\appdefaults\\\\" tolower(app[i]) "]"]
                    print "  - " app[i] ": " (value ? value : "inherits default")
                }
            }
        ' "$WINEPREFIX/user.reg"
    else
        warn "Wine profiles unavailable: user.reg missing or unreadable"
    fi
    if ! command -v xdg-mime >/dev/null; then
        info "xdg-mime unavailable; desktop URL handlers were not checked"
        return
    fi
    for scheme in https clipstudio clipstudiopaint; do
        handler=$(xdg-mime query default "x-scheme-handler/$scheme" 2>/dev/null) || handler=''
        if [[ $handler == *.desktop && $handler != *[[:cntrl:]]* ]]; then
            info "$scheme: Linux handler $handler"
        else
            info "$scheme: no default Linux handler detected"
        fi
    done
}

if [[ ${1:-} == --compat ]]; then
    check_compatibility
    exit 0
fi

# Keep the standalone diagnostic usable without downloading or sourcing an
# installer. tests/paint-ui.sh checks these identities against install.sh.
paint_hash() {
    local sum
    # The installer accepts linked system DXVK files when their contents match.
    [[ -f $1 && -s $1 && -r $1 && ( ! -L $1 || ${2:-} == system ) ]] || return 1
    sum=$(sha256sum < "$1" 2>/dev/null) || return 1
    printf '%s' "${sum%% *}"
}

check_paint() (
    local server="$WINE_DIR/bin/wineserver" dir=${CSP_EXE%/*} pid file hash i
    local alt="$WINE_DIR/lib64/wine/x86_64-unix/win32u.so" conflict=0
    local -a files=("$server" "$WINE_DIR/lib/wine/x86_64-unix/win32u.so")
    local -a stock=(64489e62e6faf2e88daedc3d427c001ec59be10a9fd60191db20370636374c82
                    482238c175dfd1b4734ecea41273c4689f3a6b6fdd8e707176c29346801a0db2)
    local -a patched=(25aaaa598108edc2db0041c51a4327e22281d1586d8c75bdca57731fe4eac6f1
                      02a83e8eb89db28152e0af0c4f5cac44fd50efc905c8602df43d6b266d12c188)
    local -a state=()
    echo '[Paint optimizations]'
    if ! command -v sha256sum >/dev/null; then warn 'sha256sum unavailable'; return; fi
    if [[ ! -f $CSP_EXE ]]; then warn 'Paint missing; check WINEPREFIX'; return; fi
    if [[ $WINE_VERSION == wine-11.4 ]]; then
        if [[ -e $alt || -L $alt || -e $alt.csp-stock || -L $alt.csp-stock ]]; then
            file=${files[1]}
            if [[ ! ${file%/*} -ef ${alt%/*} && ( -e $file || -L $file || -e $file.csp-stock || -L $file.csp-stock ) ]]; then
                warn 'Conflicting win32u.so files or backups in lib and lib64. Check both directories first.'
                conflict=1
            else
                files[1]=$alt
            fi
        fi
        for i in 0 1; do
            file=${files[i]}
            hash=$(paint_hash "$file")
            if [[ ! -x $file || -z $hash ]]; then state[i]=unavailable
            elif [[ $hash == "${stock[i]}" ]]; then state[i]=stock
            elif [[ $hash == "${patched[i]}" ]]; then state[i]=patched
            else state[i]=unknown; fi
            if [[ ${state[i]} == patched || -e $file.csp-stock || -L $file.csp-stock ]] &&
               [[ $(paint_hash "$file.csp-stock") != "${stock[i]}" ]]; then
                warn "${file##*/}.csp-stock missing or invalid; check the backup before restoring"
            elif [[ ${state[i]} == stock && $file -ef $file.csp-stock ]]; then
                warn "${file##*/} shares its backup; close Wine and run install.sh --restore-ui to separate the files"
            fi
        done
        case "$conflict ${state[*]}" in
            '1 '*) ;;
            '0 patched patched') ok 'Tool switching: --paint-ui pair installed' ;;
            '0 stock stock') info 'Tool switching: stock Wine 11.4' ;;
            *) warn "Check Wine pair: wineserver=${state[0]}, win32u.so=${state[1]}" ;;
        esac
        pid=$(systemctl --user show csp-wineserver.service -p MainPID --value 2>/dev/null) || pid=''
        if [[ $pid =~ ^[1-9][0-9]*$ && -e /proc/$pid/exe ]]; then
            if [[ /proc/$pid/exe -ef $server ]]; then
                ok 'Pre-warm service uses the installed wineserver'
            else
                warn 'Pre-warm service uses a different executable; save your work and log out and back in after a Wine change'
            fi
        elif [[ $pid == 0 ]]; then
            info 'Pre-warm service has no running main process'
        else
            info 'Could not check the pre-warm service executable'
        fi
    else
        info 'Tool switching: Wine 11.4 launcher not detected; skipping pair check'
    fi
    shopt -s nullglob
    local -a dxgi=("$dir"/[dD][xX][gG][iI].[dD][lL][lL]) d3d=("$dir"/[dD]3[dD]11.[dD][lL][lL])
    local -a sys_dxgi=("$SYS32"/[dD][xX][gG][iI].[dD][lL][lL]) sys_d3d=("$SYS32"/[dD]3[dD]11.[dD][lL][lL])
    if [[ -L $dir ]]; then
        warn 'Idle CPU: the Paint directory is a symlink; the installer will leave it alone'
    elif (( ! ${#dxgi[@]} )); then
        info 'Idle CPU: no Paint-local DXGI'
    elif (( ${#dxgi[@]} != 1 )) || [[ $(paint_hash "${dxgi[0]}") != 5832899d5b7e028a162f4cae64bcfd4088452fb60eb65f8fa321f57153c8d26a ]]; then
        warn 'Idle CPU: unrecognized, linked or duplicate Paint-local DXGI; check manually'
    elif (( ${#d3d[@]} || ${#sys_dxgi[@]} != 1 || ${#sys_d3d[@]} != 1 )) ||
         [[ $(paint_hash "${sys_dxgi[0]}" system) != e3c1178eb7f0dd59f91bcfcc257549e5b9cfdb5e8508719293de7f8704f53160 ||
            $(paint_hash "${sys_d3d[0]}" system) != 0a203b6255c893430f0a8461c618962df04e62aa41538d5a875b21868317cf9f ]]; then
        warn 'Idle CPU: cannot verify DXVK 3.1.1 pair; close Paint and run install.sh --restore-idle before changing DXVK'
    else
        ok 'Idle CPU: --paint-idle installed with matching DXVK 3.1.1'
    fi
    info 'These checks describe installed files. A running Paint process can still use older files or session overrides.'
)

if [[ ${1:-} == --paint ]]; then
    check_paint
    exit 0
fi

check_runtime_libs() {
    local label="$1" path="$2" deps missing
    if [[ ! -f $path ]]; then warn "$label MISSING ($path)"; return; fi
    if ! deps=$(LC_ALL=C LD_LIBRARY_PATH="$_wine_libs" ldd "$path" 2>&1); then
        warn "cannot check $label: $deps"
        return
    fi
    missing=$(awk '$2 == "=>" && $3 == "not" && $4 == "found" {print $1}' <<< "$deps")
    if [[ -z $missing ]]; then ok "$label dependencies"; return; fi
    warn "$label missing dependencies: ${missing//$'\n'/, }"
    if [[ $missing == *libbz2.so.1.0* ]]; then
        info "run install.sh --update to check for a compatible libbz2.so.1 and link it inside the FreeType bundle"
    fi
    if [[ $missing == *libX11.so.6* ]]; then
        info "32-bit X11: libX11.i686 (Fedora), libx11-6:i386 (Debian/Ubuntu), lib32-libx11 (Arch)"
    fi
    if [[ $missing == *libXext.so.6* ]]; then
        info "32-bit Xext: libXext.i686 (Fedora), libxext6:i386 (Debian/Ubuntu), lib32-libxext (Arch)"
    fi
}

echo ""
echo "[system]"
grep -E '^(NAME|VERSION)=' /etc/os-release 2>/dev/null | sed 's/^/  /'
info "kernel: $(uname -r)"
info "desktop: ${XDG_CURRENT_DESKTOP:-unknown}"
if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
    info "display: Wayland ($WAYLAND_DISPLAY)"
    if [[ -n "${DISPLAY:-}" ]] && xprop -root _NET_SUPPORTED &>/dev/null; then
        ok "XWayland available ($DISPLAY)"
    else
        warn "XWayland unavailable or not detected; Wine tablet input may be limited"
    fi
elif [[ -n "${DISPLAY:-}" ]]; then
    ok "display: X11 ($DISPLAY)"
else
    warn "display: not set"
fi

echo ""
echo "[bundled wine]"
_wine_libs="$FREETYPE_DIR/lib64:$FREETYPE_DIR/lib32"
IFS=':;' read -r -a _dirs <<< "${LD_LIBRARY_PATH:-}"
for _dir in "${_dirs[@]}"; do
    [[ -z $_dir || $_dir == "$FREETYPE_DIR/lib64" || $_dir == "$FREETYPE_DIR/lib32" ]] || _wine_libs+=":$_dir"
done
if [[ ! -x /lib/ld-linux.so.2 ]]; then
    warn "32-bit loader MISSING (/lib/ld-linux.so.2); cannot check 32-bit libraries"
    info "install glibc.i686 (Fedora), libc6:i386 (Debian/Ubuntu) or lib32-glibc (Arch)"
else
    ok "32-bit loader /lib/ld-linux.so.2"
    _x11="$WINE_DIR/lib/wine/i386-unix/winex11.so"
    [[ -f $_x11 ]] || _x11="$WINE_DIR/lib32/wine/i386-unix/winex11.so"
    # This driver imports Wine's own ntdll.so and win32u.so alongside X11.
    _wine_libs="${_x11%/*}:$_wine_libs" check_runtime_libs "32-bit winex11.so" "$_x11"
    check_runtime_libs "32-bit FreeType" "$FREETYPE_DIR/lib32/libfreetype.so.6"
fi
check_runtime_libs "64-bit FreeType" "$FREETYPE_DIR/lib64/libfreetype.so.6"
if [[ -x "$WINE_BIN" ]]; then
    if ! _ver=$(LD_LIBRARY_PATH="$_wine_libs" "$WINE_BIN" --version 2>&1); then
        warn "cannot run bundled Wine: $_ver"
    elif echo "$_ver" | grep -qi 'staging'; then
        warn "version: $_ver (staging detected — should be plain wine-11.4)"
    else
        ok "version: $_ver"
    fi
    if grep -Fq "${WINE_BIN%/wine}" "$LAUNCH_SCRIPT" 2>/dev/null; then
        ok "launch script points to bundled wine"
    else
        warn "launch script may not point to bundled wine"
        info "wine path in csp-launch.sh: $(grep 'WINE_DIR\|wine-' "$LAUNCHER_DIR/csp-launch.sh" 2>/dev/null | head -1 | sed 's/^ *//')"
    fi
else
    warn "bundled wine binary not found at $WINE_BIN"
    info "contents of $LAUNCHER_DIR:"
    find "$LAUNCHER_DIR" -mindepth 1 -maxdepth 1 -printf '    %f\n' 2>/dev/null || echo "    (directory not found)"
fi
_sys_wine="$(wine --version 2>/dev/null || echo 'not found')"
info "system wine: $_sys_wine"

echo ""
echo "[wineprefix]"
if [[ -d "$WINEPREFIX" ]]; then
    ok "prefix found: $WINEPREFIX"
    check "CSP executable" "$CSP_EXE"
    check_shell_folders
    check "dxvk.conf" "$WINEPREFIX/dxvk.conf"
    check "dcomp.dll (sys32)" "$SYS32/dcomp.dll"
    check "libwinpthread-1.dll (sys32)" "$SYS32/libwinpthread-1.dll"
    check "mfplat.dll (sys32)" "$SYS32/mfplat.dll"
    check "mfreadwrite.dll (sys32)" "$SYS32/mfreadwrite.dll"
    check "winegstreamer.dll (sys32)" "$SYS32/winegstreamer.dll"
    check "CJK font: WenQuanYi Micro Hei" "$WINEPREFIX/drive_c/windows/Fonts/wqy-microhei.ttc"
    _wt_log="$WINEPREFIX/winetricks.log"
    if [[ -f "$_wt_log" ]]; then
        for pkg in corefonts vcrun2022 dotnet48 dxvk vkd3d; do
            if grep -qx "$pkg" "$_wt_log"; then ok "winetricks: $pkg"; else warn "winetricks: $pkg NOT in log"; fi
        done
    else
        warn "winetricks.log not found — winetricks may not have run"
    fi
else
    warn "wineprefix not found at $WINEPREFIX"
fi

echo ""
echo "[launcher]"
check "csp-launch.sh" "$LAUNCHER_DIR/csp-launch.sh"
check "clipstudio-launch.sh" "$LAUNCHER_DIR/clipstudio-launch.sh"
if awk '
    /^\[/ { explorer = $1 == "[Software\\\\Wine\\\\Explorer]" }
    explorer && /^"Desktop"=".+"$/ { found = 1; exit }
    END { exit !found }
' "$WINEPREFIX/user.reg" 2>/dev/null; then
    info "Wine virtual desktop configured"
    if [[ -f $LAUNCHER_DIR/csp-dialogs.py ]] && python3 -I -c 'import Xlib' &>/dev/null; then
        ok "Paint dialog helper and Python Xlib available"
    else
        info "optional dialog fix: update CSPenguin and install python3-xlib (Arch: python-xlib)"
    fi
fi
check "dcomp.dll (launcher dir)" "$LAUNCHER_DIR/dcomp.dll"
check "desktop entry: clipstudiopaint" "$HOME/.local/share/applications/clipstudiopaint.desktop"
check "desktop entry: clipstudio" "$HOME/.local/share/applications/clipstudio.desktop"
check "thumbnailer binary" "$HOME/.local/bin/clip-thumbnailer"
check "MIME type: clip.xml" "$HOME/.local/share/mime/packages/clip.xml"
check "thumbnailer entry" "$HOME/.local/share/thumbnailers/clip.thumbnailer"

echo ""
check_paint
echo ""
echo "[wineserver service]"
if systemctl --user is-enabled csp-wineserver.service &>/dev/null; then
    _state="$(systemctl --user is-active csp-wineserver.service 2>/dev/null)"
    ok "csp-wineserver.service enabled, state: $_state"
    if [[ -x $LAUNCHER_DIR/csp-prewarm.sh ]]; then ok "brush database preloader installed"; fi
else
    info "csp-wineserver.service not enabled (optional)"
fi

echo ""
echo "[Wine synchronization]"
info "file descriptor limits (soft/hard): $(ulimit -Sn)/$(ulimit -Hn)"
if [[ -c /dev/ntsync && -r /dev/ntsync ]]; then
    ok "NTSync device available (/dev/ntsync)"
    _pid=$(systemctl --user show csp-wineserver.service -p MainPID --value 2>/dev/null) || _pid=''
    if [[ $_pid =~ ^[1-9][0-9]*$ && /proc/$_pid/exe -ef $WINE_DIR/bin/wineserver ]]; then
        for _fd in /proc/"$_pid"/fd/*; do
            if [[ $_fd -ef /dev/ntsync ]]; then ok "CSP wineserver has /dev/ntsync open"; break; fi
        done
    fi
else
    info "NTSync device unavailable; Wine can use server synchronization"
fi

echo ""
echo "[vulkan]"
if command -v vulkaninfo &>/dev/null; then
    if ! _vkout=$(vulkaninfo --summary 2>/dev/null) && ! _vkout=$(vulkaninfo 2>/dev/null); then
        warn "vulkaninfo failed; check the Vulkan driver and device access"
    elif [[ $_vkout == *deviceName* ]]; then
        awk '/deviceName|driverVersion/ { print "  " $0 }' <<< "$_vkout"
    else
        warn "vulkaninfo returned no device info"
    fi
else
    warn "vulkaninfo not found (install vulkan-tools to check)"
fi

echo ""
echo "[tablet drivers]"
echo "  kernel modules:"
_modules="$(lsmod | grep -Ei 'wacom|uclogic|hid_huion|tablet')"
indent "$_modules"
echo "  input devices:"
_inputdevs="$(grep -A5 -Ei 'wacom|huion|tablet|stylus|pen' /proc/bus/input/devices 2>/dev/null)"
indent "$_inputdevs"
echo "  packages:"
if [[ -f /etc/redhat-release ]] && command -v rpm &>/dev/null; then
    for pkg in xorg-x11-drv-wacom libwacom libwacom-data; do
        if rpm -q --quiet "$pkg"; then
            ok "$pkg: installed"
        else
            info "$pkg: not installed"
        fi
    done
elif command -v dpkg &>/dev/null; then
    for pkg in xserver-xorg-input-wacom libwacom2 libwacom-common; do
        if dpkg -l "$pkg" 2>/dev/null | grep -q '^ii'; then
            ok "$pkg: installed"
        else
            info "$pkg: not installed"
        fi
    done
else
    info "skipping package checks on this distribution"
fi

check_tablet

echo ""
