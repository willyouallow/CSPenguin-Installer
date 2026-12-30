#!/usr/bin/env bash
WINEPREFIX="${WINEPREFIX:-$HOME/.wine-csp}"
LAUNCHER_DIR="$HOME/.local/share/cspenguin"
LAUNCH_SCRIPT="$LAUNCHER_DIR/csp-launch.sh"
WINE_VERSION=$(grep -m1 -oE 'wine-[0-9]+\.[0-9]+' "$LAUNCH_SCRIPT" 2>/dev/null | head -1)
WINE_BIN="$LAUNCHER_DIR/${WINE_VERSION:-wine-11.4}/bin/wine"
SYS32="$WINEPREFIX/drive_c/windows/system32"
CSP_EXE="$WINEPREFIX/drive_c/Program Files/CELSYS/CLIP STUDIO 1.5/CLIP STUDIO PAINT/CLIPStudioPaint.exe"

ok()   { echo "  + $1"; }
warn() { echo "  ! $1"; }
info() { echo "  - $1"; }
indent() {
    local text="${1:-none found}"
    printf '    %s\n' "${text//$'\n'/$'\n    '}"
}

check() {
    local label="$1" path="$2"
    if [[ -e "$path" ]]; then ok "$label"; else warn "$label MISSING ($path)"; fi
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
if [[ -x "$WINE_BIN" ]]; then
    _ver="$("$WINE_BIN" --version 2>/dev/null)"
    if echo "$_ver" | grep -qi 'staging'; then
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
check "dcomp.dll (launcher dir)" "$LAUNCHER_DIR/dcomp.dll"
check "desktop entry: clipstudiopaint" "$HOME/.local/share/applications/clipstudiopaint.desktop"
check "desktop entry: clipstudio" "$HOME/.local/share/applications/clipstudio.desktop"
check "thumbnailer binary" "$HOME/.local/bin/clip-thumbnailer"
check "MIME type: clip.xml" "$HOME/.local/share/mime/packages/clip.xml"
check "thumbnailer entry" "$HOME/.local/share/thumbnailers/clip.thumbnailer"

echo ""
echo "[wineserver service]"
if systemctl --user is-enabled csp-wineserver.service &>/dev/null; then
    _state="$(systemctl --user is-active csp-wineserver.service 2>/dev/null)"
    ok "csp-wineserver.service enabled, state: $_state"
else
    info "csp-wineserver.service not enabled (optional)"
fi

echo ""
echo "[esync / fsync]"
_nofile="$(ulimit -n 2>/dev/null || echo 0)"
if [[ "$_nofile" -ge 524288 ]]; then
    ok "file descriptor limit: $_nofile"
else
    warn "file descriptor limit: $_nofile (should be 524288 for esync)"
fi
if [[ -f /etc/security/limits.d/cspenguin.conf ]]; then ok "limits.d entry found"; else info "no limits.d entry"; fi

echo ""
echo "[vulkan]"
if command -v vulkaninfo &>/dev/null; then
    _vkout="$(vulkaninfo --summary 2>/dev/null)" \
        || _vkout="$(vulkaninfo 2>/dev/null)"
    echo "$_vkout" | grep -E 'deviceName|driverVersion' | head -5 | sed 's/^/  /' \
        || warn "vulkaninfo returned no device info"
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
echo "  xinput:"
_xinput_list="$(xinput list 2>/dev/null)"
_xinput_tablets="$(echo "$_xinput_list" | grep -Ei 'wacom|huion|tablet|stylus|pen')"
if [[ -n "$_xinput_tablets" ]]; then
    indent "$_xinput_tablets"
    _stylus_line="$(echo "$_xinput_tablets" | grep -Ei 'stylus|pen' | head -1)"
    [[ -z "$_stylus_line" ]] && _stylus_line="$(echo "$_xinput_tablets" | head -1)"
    _dev_id="$(echo "$_stylus_line" | grep -o 'id=[0-9]*' | head -1 | cut -d= -f2)"
    if [[ -n "$_dev_id" ]]; then
        echo "  pressure axis (device $_dev_id):"
        xinput list-props "$_dev_id" 2>/dev/null | grep -i 'pressure\|abs' | sed 's/^/    /' || echo "    (none)"
    fi
else
    echo "    none found (or xinput not installed)"
fi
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

echo ""
