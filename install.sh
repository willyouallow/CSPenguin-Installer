#!/usr/bin/env bash
set -Eeuo pipefail

VERBOSE=0
SKIP_WINETRICKS=0
FILE_MAGIC=0
DRY_RUN=0
UPDATE_WINE=0
UPDATE_ONLY=0
PAINT_UI=''
for arg in "$@"; do
    case "$arg" in
        --verbose|-v) VERBOSE=1 ;;
        --skip-winetricks|-s) SKIP_WINETRICKS=1 ;;
        --file-magic) FILE_MAGIC=1 ;;
        --dry-run|-n) DRY_RUN=1 ;;
        --update-wine|-w) UPDATE_WINE=1 ;;
        --update|-u) UPDATE_ONLY=1 ;;
        --paint-ui|--restore-ui|--paint-idle|--restore-idle)
            [[ -z $PAINT_UI ]] || { echo 'Choose one Paint operation.' >&2; exit 2; }
            PAINT_UI=$arg ;;
        --help|-h)
            echo 'Usage: install.sh [--update | --update-wine | --paint-ui | --restore-ui | --paint-idle | --restore-idle] [--dry-run] [--verbose] [--skip-winetricks] [--file-magic]'
            echo '  --file-magic  Register .clip with file(1) via ~/.magic if unused (install or --update).'
            echo '  --paint-ui    Enable faster tool switching on bundled Wine 11.4 (glibc 2.38+).'
            echo '  --restore-ui  Restore the two original Wine files saved by --paint-ui.'
            echo '  --paint-idle  Reduce idle CPU in Paint with DXVK 3.1.1 (from checkout only).'
            echo '  --restore-idle  Remove the optional Paint-local DXGI library.'
            exit 0 ;;
        *) echo "Unknown option: $arg (see --help)" >&2; exit 2 ;;
    esac
done
if [[ -n $PAINT_UI ]] && (( UPDATE_WINE || UPDATE_ONLY || FILE_MAGIC || SKIP_WINETRICKS )); then
    echo 'Run the Paint operation separately from other install or update options.' >&2
    exit 2
fi
if (( UPDATE_WINE && UPDATE_ONLY )); then
    echo 'Choose either --update or --update-wine.' >&2
    exit 2
fi
if (( UPDATE_WINE && FILE_MAGIC )); then
    echo 'Use --file-magic with --update or a full install.' >&2
    exit 2
fi

DOWNLOAD_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/csp-install"
REPO="willyouallow/CSPenguin-Installer"

# colors
_setup_colors() {
    if [[ -t 1 ]] && [[ "${TERM:-dumb}" != "dumb" ]] \
       && command -v tput &>/dev/null \
       && [[ "$(tput colors 2>/dev/null || echo 0)" -ge 256 ]]; then
        TEAL='\033[38;5;30m'
        AMBER='\033[38;5;179m'
        YELLOW='\033[38;5;178m'
        RED='\033[38;5;160m'
        BOLD='\033[1m'
        DIM='\033[2m'
        RESET='\033[0m'
    else
        TEAL='' AMBER='' YELLOW='' RED='' BOLD='' DIM='' RESET=''
    fi
}
_setup_colors

# formatting
TOTAL_STEPS=7
STEP=0

# _log writes a plain-text (no ANSI codes) trail of what happened to
# LOG_FILE, independent of what run() captures from external commands.
_log() { [[ -n "${LOG_FILE:-}" ]] && echo "$1" >> "$LOG_FILE" 2>/dev/null; }

step() {
    STEP=$((STEP + 1))
    echo ""
    echo -e "  ${TEAL}│${RESET} ${TEAL}${BOLD}[${STEP}/${TOTAL_STEPS}] $1${RESET}"
    _log "[STEP ${STEP}/${TOTAL_STEPS}] $1"
}

ok()   { echo -e "  ${TEAL}│${RESET} ${AMBER}+${RESET} $1"; _log "OK: $1"; }
warn() { echo -e "  ${TEAL}│${RESET} ${YELLOW}!${RESET} ${YELLOW}$1${RESET}"; _log "WARN: $1"; }
info() { echo -e "  ${TEAL}│${RESET} ${DIM}- $1${RESET}"; _log "INFO: $1"; }
gap()  { echo -e "  ${TEAL}│${RESET}"; }
msg()  { echo -e "  ${TEAL}│${RESET} $1"; _log "$1"; }

die() {
    echo ""
    echo -e "  ${RED}✗ ERROR:${RESET} $1"
    [[ -n "${LOG_FILE:-}" ]] && echo -e "  ${DIM}log: $LOG_FILE${RESET}"
    echo -e "  ${DIM}https://github.com/$REPO/issues${RESET}"
    _log "ERROR: $1"
    exit 1
}

# catch and log command failures
_on_error() {
    local _exit=$? _line="$1" _cmd="$2"
    _log "UNEXPECTED ERROR at line ${_line} (exit ${_exit}): ${_cmd}"
    echo ""
    echo -e "  ${RED}✗ ERROR:${RESET} unexpected failure at line ${_line}: ${_cmd} (exit ${_exit})"
    [[ -n "${LOG_FILE:-}" ]] && echo -e "  ${DIM}log: $LOG_FILE${RESET}"
    echo -e "  ${DIM}https://github.com/$REPO/issues${RESET}"
}

# cleanup
_started_prefix=0
_committed=0
_resume_prewarm=0
_wine_stage=''
_idle_stage=''
_file_stages=()
_file_targets=()
_launcher_backups=()
_locks=()
cleanup() {
    local lock rollback=$((1 - _committed))
    (( ! DRY_RUN )) || return 0
    trap - ERR
    trap '' HUP INT TERM
    # Cancelling the menu or a failed download must not stop the user's Wine session.
    if (( _started_prefix )); then
        WINEPREFIX="$WINEPREFIX" "$WINESERVER_BIN" -k 2>/dev/null || true
    fi
    _finish_files "$rollback"
    _finish_wine "$rollback"
    if (( rollback && ${#_launcher_backups[@]} )); then rm -f -- "${_launcher_backups[@]}" || :; fi
    if (( _resume_prewarm )); then
        systemctl --user start csp-wineserver.service 2>/dev/null || echo 'Could not resume wineserver service' >&2
    fi
    if [[ -n $_idle_stage ]]; then rm -f -- "$_idle_stage"; fi
    # Wine may have inherited descriptors. Explicitly release our locks.
    for lock in "${_locks[@]}"; do flock -u "$lock" || :; done
}

# paths
_candidate="$(cd "$(dirname "${BASH_SOURCE[0]:-/}")" 2>/dev/null && pwd)"
if [[ -n "${BASH_SOURCE[0]:-}" && -d "$_candidate/patches" && ! "$_candidate" -ef "$DOWNLOAD_DIR" ]]; then
    SCRIPT_DIR="$_candidate"
else
    SCRIPT_DIR="$DOWNLOAD_DIR"
fi

WINEPREFIX="${WINEPREFIX:-$HOME/.wine-csp}"
WINEARCH=win64

WINE_VERSION="11.4"
WINE_URL="https://github.com/Kron4ek/Wine-Builds/releases/download/${WINE_VERSION}/wine-${WINE_VERSION}-amd64.tar.xz"
# Kron4ek/Wine-Builds release asset digest for wine-11.4-amd64.tar.xz.
WINE_SHA256=b98761339edb5cf9a3f622fa08de2d4b453ab96e2b5d8a612aa3687ea6ec523f
FREETYPE_VERSION="2.13.2"
FREETYPE_URL="https://archive.archlinux.org/packages/f/freetype2/freetype2-${FREETYPE_VERSION}-1-x86_64.pkg.tar.zst"
FREETYPE32_URL="https://archive.archlinux.org/packages/l/lib32-freetype2/lib32-freetype2-${FREETYPE_VERSION}-1-x86_64.pkg.tar.zst"
WEBVIEW2_URL="https://msedge.sf.dl.delivery.mp.microsoft.com/filestreamingservice/files/76eb3dc4-7851-45b7-a392-460523b0e2bb/MicrosoftEdgeWebView2RuntimeInstallerX64.exe"
WEBVIEW2_INSTALLER="$DOWNLOAD_DIR/MicrosoftEdgeWebView2RuntimeInstallerX64.exe"
WEBVIEW2_APP="$WINEPREFIX/drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application"
WINETRICKS_URL="https://raw.githubusercontent.com/Winetricks/winetricks/master/src/winetricks"
GECKO_VERSION="2.47.4"
GECKO_URL="https://dl.winehq.org/wine/wine-gecko/${GECKO_VERSION}/wine-gecko-${GECKO_VERSION}-x86_64.msi"
GECKO_MSI="$DOWNLOAD_DIR/wine-gecko-${GECKO_VERSION}-x86_64.msi"
GECKO_SHA="e590b7d988a32d6aa4cf1d8aa3aa3d33766fdd4cf4c89c2dcc2095ecb28d066f"
LAUNCHER_DIR="$HOME/.local/share/cspenguin"
WINE_DIR="$LAUNCHER_DIR/wine-${WINE_VERSION}"
WINE_BIN="$WINE_DIR/bin/wine"
WINESERVER_BIN="$WINE_DIR/bin/wineserver"
FREETYPE_DIR="$WINE_DIR/lib/freetype2-${FREETYPE_VERSION}"
WINETRICKS_BIN="$LAUNCHER_DIR/winetricks"
LAUNCH_SCRIPT="$LAUNCHER_DIR/csp-launch.sh"
LAUNCHER_STUDIO="$LAUNCHER_DIR/clipstudio-launch.sh"
CSP_INSTALL_PATH="$WINEPREFIX/drive_c/Program Files/CELSYS/CLIP STUDIO 1.5/CLIP STUDIO PAINT/CLIPStudioPaint.exe"
STUDIO_EXE="$WINEPREFIX/drive_c/Program Files/CELSYS/CLIP STUDIO 1.5/CLIP STUDIO/CLIPStudio.exe"
SYS32="$WINEPREFIX/drive_c/windows/system32"
LOG_FILE=/dev/null

# helpers
run() {
    [[ $DRY_RUN -eq 1 ]] && return 0
    local _rc
    if [[ $VERBOSE -eq 1 ]]; then
        "$@" 2>&1 | tee -a "$LOG_FILE"
        _rc=${PIPESTATUS[0]}
    else
        "$@" >> "$LOG_FILE" 2>&1
        _rc=$?
    fi
    return "$_rc"
}

# Standalone installs must use the same patch set as this checkout.
ASSET_REV=17f334f1e934a3b5c6145dec80d2923cb1d18748
GH_RAW="https://raw.githubusercontent.com/$REPO/$ASSET_REV"

# SHA-256 of the blobs at ASSET_REV. --update can also repair Wine 10.20.
declare -A ASSET_SHA256=(
    [patches/dcomp/dcomp.dll]=ff677df0fb1f2961ac2e1eb3d3294a577e06948333b2586318812e2f426e09ea
    [patches/dcomp/libwinpthread-1.dll]=6d1cc25ce73fbc57c14abab949d4a76c6994335d7287caa2790488bef922d676
    [patches/fonts/wqy-microhei.ttc]=e4bca8df123ce01b104780f576ea1a58b9a5ff1662a91124b6d3180cb6c88212
    [patches/paint-ui/wineserver]=25aaaa598108edc2db0041c51a4327e22281d1586d8c75bdca57731fe4eac6f1
    [patches/paint-ui/win32u.so]=02a83e8eb89db28152e0af0c4f5cac44fd50efc905c8602df43d6b266d12c188
    [patches/thumbnailer/clip-thumbnailer]=283e153f6904153dec34a12c716a239375f39878c5ce1320b0529b9e153404d4
    [patches/x86_64-unix-wine11.4/winegstreamer.so]=429f33de256ede5d29724a3016f6ad88edebf6bc44706b0a028c932dc2cbd5ae
    [patches/x86_64-windows-wine11.4/mfplat.dll]=7a242feb8be929df835ba7b9d2f27072e9c2fb0d67a02f1e3708c4b960ad6f32
    [patches/x86_64-windows-wine11.4/mfreadwrite.dll]=aa1569aae6980c42ef5f890fa3400bd35f482c58003fdcf13601deec7cf9e5a3
    [patches/x86_64-windows-wine11.4/winegstreamer.dll]=fcedf1688d57354a1e871f588a309901197b78d9839bce7b5cc51f1aa3e3ff4f
    [patches/x86_64-unix-wine10.20/winegstreamer.so]=3688bfa982490000216e77059191fd6f3f176d905886f2eb5a643d52edb5a905
    [patches/x86_64-windows-wine10.20/mfplat.dll]=0fa82750b528c463532dce6c91399a1a4746dd11e56c57b7f89d24fa2c19a75b
    [patches/x86_64-windows-wine10.20/mfreadwrite.dll]=a9ddb9baa7d35e48eada1b9145b330643d67fc7487f44bdf0ae24a57f95a64f7
    [patches/x86_64-windows-wine10.20/winegstreamer.dll]=2610c82bbb8ec28e58bc96e2bba24c573d28f801b302748475ea7399feaee63d
)

_sha256_matches() {
    local sum
    sum=$(sha256sum < "$1") || die "Cannot compute SHA-256 for $1"
    [[ "${sum%% *}" == "$2" ]]
}

# Allow local builds in a checkout. Keep downloaded replacements in the cache.
fetch_asset() {
    local rel="$1"
    local -n asset_path="$2"
    asset_path="$SCRIPT_DIR/$rel"
    if [[ "$SCRIPT_DIR" != "$DOWNLOAD_DIR" && -s "$asset_path" ]]; then return 0; fi
    asset_path="$DOWNLOAD_DIR/$rel${3:-}"
    _try_fetch_patch "$rel" "$asset_path" || die "failed to download $rel"
}

# Install a lightweight CJK font without removing any other typefaces.
install_cjk_font_fix() {
    local font_src
    fetch_asset "patches/fonts/$font_file" font_src
    if [[ ! -f "$font_src" ]]; then
        warn "CJK font asset missing, skipping"
        return
    fi

    local fonts_dir="$WINEPREFIX/drive_c/windows/Fonts"
    [[ -d $fonts_dir ]] || mkdir -p "$fonts_dir"
    local file
    for file in "$fonts_dir"/*; do
        [[ ${file,,} == "${fonts_dir,,}/$font_file" ]] || continue
        if [[ ! -f $file || -L $file ]] || ! cmp -s -- "$font_src" "$file"; then
            warn "Keeping existing font: $file"
        fi
        return 0
    done
    _copy_patch "$font_src" "$fonts_dir/$font_file"

    # Refresh Fontconfig's index only when the prefix font files changed.
    if command -v fc-cache &>/dev/null; then
        info "pre-generating font cache..."
        fc-cache -f "$fonts_dir" >> "$LOG_FILE" 2>&1 || true
    fi
    # A live wineserver may have newer settings than user.reg. Only seed a
    # fresh prefix; never reset existing font mappings, cache or X11 options.
    CJK_READY=$_new_prefix
    ok "CJK font: $font_name"
}

_cjk_registry() {
    cat << REGEOF

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion\Fonts]
"$font_name (TrueType)"="$font_file"

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows\CurrentVersion\Fonts]
"$font_name (TrueType)"="$font_file"

[HKEY_CURRENT_USER\Software\Wine\Fonts\Replacements]
"Dengxian"="$font_name"
"FangSong"="$font_name"
"KaiTi"="$font_name"
"Microsoft YaHei"="$font_name"
"Microsoft YaHei UI"="$font_name"
"NSimSun"="$font_name"
"SimHei"="$font_name"
"SimKai"="$font_name"
"SimSun"="$font_name"
"SimSun-ExtB"="$font_name"
"DFKai-SB"="$font_name"
"Microsoft JhengHei"="$font_name"
"Microsoft JhengHei UI"="$font_name"
"MingLiU"="$font_name"
"PMingLiU"="$font_name"
"MingLiU-ExtB"="$font_name"
"PMingLiU-ExtB"="$font_name"
"Meiryo"="$font_name"
"Meiryo UI"="$font_name"
"MS Gothic"="$font_name"
"MS PGothic"="$font_name"
"MS Mincho"="$font_name"
"MS PMincho"="$font_name"
"MS UI Gothic"="$font_name"
"Yu Gothic"="$font_name"
"Yu Gothic UI"="$font_name"
"Yu Mincho"="$font_name"
"Batang"="$font_name"
"BatangChe"="$font_name"
"Dotum"="$font_name"
"DotumChe"="$font_name"
"Gulim"="$font_name"
"GulimChe"="$font_name"
"Gungsuh"="$font_name"
"GungsuhChe"="$font_name"
"Malgun Gothic"="$font_name"

[HKEY_CURRENT_USER\Software\Wine\X11 Driver]
"ClientSideAntiAliasWithCore"="Y"
"ClientSideAntiAliasWithRender"="Y"
"ClientSideWithRender"="Y"

[HKEY_CURRENT_USER\Software\Wine\Fonts]
"Cache"="600"
REGEOF
}

# ============================================================
# install Wine Gecko (the MSHTML/IE engine) into the prefix
# ============================================================
_install_gecko() {
    if [[ -d "$WINEPREFIX/drive_c/windows/system32/gecko/$GECKO_VERSION/wine_gecko" ]]; then
        ok "Wine Gecko ${GECKO_VERSION} (already installed)"
        return
    fi
    if [[ $DRY_RUN -eq 1 ]]; then
        ok "Wine Gecko ${GECKO_VERSION} (dry run)"
        return
    fi
    download_progress "Wine Gecko ${GECKO_VERSION}" "$GECKO_URL" "$GECKO_MSI"
    local _sum
    _sum=$(sha256sum "$GECKO_MSI" | cut -d' ' -f1)
    if [[ "$_sum" != "$GECKO_SHA" ]]; then
        die "Wine Gecko checksum mismatch (got $_sum)"
    fi
    wait_for "installing Wine Gecko ${GECKO_VERSION}" env WINEDEBUG=-all wine msiexec /i "$GECKO_MSI" /qn
    [[ -d "$WINEPREFIX/drive_c/windows/system32/gecko/$GECKO_VERSION/wine_gecko" ]] \
        || warn "Wine Gecko ${GECKO_VERSION} did not fully install"
}

# Edge Update may keep running after copying the browser. Check both the
# registered runtime version and its executable before reporting success.
_webview2_ready() {
    local key='HKLM\Software\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
    local version
    [[ -d "$WEBVIEW2_APP" ]] || return 1
    version=$(WINEDEBUG=-all "$WINE_BIN" reg query "$key" /v pv 2>/dev/null \
        | awk '$1=="pv" {sub(/\r$/, "", $3); print $3}') || return 1
    [[ $version =~ ^[0-9]+(\.[0-9]+){3}$ && -s "$WEBVIEW2_APP/$version/msedgewebview2.exe" ]]
}

_ensure_dxvk_config() {
    local config="$WINEPREFIX/dxvk.conf"
    [[ ! -e $config && ! -L $config ]] || return 0
    _save_text "$config" 644 << 'DXVKEOF'
dxgi.deferSurfaceCreation = True
dxvk.enableGraphicsPipelineLibrary = True
dxvk.numCompilerThreads = 0
dxvk.maxChunkSize = 16
DXVKEOF
}

wait_for() {
    local msg="$1"; shift
    if [[ $DRY_RUN -eq 1 ]]; then
        ok "$msg (dry run)"
        return
    fi
    if [[ $VERBOSE -eq 1 || ! -t 1 ]]; then
        info "$msg"
        run "$@" || die "$msg failed (exit $?). See the log for details."
        ok "$msg"
        return
    fi
    local -a frames=('|' '/' '-' "\\")
    local i=0 fd status
    # run redirects output to the log. EOF wakes the spinner immediately when
    # the worker exits, without starting a sleep process on each frame.
    exec {fd}< <(run "$@" </dev/null || exit "$?")
    local pid=$!
    while :; do
        printf "\r  ${TEAL}│${RESET} ${TEAL}%s${RESET} %s  " "${frames[$((i % 4))]}" "$msg"
        IFS= read -r -t 0.2 -u "$fd" _ && continue
        status=$?
        (( status > 128 )) || break
        i=$((i + 1))
    done
    exec {fd}<&-
    wait "$pid" || die "$msg failed (exit $?). See the log for details."
    printf "\r"
    ok "$msg"
}

download_progress() {
    local name="$1" url="$2" dest="$3"
    if [[ -f "$dest" && -s "$dest" ]]; then
        ok "$name (cached)"
        return
    fi
    if [[ $DRY_RUN -eq 1 ]]; then
        ok "$name (dry run)"
        return
    fi
    local total
    total=$(curl -fsSIL "$url" \
        | awk 'tolower($1)=="content-length:" {print $2}' \
        | tail -1 | tr -d '\r' || true)
    local tmp="${dest}.part"
    if [[ -z "$total" ]] || ! [[ "$total" =~ ^[0-9]+$ ]] || [[ "$total" -eq 0 ]]; then
        wait_for "$name" wget -q --timeout=30 --tries=3 -O "$tmp" "$url"
        mv "$tmp" "$dest"
        return
    fi
    info "$name"
    wget -q --timeout=30 --tries=3 -O "$tmp" "$url" &
    local pid=$!
    local bw=30 current=0 pct=0 filled=0 empty=0
    while kill -0 "$pid" 2>/dev/null; do
        [[ -f "$tmp" ]] && current=$(stat -c%s "$tmp" 2>/dev/null || echo 0)
        pct=$((current * 100 / total))
        [[ $pct -gt 100 ]] && pct=100
        filled=$((pct * bw / 100))
        empty=$((bw - filled))
        printf "\r  ${TEAL}│${RESET}   ${AMBER}%s${RESET}${DIM}%s${RESET} %3d%%  %dMB/%dMB  " \
            "$(printf '█%.0s' $(seq 1 $filled) 2>/dev/null)" \
            "$(printf '░%.0s' $(seq 1 $empty) 2>/dev/null)" \
            "$pct" "$((current / 1048576))" "$((total / 1048576))"
        sleep 0.3
    done
    wait "$pid" || die "download failed: $name"
    printf "\r  ${TEAL}│${RESET}   ${AMBER}%s${RESET} 100%%  %dMB/%dMB  \n" \
        "$(printf '█%.0s' $(seq 1 $bw))" "$((total / 1048576))" "$((total / 1048576))"
    mv "$tmp" "$dest"
    ok "$name"
}

_detect_pm() {
    command -v pacman >/dev/null 2>&1 && echo "pacman" && return
    command -v dnf    >/dev/null 2>&1 && echo "dnf"    && return
    command -v apt    >/dev/null 2>&1 && echo "apt"    && return
    echo "unknown"
}

# single install abstraction for the detected package manager
_pm_install() {
    case "$(_detect_pm)" in
        pacman) sudo pacman -S --needed --noconfirm "$@" ;;
        dnf)    sudo dnf install -y "$@" ;;
        apt)    sudo apt install -y "$@" ;;
        *)      die "unsupported distro, install \"$*\" manually" ;;
    esac
}

_gst_ok() { command -v gst-inspect-1.0 >/dev/null 2>&1 && gst-inspect-1.0 h264parse >/dev/null 2>&1; }

_install_deps_pacman() {
    local pkgs=()
    command -v wget    >/dev/null 2>&1 || pkgs+=(wget)
    command -v curl    >/dev/null 2>&1 || pkgs+=(curl)
    command -v wmctrl  >/dev/null 2>&1 || pkgs+=(wmctrl)
    command -v xprop   >/dev/null 2>&1 || pkgs+=(xorg-xprop)
    command -v unzstd  >/dev/null 2>&1 || pkgs+=(zstd)
    command -v file    >/dev/null 2>&1 || pkgs+=(file)
    command -v cabextract >/dev/null 2>&1 || pkgs+=(cabextract)
    _gst_ok          || pkgs+=(gst-plugins-bad gst-plugins-good)
    [[ ${#pkgs[@]} -gt 0 ]] && _pm_install "${pkgs[@]}"
}

_install_deps_dnf() {
    local pkgs=()
    command -v wget    >/dev/null 2>&1 || pkgs+=(wget)
    command -v curl    >/dev/null 2>&1 || pkgs+=(curl)
    command -v wmctrl  >/dev/null 2>&1 || pkgs+=(wmctrl)
    command -v xprop   >/dev/null 2>&1 || pkgs+=(xprop)
    command -v unzstd  >/dev/null 2>&1 || pkgs+=(zstd)
    command -v file    >/dev/null 2>&1 || pkgs+=(file)
    command -v cabextract >/dev/null 2>&1 || pkgs+=(cabextract)
    _gst_ok          || pkgs+=(gstreamer1-tools gstreamer1-plugins-bad-free gstreamer1-plugins-good)
    if (( ${#pkgs[@]} )); then _pm_install "${pkgs[@]}"; fi
}

_install_deps_apt() {
    local pkgs=(dirmngr ca-certificates)
    command -v wget    >/dev/null 2>&1 || pkgs+=(wget)
    command -v curl    >/dev/null 2>&1 || pkgs+=(curl)
    command -v wmctrl  >/dev/null 2>&1 || pkgs+=(wmctrl)
    command -v xprop   >/dev/null 2>&1 || pkgs+=(x11-utils)
    command -v unzstd  >/dev/null 2>&1 || pkgs+=(zstd)
    command -v file    >/dev/null 2>&1 || pkgs+=(file)
    command -v cabextract >/dev/null 2>&1 || pkgs+=(cabextract)
    _gst_ok          || pkgs+=(gstreamer1.0-plugins-bad gstreamer1.0-plugins-good)
    _pm_install "${pkgs[@]}"
}

# catch anything set -e would otherwise abort on without a friendly message
trap '_on_error "$LINENO" "$BASH_COMMAND"' ERR

# detect Wine version of existing install is actually using
_detect_installed_wine() {
    [[ -f "$LAUNCH_SCRIPT" ]] || return 1
    local _v
    _v=$(grep -oP 'wine-\K[0-9]+\.[0-9]+' "$LAUNCH_SCRIPT" 2>/dev/null | head -1)
    [[ -n "$_v" ]] || return 1
    echo "$_v"
}

# compare two Wine version strings (e.g. "11.4" vs "11.12")
# echoes 1 if $1 > $2, -1 if $1 < $2, 0 if equal
_wine_version_cmp() {
    [[ "$1" == "$2" ]] && { echo 0; return; }
    local _newest
    _newest=$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)
    [[ "$_newest" == "$1" ]] && echo 1 || echo -1
}

# ============================================================
# detect latest Wine version from Kron4ek (excluding Proton)
# ============================================================
_latest_kron4ek_wine() {
    local _tags
    _tags=$(curl -fsS --max-time 8 "https://api.github.com/repos/Kron4ek/Wine-Builds/releases" 2>/dev/null \
            | grep -oP '"tag_name":\s*"\K[^"]+' | grep -v '^proton' | head -20)
    if [[ -n "$_tags" ]]; then
        echo "$_tags" | head -1
    fi
}

# ============================================================
# Missing optional patches are non-fatal. A bad digest always stops installation.
# ============================================================
_try_fetch_patch() {
    local rel="$1" dest="${2:-$DOWNLOAD_DIR/$1}" src expected
    expected=${ASSET_SHA256[$rel]:-}
    [[ -n "$expected" ]] || return 1
    [[ $DRY_RUN -eq 1 ]] && return 0
    if [[ -f "$dest" ]]; then
        src="$dest"
    else
        mkdir -p "${dest%/*}" || return 1
        info "fetching $rel"
        src=$(mktemp "${dest}.part.XXXXXX") || return 1
        if ! wget -q -O "$src" "$GH_RAW/$rel"; then
            rm -f -- "$src"
            return 1
        fi
    fi
    if ! _sha256_matches "$src" "$expected"; then
        rm -f -- "$src"
        die "$rel checksum mismatch (SHA-256); retry the download"
    fi
    if [[ "$src" != "$dest" ]]; then
        mv -T -- "$src" "$dest" || die "failed to cache $rel"
    fi
}

STOCK_WINESERVER_SHA=64489e62e6faf2e88daedc3d427c001ec59be10a9fd60191db20370636374c82
STOCK_WIN32U_SHA=482238c175dfd1b4734ecea41273c4689f3a6b6fdd8e707176c29346801a0db2

# Check both members before an unrelated missing file can trigger a full
# replacement. A saved UI pair identifies files with known original hashes.
_check_saved_ui() {
    local file stock saved=0
    local -a files=("$1/bin/wineserver" "$1"/lib{,64}/wine/x86_64-unix/win32u.so)
    # One surviving backup identifies the pair even if its partner was lost.
    for file in "${files[@]}"; do
        if [[ -e $file.csp-stock || -L $file.csp-stock ]]; then saved=1; break; fi
    done
    (( saved )) || return 0
    for file in "${files[@]}"; do
        if [[ ${file##*/} == wineserver ]]; then stock=$STOCK_WINESERVER_SHA; else stock=$STOCK_WIN32U_SHA; fi
        if [[ -L $file || ( -e $file && ! -f $file ) ]] ||
           { [[ -s $file ]] && ! _sha256_matches "$file" "$stock" &&
             ! _sha256_matches "$file" "${ASSET_SHA256[patches/paint-ui/${file##*/}]}"; }; then
            die "Custom or damaged $file. Move it aside before running --restore-ui or --update-wine."
        fi
    done
}

# Check both installed and staged bundles without starting Wine.
_wine_runtime_ready() {
    local dir="$1" file
    if [[ ${2:-} != restore ]]; then _check_saved_ui "$dir"; fi
    for file in "$dir"/bin/{wine,wineserver,winepath}; do
        if [[ ${2:-} == restore && $file == */wineserver ]]; then continue; fi
        [[ -f "$file" && -s "$file" && -x "$file" ]] || return 1
    done
    for file in x86_64-unix/{ntdll,winex11,win32u}.so x86_64-windows/{kernel32.dll,winepath.exe}; do
        if [[ ${2:-} == restore && $file == */win32u.so ]]; then continue; fi
        [[ -f "$dir/lib/wine/$file" && -s "$dir/lib/wine/$file" ]] ||
            [[ -f "$dir/lib64/wine/$file" && -s "$dir/lib64/wine/$file" ]] || return 1
    done
}

# Keep the previous bundle on the same filesystem through FreeType, patches
# and launcher generation. Never discard the backup if a rollback itself fails.
_finish_wine() {
    [[ -n $_wine_stage ]] || return 0
    if (( $1 )) && [[ -e $_wine_stage/previous || -L $_wine_stage/previous ]]; then
        if [[ -e $WINE_DIR ]] && ! mv -T -- "$WINE_DIR" "$_wine_stage/failed"; then
            echo "Could not roll back Wine; original saved in $_wine_stage/previous" >&2
            return 0
        fi
        if ! mv -T -- "$_wine_stage/previous" "$WINE_DIR"; then
            echo "Could not restore Wine; original saved in $_wine_stage/previous" >&2
            return 0
        fi
    fi
    rm -rf -- "$_wine_stage" || echo "Could not clean up $_wine_stage" >&2
    _wine_stage=''
}

# ============================================================
# extract Wine tarball to LAUNCHER_DIR
# ============================================================
_extract_wine() {
    local _wine_tar="$1" stage candidate
    _check_saved_ui "$WINE_DIR"
    _sha256_matches "$_wine_tar" "$WINE_SHA256" || die "Wine ${WINE_VERSION} checksum mismatch (SHA-256). Remove $_wine_tar and retry."
    info "extracting Wine ${WINE_VERSION}..."
    mkdir -p "$LAUNCHER_DIR"
    stage=$(mktemp -d "$LAUNCHER_DIR/.wine-extract.XXXXXX")
    _wine_stage=$stage
    if ! tar -xf "$_wine_tar" -C "$stage"; then
        die "Cannot extract $_wine_tar. Remove the damaged archive and retry."
    fi
    for candidate in "$stage/wine-${WINE_VERSION}"{,-amd64,-plain-amd64,-staging-amd64}; do
        _wine_runtime_ready "$candidate" || continue
        # Do not run a new Wine client against an older persistent server.
        # Stop only our active service, after archive validation, and resume
        # it on both success and rollback. Leave inactive services inactive.
        if [[ -f $HOME/.config/systemd/user/csp-wineserver.service ]] &&
           systemctl --user is-active --quiet csp-wineserver.service; then
            _resume_prewarm=1
            systemctl --user stop csp-wineserver.service || die 'Could not stop the wineserver service'
        fi
        if [[ -e $WINE_DIR || -L $WINE_DIR ]]; then mv -T -- "$WINE_DIR" "$stage/previous"; fi
        mv -T -- "$candidate" "$WINE_DIR" || die "Could not replace $WINE_DIR"
        ok "Wine ${WINE_VERSION} extracted"
        return
    done
    die "Wine ${WINE_VERSION} archive is missing a valid executable (wine, wineserver, winepath) or 64-bit component (ntdll.so, winex11.so, win32u.so, kernel32.dll, winepath.exe)"
}

# ============================================================
# bundle FreeType into WINE_DIR
# ============================================================
# Native and 32-bit packages, in that order. Install only the missing ABI.
_runtime_dep_pkgs() {
    local lib="$1" pm="$2"
    case "$pm" in
        pacman)
            case "$lib" in
                ld-linux.so.2)   echo "glibc lib32-glibc" ;;
                libX11.so.6)     echo "libx11 lib32-libx11" ;;
                libXext.so.6)    echo "libxext lib32-libxext" ;;
                libz.so*)        echo "zlib lib32-zlib" ;;
                libbz2.so*)      echo "bzip2 lib32-bzip2" ;;
                libpng16.so*)    echo "libpng lib32-libpng" ;;
                libharfbuzz.so*) echo "harfbuzz lib32-harfbuzz" ;;
                libbrotli*.so*)  echo "brotli lib32-brotli" ;;
            esac ;;
        dnf)
            case "$lib" in
                ld-linux.so.2)   echo "glibc glibc.i686" ;;
                libX11.so.6)     echo "libX11 libX11.i686" ;;
                libXext.so.6)    echo "libXext libXext.i686" ;;
                libz.so*)        echo "zlib zlib.i686" ;;
                libbz2.so*)      echo "bzip2-libs bzip2-libs.i686" ;;
                libpng16.so*)    echo "libpng libpng.i686" ;;
                libharfbuzz.so*) echo "harfbuzz harfbuzz.i686" ;;
                libbrotli*.so*)  echo "brotli brotli.i686" ;;
            esac ;;
        apt)
            case "$lib" in
                ld-linux.so.2)   echo "libc6 libc6:i386" ;;
                libX11.so.6)     echo "libx11-6 libx11-6:i386" ;;
                libXext.so.6)    echo "libxext6 libxext6:i386" ;;
                libz.so*)        echo "zlib1g zlib1g:i386" ;;
                libbz2.so*)      echo "libbz2-1.0 libbz2-1.0:i386" ;;
                libpng16.so*)    echo "libpng16-16 libpng16-16:i386" ;;
                libharfbuzz.so*) echo "libharfbuzz0b libharfbuzz0b:i386" ;;
                libbrotli*.so*)  echo "libbrotli1 libbrotli1:i386" ;;
            esac ;;
    esac
}

_install_runtime_deps() {
    local missing="$1" pm bits lib native compat pkg pkgs=() answer add_i386=0
    warn "missing Wine/FreeType dependencies: ${missing//$'\n'/, }"
    if [[ $missing == *'32-bit libX11.so.6'* || $missing == *'32-bit libXext.so.6'* ]]; then
        info "32-bit winex11.so needs these X11 libraries to display the CSP installer"
    fi
    pm=$(_detect_pm)
    [[ ! -e /run/ostree-booted ]] || pm=dnf
    while read -r bits lib; do
        read -r native compat <<< "$(_runtime_dep_pkgs "${lib##*/}" "$pm")"
        pkg=$native
        [[ $bits != 32-bit ]] || pkg=$compat
        [[ -n $pkg && " ${pkgs[*]} " != *" $pkg "* ]] || continue
        pkgs+=("$pkg")
    done <<< "$missing"
    (( ${#pkgs[@]} )) || die "install the missing libraries for your distribution, then re-run the installer"
    info "required packages: ${pkgs[*]}"
    if [[ -e /run/ostree-booted ]]; then
        die "install ${pkgs[*]} using your image's package manager, then re-run the installer"
    fi
    if [[ $pm == apt && " ${pkgs[*]} " == *':i386 '* ]] && ! dpkg --print-foreign-architectures | grep -Fxq i386; then
        add_i386=1
        info "this will also enable i386 and refresh the apt package index"
    fi
    if ! read -rp "  install these packages automatically? [y/N]: " answer </dev/tty || [[ ! $answer =~ ^[Yy]$ ]]; then
        die "install ${pkgs[*]} manually, then re-run the installer"
    fi
    if (( add_i386 )); then
        sudo dpkg --add-architecture i386 || die "could not enable i386 packages"
        sudo apt update || die "could not refresh the apt package index"
    fi
    _pm_install "${pkgs[@]}" || die "could not install ${pkgs[*]}"
}

# Without this loader, ldd can report 'not a dynamic executable' for 32-bit libraries.
_ensure_wine_loader() {
    [[ -x /lib/ld-linux.so.2 ]] && return 0
    _install_runtime_deps '32-bit /lib/ld-linux.so.2'
    [[ -x /lib/ld-linux.so.2 ]] || die "32-bit Wine loader /lib/ld-linux.so.2 is still missing"
}

# Fedora's libbz2.so.1 is compatible with the Arch FreeType build. Keep the
# alias private to this bundle; never guess a replacement for other SONAMEs.
_freetype_link_bz2() {
    local bits="$1" real target="$FREETYPE_DIR/lib$1/libbz2.so.1.0"
    [[ ! -e $target || -L $target ]] || return 1
    for real in /usr/lib{64,32,}/libbz2.so.1 /lib{64,32,}/libbz2.so.1; do
        [[ -f $real && $(LC_ALL=C file -Lb -- "$real") == "ELF $bits-bit "* ]] || continue
        ln -sfnT -- "$real" "$target" || die "could not create $target" >&2
        info "linked $target -> $real" >&2
        return 0
    done
    return 1
}

_ldd_missing() {
    local deps
    if ! deps=$(LC_ALL=C ldd "$2" 2>&1); then
        warn "could not check $2: $deps" >&2
    fi
    awk -v bits="$1" '$2 == "=>" && $3 == "not" && $4 == "found" {print bits "-bit", $1}' <<< "$deps"
}

_runtime_missing() {
    local bits so missing
    for bits in 64 32; do
        so="$FREETYPE_DIR/lib$bits/libfreetype.so.6"
        missing=$(_ldd_missing "$bits" "$so")
        if grep -Fxq "$bits-bit libbz2.so.1.0" <<< "$missing" && _freetype_link_bz2 "$bits"; then
            _ldd_missing "$bits" "$so"
        elif [[ -n $missing ]]; then
            printf '%s\n' "$missing"
        fi
    done
    for so in "$WINE_DIR"/{lib,lib32}/wine/i386-unix/winex11.so; do
        [[ -f $so ]] || continue
        _ldd_missing 32 "$so" | awk '$2 == "libX11.so.6" || $2 == "libXext.so.6"'
        break
    done
}

_freetype_resolve() {
    local missing dir dirs=()
    # Use the same search path for ldd, wineboot, winetricks and the installer.
    # An empty entry would put the current working directory on the path.
    IFS=':;' read -r -a dirs <<< "${LD_LIBRARY_PATH:-}"
    LD_LIBRARY_PATH="$FREETYPE_DIR/lib64:$FREETYPE_DIR/lib32"
    for dir in "${dirs[@]}"; do
        [[ -z $dir || $dir == "$FREETYPE_DIR/lib64" || $dir == "$FREETYPE_DIR/lib32" ]] || LD_LIBRARY_PATH+=":$dir"
    done
    export LD_LIBRARY_PATH

    missing=$(_runtime_missing)
    [[ -n $missing ]] || return 0
    _install_runtime_deps "$missing"
    missing=$(_runtime_missing)
    [[ -z $missing ]] || die "still missing Wine/FreeType dependencies: ${missing//$'\n'/, }"
}

_bundle_freetype() {
    if (( DRY_RUN )); then ok "FreeType ${FREETYPE_VERSION} (dry run)"; return; fi
    _ensure_wine_loader  # --update and --update-wine skip the dependencies step
    if [[ -s "$FREETYPE_DIR/lib64/libfreetype.so.6" && -s "$FREETYPE_DIR/lib32/libfreetype.so.6" ]]; then
        _freetype_resolve
        ok "FreeType ${FREETYPE_VERSION} (already bundled)"
        return
    fi
    local _freetype_tar="$DOWNLOAD_DIR/freetype2-${FREETYPE_VERSION}-1-x86_64.pkg.tar.zst"
    local _freetype32_tar="$DOWNLOAD_DIR/lib32-freetype2-${FREETYPE_VERSION}-1-x86_64.pkg.tar.zst"
    local _extract_dir
    if [[ ! -f "$_freetype_tar" ]]; then
        download_progress "FreeType ${FREETYPE_VERSION}" "$FREETYPE_URL" "$_freetype_tar"
    else
        ok "FreeType ${FREETYPE_VERSION} (cached)"
    fi
    if [[ ! -f "$_freetype32_tar" ]]; then
        download_progress "FreeType ${FREETYPE_VERSION} (32-bit)" "$FREETYPE32_URL" "$_freetype32_tar"
    else
        ok "FreeType ${FREETYPE_VERSION} 32-bit (cached)"
    fi
    info "bundling FreeType ${FREETYPE_VERSION} (32-bit + 64-bit)..."
    rm -rf "$FREETYPE_DIR"
    mkdir -p "$FREETYPE_DIR/lib64" "$FREETYPE_DIR/lib32"
    _extract_dir=$(mktemp -d "${TMPDIR:-/tmp}/csp-freetype.XXXXXX")
    (
        trap 'rm -rf -- "$_extract_dir"' EXIT
        unzstd -c "$_freetype_tar" | tar -xf - -C "$_extract_dir"
        cp "$_extract_dir"/usr/lib/libfreetype.so* "$FREETYPE_DIR/lib64/"
        rm -rf "$_extract_dir/usr/lib"
        unzstd -c "$_freetype32_tar" | tar -xf - -C "$_extract_dir"
        cp "$_extract_dir"/usr/lib32/libfreetype.so* "$FREETYPE_DIR/lib32/"
    )
    _freetype_resolve
    ok "FreeType ${FREETYPE_VERSION} bundled"
}

# ============================================================
# write both launcher scripts (PAINT + STUDIO)
# ============================================================
# Compare small generated files in memory. Keep mtimes stable for the desktop
# caches and publish changes atomically. All templates end in a newline.
_save_text() {
    local dest="$1" mode="$2" body tmp backup
    IFS= read -r -d '' body || :
    [[ $body == *$'\n' ]] || die "incomplete template: $dest"
    if [[ -f $dest && ! -L $dest ]] && cmp -s -- "$dest" - <<< "${body%$'\n'}"; then
        if [[ $mode == 755 && ! -x $dest ]]; then chmod u+x -- "$dest"; fi
        return 0
    fi
    if [[ ${3:-} == backup && -f $dest ]]; then
        backup=$(mktemp "$dest.bak.XXXXXX")
        _launcher_backups+=("$backup")
        cp -p "$dest" "$backup"
        info "previous launcher saved to $backup"
    fi
    _stage_file "$dest"
    tmp="$_file_stage/new"
    printf '%s' "$body" > "$tmp"
    chmod "$mode" "$tmp"
    _publish_file "$_file_stage" "$dest"
}

_save_launcher() { _save_text "$1" 755 backup; }

# Wine virtual desktops manage their own child windows. The host compositor
# cannot restack a modal dialog covered by the main application window.
_write_dialog_helper() {
    _save_launcher "$LAUNCHER_DIR/csp-dialogs.py" <<'PYEOF'
#!/usr/bin/env python3
import fcntl
import os
import sys

exe = os.fsencode(os.path.realpath(sys.argv[1]))
studio = os.path.basename(exe).lower() == b'clipstudio.exe'
app_class = 'clipstudio.exe' if studio else 'clipstudiopaint.exe'
title = 'CLIP STUDIO' if studio else 'CLIP STUDIO PAINT'
attached = len(sys.argv) == 3

if studio:
    import signal
    import subprocess
    # Draw starts Paint directly, bypassing csp-launch.sh. Its dialogs may
    # outlive Studio. Reap finished observers while Studio is still open.
    signal.signal(signal.SIGCHLD, signal.SIG_IGN)
    paint = os.path.join(os.path.dirname(os.path.dirname(exe)),
                         b'CLIP STUDIO PAINT', b'CLIPStudioPaint.exe')

# One watcher per application. Studio and Paint can share a Wine desktop.
# Keep the Paint lock compatible with existing launchers during an update.
try:
    lock = os.path.join(os.path.dirname(__file__), 'clipstudio-launch.sh') if studio else __file__
    guard = open(lock, 'rb')
    fcntl.flock(guard, fcntl.LOCK_EX | (fcntl.LOCK_NB if attached else 0))
except BlockingIOError:
    sys.exit(0)  # The regular Paint launcher already owns this window.
except OSError:
    pass  # File locking is optional on network home directories.

try:
    from Xlib import X, display, error
except ImportError:
    sys.exit(0)  # Optional; the launcher also works without python-xlib.

try:
    d = display.Display()
except (error.DisplayError, OSError):
    sys.exit(0)
root = d.screen().root
pid_atom, kind_atom, dialog, transient = map(d.intern_atom, (
    '_NET_WM_PID', '_NET_WM_WINDOW_TYPE', '_NET_WM_WINDOW_TYPE_DIALOG', 'WM_TRANSIENT_FOR'))


def prop(w, atom):
    p = w.get_full_property(atom, X.AnyPropertyType)
    return p.value[0] if p and len(p.value) else None


def is_application(pid):
    # Wine 11 may use start.exe, so $! can be a different PID.
    try:
        with open(f'/proc/{pid}/maps', 'rb') as maps:
            return any(line.endswith(b' ' + exe + b'\n') for line in maps)
    except OSError:
        return False


def covering_owner(child, main, owners, above):
    fallback = main if main in above else None
    nearest = None
    seen = {child}
    owner = owners[child]
    while owner in owners:
        if owner in seen:
            return fallback  # Ignore cyclic WM_TRANSIENT_FOR chains.
        seen.add(owner)
        if nearest is None and owner in above:
            nearest = owner
        owner = owners[owner]
    return nearest or fallback


def watch(desktop, pid, main=None):
    root.change_attributes(event_mask=0)
    owners = {}
    last_stack = None
    pending = desktop.query_tree().children
    while True:
        # A resize can queue dozens of ConfigureNotify events. Only new maps
        # and owner changes need lookups. Check stacking once per batch.
        dirty = False
        if not pending:
            events = [d.next_event()]
            events.extend(d.next_event() for _ in range(min(63, d.pending_events())))
            for event in events:
                w = getattr(event, 'window', None)
                if event.type == X.PropertyNotify:
                    if event.atom == transient:
                        owners.pop(w, None)
                        pending.append(w)
                    continue
                if event.type == X.ConfigureNotify:
                    # A drag changes geometry, but usually leaves the window
                    # immediately below this one (above_sibling) unchanged.
                    position = (w, event.above_sibling)
                    if position != last_stack and (w == main or w in owners):
                        dirty = True
                    last_stack = position
                    continue
                last_stack = None
                if event.type == X.DestroyNotify and w == main:
                    return
                if event.type in (X.UnmapNotify, X.DestroyNotify):
                    owners.pop(w, None)
                elif event.type == X.MapNotify:
                    pending.append(w)
        for w in pending:
            try:
                if prop(w, pid_atom) != pid:
                    if (studio and (w.get_wm_class() or ('', ''))[1].lower() == 'clipstudiopaint.exe'
                            and w.get_wm_name() == 'CLIP STUDIO PAINT' and not w.get_wm_transient_for()
                            and w.get_attributes().map_state == X.IsViewable):
                        subprocess.Popen([sys.executable, '-I', __file__, paint, str(w.id)],
                                         start_new_session=True, stdin=subprocess.DEVNULL)
                    continue
                if w.get_attributes().map_state != X.IsViewable:
                    continue
                # Studio's main window and its dialogs have the same title.
                if prop(w, kind_atom) == dialog:
                    # A window may acquire or switch owners after MapNotify.
                    w.change_attributes(event_mask=X.PropertyChangeMask,
                                        onerror=error.CatchError(error.BadWindow))
                    owner = w.get_wm_transient_for()
                    if not owner:
                        continue
                    owners[w] = owner
                elif w.get_wm_name() == title and not w.get_wm_transient_for():
                    main = w
                else:
                    continue
                dirty = True
            except error.BadWindow:
                owners.pop(w, None)
        pending = []
        if dirty and main and owners:
            stack = desktop.query_tree().children
            if main not in stack:
                continue
            # Walk top to bottom. Insert a covered dialog just above its
            # nearest higher owner. Owners still below it will be inserted
            # underneath it later, preserving the order of sibling dialogs.
            above = set()
            for child in reversed(stack):
                if child in owners:
                    sibling = covering_owner(child, main, owners, above)
                    if sibling:
                        # An unmap can already be queued behind a long drag.
                        try:
                            if child.get_attributes().map_state != X.IsViewable:
                                continue
                            child.configure(sibling=sibling, stack_mode=X.Above,
                                            onerror=error.CatchError(error.BadWindow))
                        except error.BadWindow:
                            owners.pop(child, None)
                            continue
                above.add(child)
            d.flush()


def run():
    if attached:
        # Subscribe before validating the exact window. If Paint closed in
        # the meantime, never wait for another instance or another desktop.
        main = d.create_resource_object('window', int(sys.argv[2]))
        parent = main.query_tree().parent
        parent.change_attributes(event_mask=X.SubstructureNotifyMask)
        pid = prop(main, pid_atom)
        if (pid and is_application(pid) and main.query_tree().parent == parent
                and (parent.get_wm_class() or ('', ''))[1].lower() == 'explorer.exe'
                and main.get_wm_name() == title and not main.get_wm_transient_for()):
            watch(parent, pid, main)
        return
    root.change_attributes(event_mask=X.SubstructureNotifyMask)
    desktops = set()
    pending = list(root.query_tree().children)
    while True:
        if pending:
            w = pending.pop()
        else:
            event = d.next_event()
            if event.type != X.MapNotify:
                continue
            w = event.window
        try:
            cls = (w.get_wm_class() or ('', ''))[1].lower()
            if cls == 'explorer.exe':
                desktops.add(w)
                w.change_attributes(event_mask=X.SubstructureNotifyMask)
                pending.extend(w.query_tree().children)
            elif cls == app_class:
                parent = w.query_tree().parent
                pid = prop(w, pid_atom)
                if not pid or not is_application(pid):
                    continue
                # After winecfg switches to native windows, user.reg may be
                # stale and the WM may already have put the app inside a frame.
                if parent not in desktops and w.get_wm_name() == title:
                    return
                if parent in desktops:
                    for other in desktops - {parent}:
                        other.change_attributes(event_mask=0)
                    return watch(parent, pid)
            elif not cls and w.query_tree().parent == root:
                pending.extend(w.query_tree().children)  # reparenting WM
        except (error.BadWindow, OSError):
            continue


try:
    run()
except (error.ConnectionClosedError, error.BadWindow):
    pass
PYEOF
}

_virtual_desktop_launch() {
    cat << 'VIRTUAL_EOF'
if [[ -z ${DISPLAY:-} || ${CSP_WINDOW_FIXES:-1} == 0 ]]; then
    exec "$wine_bin" "$CSP_EXE" "${args[@]}"
fi
# Shell Folders also has a value named Desktop. Only Wine's Explorer key
# enables the virtual desktop, where the compositor cannot see child windows.
if [[ -r $DIALOG_HELPER ]] && command -v python3 >/dev/null && awk '
    /^\[/ { explorer = $1 == "[Software\\\\Wine\\\\Explorer]" }
    explorer && /^"Desktop"=".+"$/ { found = 1; exit }
    END { exit !found }
' "$WINEPREFIX/user.reg" 2>/dev/null; then
    python3 -I "$DIALOG_HELPER" "$CSP_EXE" &
    watcher=$!
    trap 'kill "$watcher" 2>/dev/null || true' EXIT
    "$wine_bin" "$CSP_EXE" "${args[@]}"
    exit $?
fi
VIRTUAL_EOF
}

_write_launchers() {
    _write_dialog_helper
    # Record the two pipeline destinations in this shell's rollback list.
    shopt -s lastpipe
    {
    cat << LAUNCHEOF
#!/usr/bin/env bash
export LD_LIBRARY_PATH=$(printf '%q' "$FREETYPE_DIR/lib64:$FREETYPE_DIR/lib32")"\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
export PATH=$(printf '%q' "$WINE_DIR/bin")":\$PATH"
export WINESERVER=$(printf '%q' "$WINESERVER_BIN")
export WINEPREFIX=$(printf '%q' "$WINEPREFIX")
export WINEDEBUG=-all
export WINEDLLPATH=$(printf '%q' "$LAUNCHER_DIR")"\${WINEDLLPATH:+:\$WINEDLLPATH}"
export DXVK_ASYNC=1
export DXVK_STATE_CACHE=1
export DXVK_CONFIG_FILE=$(printf '%q' "$WINEPREFIX/dxvk.conf")
export DXVK_STATE_CACHE_PATH=$(printf '%q' "$WINEPREFIX")
export mesa_glthread=true
export __GL_SHADER_DISK_CACHE=1
export __GL_SHADER_DISK_CACHE_PATH=$(printf '%q' "$WINEPREFIX")
export RADV_PERFTEST=gpl
export WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="--no-sandbox --disable-gpu-compositing --disable-gpu-vsync --in-process-gpu --disable-background-networking --no-first-run --disable-sync --disable-renderer-accessibility --disable-extensions --disable-component-extensions-with-background-pages --disk-cache-size=33554432 --disable-features=msEdgeSidebar"
CSP_EXE=$(printf '%q' "$CSP_INSTALL_PATH")
DIALOG_HELPER=$(printf '%q' "$LAUNCHER_DIR/csp-dialogs.py")
LAUNCHEOF
    cat << 'LAUNCHBODY'

# Database preloading belongs to the optional login service. Opening a
# drawing should not walk the whole materials library or fork per file.
wine_bin="${WINESERVER%/*}/wine"
if [[ ${1:-} == --winecfg ]]; then exec "$wine_bin" winecfg.exe; fi
# Keep DXVK installed for other applications. WineD3D avoids DXVK's busy
# wait for vertical blank on some setups. Only opt in for this Paint launch.
if [[ ${1:-} == --wined3d ]]; then
    CSP_RENDERER=wined3d
    shift
fi
if [[ ${CSP_RENDERER:-} == wined3d ]]; then
    # Wine takes the last rule for each key. Cover system32 and local DXGI.
    export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:+$WINEDLLOVERRIDES;}dxgi,*dxgi,d3d11,d3d10core=b"
fi
args=()
if (( $# )); then
    # Handle the entire file-manager selection in one Paint process. Wine's
    # default Z: maps directly to /; use winepath for custom mappings.
    drives=("$WINEPREFIX"/dosdevices/[a-y]:)
    default_drives=0
    if [[ ${#drives[@]} == 1 && ${drives[0]} == */c: && ${drives[0]} -ef "$WINEPREFIX/drive_c" &&
          "$WINEPREFIX/dosdevices/z:" -ef / ]]; then
        default_drives=1
    fi
    files=() cwd=''
    for file in "$@"; do
        [[ -n $file ]] || continue
        files+=("$file")
        (( default_drives )) || continue
        if [[ $file != /* ]]; then
            # Wine resolves a relative path from the physical working directory.
            if [[ -z $cwd ]]; then
                # Command substitution otherwise strips a real trailing newline
                # from a directory reached through a differently named symlink.
                cwd=$(pwd -P && printf '.') || default_drives=0
                cwd=${cwd%$'\n.'}
            fi
            file="${cwd%/}/${file#./}"
        fi
        if [[ $file == *\\* || $file == *:* || $file == "$WINEPREFIX"/* ||
              $file == *//* || $file == */./* || $file == */../* || $file == *$'\n'* || $PWD == *$'\n'* ]]; then
            default_drives=0
        else
            args+=("Z:${file//\//\\}")
        fi
    done
    if (( ! default_drives && ${#files[@]} )); then
        # One Wine startup for the entire selection, including custom drives.
        # Keep item boundaries even for names containing a newline or a dash.
        exec {paths}< <(exec "${WINESERVER%/*}/winepath" --windows -0 -- "${files[@]}")
        converter=$!
        mapfile -d '' -t args <&"$paths"
        exec {paths}<&-
        wait "$converter" || exit 1
        (( ${#args[@]} == ${#files[@]} )) || exit 1
        for file in "${args[@]}"; do [[ -n $file ]] || exit 1; done
    fi
fi

LAUNCHBODY
    _virtual_desktop_launch
    cat << 'LAUNCHBODY'

# Some XWayland bridges (including xwayland-satellite) do not expose
# _NET_CLIENT_LIST. Never start a polling loop on those displays.
if ! command -v wmctrl >/dev/null ||
   ! root_props=$(xprop -root _NET_SUPPORTED _NET_CLIENT_LIST 2>/dev/null) ||
   [[ ! ${root_props%%$'\n'*} =~ [[:space:]]_NET_CLIENT_LIST(,|$) ]]; then
    exec "$wine_bin" "$CSP_EXE" "${args[@]}"
fi

"$wine_bin" "$CSP_EXE" "${args[@]}" &
WINE_PID=$!
(
    # Wine may forward an open request to an existing Paint instance. Its
    # windows also map CSP_EXE, but their fullscreen state belongs to the user.
    # xprop prints unpadded XIDs while wmctrl prints eight hex digits.
    declare -A previous=()
    read -ra window_ids <<< "${root_props#*$'\n'}"
    for id in "${window_ids[@]}"; do
        id=${id%,}
        [[ $id =~ ^0x[[:xdigit:]]{1,8}$ ]] && previous[$((id))]=1
    done
    # React to window-list changes, then watch only the affected CSP window.
    exec 3< <(exec xprop -root -spy _NET_CLIENT_LIST 2>/dev/null)
    spy=$!
    trap 'kill "$spy" 2>/dev/null || true' EXIT
    trap 'exit 0' TERM
    while IFS= read -r _ <&3; do
        while read -r wid _ pid class _; do
            [[ ${class,,} == *.clipstudiopaint.exe && $pid =~ ^[0-9]+$ ]] || continue
            [[ $wid =~ ^0x[[:xdigit:]]{1,8}$ ]] || continue
            [[ ${previous[$((wid))]+seen} ]] && continue
            [[ $pid == "$WINE_PID" ]] || grep -Fq " $CSP_EXE" "/proc/$pid/maps" 2>/dev/null || continue
            props=$(xprop -id "$wid" _NET_WM_WINDOW_TYPE WM_TRANSIENT_FOR 2>/dev/null)
            [[ $props == *_NET_WM_WINDOW_TYPE_NORMAL* && $props != *'window id #'* ]] || continue
            kill "$spy" 2>/dev/null || true
            exec 3< <(exec xprop -id "$wid" -spy _NET_WM_STATE 2>/dev/null)
            spy=$!
            while IFS= read -r state <&3; do
                [[ $state != *_NET_WM_STATE_FULLSCREEN* ]] || wmctrl -ir "$wid" -b remove,fullscreen 2>/dev/null
            done
            exit 0
        done < <(wmctrl -lpx 2>/dev/null)
    done
) &
watcher=$!
trap 'kill "$watcher" 2>/dev/null || true' EXIT
wait "$WINE_PID"
LAUNCHBODY
    } | _save_launcher "$LAUNCH_SCRIPT"

    {
    cat << LAUNCHEOF
#!/usr/bin/env bash
export LD_LIBRARY_PATH=$(printf '%q' "$FREETYPE_DIR/lib64:$FREETYPE_DIR/lib32")"\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
export PATH=$(printf '%q' "$WINE_DIR/bin")":\$PATH"
export WINESERVER=$(printf '%q' "$WINESERVER_BIN")
export WINEPREFIX=$(printf '%q' "$WINEPREFIX")
export WINEDEBUG=-all
export WINEDLLPATH=$(printf '%q' "$LAUNCHER_DIR")"\${WINEDLLPATH:+:\$WINEDLLPATH}"
export DXVK_ASYNC=1
export DXVK_STATE_CACHE=1
export DXVK_CONFIG_FILE=$(printf '%q' "$WINEPREFIX/dxvk.conf")
export DXVK_STATE_CACHE_PATH=$(printf '%q' "$WINEPREFIX")
export mesa_glthread=true
export __GL_SHADER_DISK_CACHE=1
export __GL_SHADER_DISK_CACHE_PATH=$(printf '%q' "$WINEPREFIX")
export RADV_PERFTEST=gpl
export WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="--no-sandbox --disable-gpu-compositing --disable-gpu-vsync --in-process-gpu --disable-renderer-accessibility --disable-extensions --disable-component-extensions-with-background-pages --disk-cache-size=33554432 --disable-features=msEdgeSidebar"
CSP_EXE=$(printf '%q' "$STUDIO_EXE")
DIALOG_HELPER=$(printf '%q' "$LAUNCHER_DIR/csp-dialogs.py")
wine_bin=$(printf '%q' "$WINE_BIN")
args=()
LAUNCHEOF
    _virtual_desktop_launch
    cat <<'LAUNCHBODY'
exec "$wine_bin" "$CSP_EXE"
LAUNCHBODY
    } | _save_launcher "$LAUNCHER_STUDIO"
    shopt -u lastpipe
}

_systemd_quote() {
    local value=$1
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//$'\n'/\\n}
    value=${value//$'\r'/\\r}
    value=${value//$'\t'/\\t}
    value=${value//%/%%}
    # Environment= does not expand $, but Exec* arguments do.
    if [[ ${2:-} == exec ]]; then value=${value//\$/\$\$}; fi
    printf '"%s"' "$value"
}

_write_prewarm_service() {
    _save_launcher "$LAUNCHER_DIR/csp-prewarm.sh" <<'WARMEOF'
#!/usr/bin/env bash
# Paint keeps its active brush databases outside the material tree. Avoid
# crawling downloaded assets, saved documents and WebView caches at login.
user_dir="$WINEPREFIX/drive_c/users/$1"
roaming="$user_dir/AppData/Roaming"
shopt -s nullglob
files=()
# Give the active profile priority over old versioned caches.
for root in "$roaming/CELSYSUserData/CELSYS" "$user_dir/Documents/CELSYS" "$roaming/CELSYS" "$user_dir/AppData/Local/CELSYS"; do
    [[ -d $root ]] || continue
    for file in "$root"/CLIPStudioPaintVer*/Tool/EditImageTool{.todb,DownloadTool.dtdb} \
                "$root"/CLIPStudioPaintVer*/BrushPreset/BrushPreset.bfps \
                "$root"/CLIPStudioCommon/MaterialDB/{CatalogMaterial.cmdb,MaterialFolderTag.mfta}; do
        [[ -f $file && -r $file && ! -L $file ]] && files+=("$file")
    done
    (( ${#files[@]} )) && break
done
for file in "$roaming"/CELSYS/CLIPStudioPaint/*/CacheData/{SubToolPreview,PostScriptMap}.sqlite \
            "$roaming"/CELSYS/CLIPStudioPaint/*/Placement/placement.sqlite; do
    [[ -f $file && -r $file && ! -L $file ]] && files+=("$file")
done
# Idle I/O priority applies only to this login job and its readers. The
# server and Paint keep their normal priority, even on a slow boot drive.
if command -v ionice >/dev/null; then ionice -c 3 -p "$$" 2>/dev/null || :; fi
# Up to 64 MiB of brush data. No SQLite writes.
if (( ${#files[@]} )); then head -q -c 8M -- "${files[@]:0:8}" >/dev/null; fi

# These large Paint imports are separate from the brush databases. Warm
# the page cache once at login, without starting a Wine client or opening
# any documents. The executable and DLLs add at most 96 + 5 × 8 MiB.
paint="$WINEPREFIX/drive_c/Program Files/CELSYS/CLIP STUDIO 1.5/CLIP STUDIO PAINT"
exe="$paint/CLIPStudioPaint.exe"
[[ ${CSP_PRELOAD_PAINT:-1} != 0 && -f $exe && -s $exe && -r $exe && ! -L $exe ]] || exit 0
head -q -c 96M -- "$exe" >/dev/null
libs=()
for file in "$paint"/{QmPdkDll,ailia,libfbxsdk,icuuc65,skia}.dll; do
    [[ -f $file && -r $file && ! -L $file ]] && libs+=("$file")
done
if (( ${#libs[@]} )); then head -q -c 8M -- "${libs[@]}" >/dev/null; fi
WARMEOF
    [[ -d $HOME/.config/systemd/user ]] || mkdir -p "$HOME/.config/systemd/user"
    # systemd forbids a literal $ in the executable name. A fixed executable
    # keeps that path in an argument; nice -n 0 execs it with unchanged priority.
    _save_text "$HOME/.config/systemd/user/csp-wineserver.service" 644 << EOF
[Unit]
Description=Wine server pre-warm for CSP

[Service]
Type=simple
Environment=$(_systemd_quote "PATH=$WINE_DIR/bin:/usr/bin")
Environment=$(_systemd_quote "WINEPREFIX=$WINEPREFIX")
Environment=$(_systemd_quote "WINESERVER=$WINESERVER_BIN")
Environment=WINEDEBUG=-all
ExecStart=/usr/bin/nice -n 0 $(_systemd_quote "$WINESERVER_BIN" exec) -f -p
ExecStartPost=-/usr/bin/nice -n 15 $(_systemd_quote "$LAUNCHER_DIR/csp-prewarm.sh" exec) %u
Restart=on-failure
RestartSec=5s

[Install]
WantedBy=default.target
EOF
}

# Stages are siblings of the destination: hard links preserve the old inode
# (including a symlink itself), and the final rename cannot cross filesystems.
_stage_file() {
    local dest=$1
    _file_stage=$(mktemp -d "${dest%/*}/.csp-update.XXXXXXXX")
    _file_stages+=("$_file_stage") _file_targets+=("$dest")
    if [[ -e $dest || -L $dest ]]; then
        ln -PT -- "$dest" "$_file_stage/old"
    fi
}

_matches_previous() {
    case $3 in
        missing) [[ ! -e $1 && ! -L $1 ]] ;;
        empty) [[ -f $1 && ! -L $1 && ! -s $1 && $1 -ef $2 ]] ;;
        *) [[ -f $1 && ! -L $1 ]] && _sha256_matches "$1" "$3" && [[ $1 -ef $2 ]] ;;
    esac
}

_publish_file() {
    local stage=$1 dest=$2 previous=${3:-}
    local -a flags=(-f)
    if [[ -n $previous ]]; then
        # Check after all downloads and staging. Newer coreutils can also keep
        # the exact file displaced by the rename, even if another writer raced us.
        if [[ $previous == missing ]]; then
            flags=(-n)
        elif [[ $(LC_ALL=C mv --help) == *--exchange* ]]; then
            flags=(--exchange --no-copy)
        fi
        _matches_previous "$dest" "$stage/old" "$previous" || die "Wine file changed: $dest"
    else
        # A signal can arrive immediately after mv. Track identity and contents
        # before the rename. The Wine pair is prepared together, below.
        sha256sum < "$stage/new" > "$stage/digest"
        ln -T -- "$stage/new" "$stage/incoming"
    fi
    mv -T "${flags[@]}" -- "$stage/new" "$dest"
    if [[ -e $stage/new || -L $stage/new ]]; then
        _matches_previous "$stage/new" "$stage/old" "$previous" || die "Wine file changed: $dest"
    fi
}

_finish_files() {
    local i stage dest old
    for ((i=${#_file_stages[@]}-1; i>=0; --i)); do
        stage=${_file_stages[i]} dest=${_file_targets[i]}
        if (( $1 )) && [[ -f $stage/incoming && ( -L $stage/new || ! $stage/new -ef $stage/incoming ) ]]; then
            if [[ -L $dest || ! $dest -ef $stage/incoming ]] || ! sha256sum --status -c "$stage/digest" < "$dest"; then
                echo "File changed after publication; keeping $dest and recovery files in $stage" >&2
                continue
            fi
            old="$stage/old"
            if [[ -e $stage/new || -L $stage/new ]]; then old="$stage/new"; fi
            if [[ -e $old || -L $old ]]; then
                if ! mv -fT -- "$old" "$dest"; then
                    echo "Could not restore $dest; original saved in $old" >&2
                    continue
                fi
            else
                rm -f -- "$dest" || echo "Could not roll back $dest" >&2
            fi
        fi
        # A missing component may have only one good copy left after rollback.
        if (( $1 )) && [[ $PAINT_UI == --restore-ui && -f $stage/incoming ]] &&
           { [[ ! -f $dest.csp-stock || -L $dest.csp-stock ]] || ! cmp -s -- "$stage/incoming" "$dest.csp-stock"; }; then
            echo "Backup changed; original Wine component saved in $stage/incoming" >&2
            continue
        fi
        rm -rf -- "$stage" || echo "Could not clean up $stage" >&2
    done
    _file_stages=() _file_targets=()
}

_copy_patch() {
    local src=$1 dest=$2
    if cmp -s -- "$src" "$dest"; then return 0; fi
    _stage_file "$dest"
    cp -- "$src" "$_file_stage/new"
    cmp -s -- "$src" "$_file_stage/new" || die "Failed to verify copy of $src"
    _publish_file "$_file_stage" "$dest"
}

# Wine's regedit accepts REGEDIT4 on stdin. Import all settings for this
# stage at once, including repairs, even if user.reg has not been flushed.
_runtime_registry() {
    cat <<'REGEOF'
REGEDIT4

[HKEY_CURRENT_USER\Software\Wine\DllOverrides]
"dcomp"="native,builtin"
REGEOF
    if (( VIDEO_PATCHED )); then
        printf '%s\n' '"mfplat"="native,builtin"' '"mfreadwrite"="native,builtin"'
    fi
    # A Wine-only upgrade should not change the user's compatibility settings.
    if (( UPDATE_WINE )); then return 0; fi
    if (( ! UPDATE_ONLY )); then
        cat <<'REGEOF'
"concrt140"="native,builtin"

[HKEY_CURRENT_USER\Software\Wine]
"Version"="win10"
REGEOF
    fi
    cat <<'REGEOF'

[HKEY_CURRENT_USER\Software\Wine\WineDbg]
"ShowCrashDialog"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\PlugPlay]
"Start"=dword:00000004

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\WineBus]
"Start"=dword:00000004
REGEOF
    if (( CJK_READY )); then _cjk_registry; fi
}

_install_runtime_patches() {
    local dcomp pthread
    local font_name="WenQuanYi Micro Hei" font_file="wqy-microhei.ttc"
    local VIDEO_PATCHED=0 CJK_READY=0
    # Older standalone installs cached a different DLL under the plain name.
    fetch_asset "patches/dcomp/dcomp.dll" dcomp "-$ASSET_REV"
    fetch_asset "patches/dcomp/libwinpthread-1.dll" pthread
    [[ -s "$dcomp" && -s "$pthread" ]] || die "missing dcomp.dll or libwinpthread-1.dll"
    [[ -d $SYS32 && -d $LAUNCHER_DIR ]] || mkdir -p "$SYS32" "$LAUNCHER_DIR"
    _copy_patch "$dcomp" "$LAUNCHER_DIR/dcomp.dll"
    _copy_patch "$dcomp" "$SYS32/dcomp.dll"
    _copy_patch "$pthread" "$SYS32/libwinpthread-1.dll"
    ok "dcomp.dll (CLIP STUDIO and Paint font cache, login/store panels)"
    _install_patches
    if (( ! UPDATE_WINE )); then install_cjk_font_fix; fi
    _pending_registry=$(_runtime_registry)
}

_apply_runtime_registry() {
    run "$WINE_BIN" regedit /S - <<< "$_pending_registry" || die "could not apply Wine registry settings"
}

_install_patches() {
    local win="patches/x86_64-windows-wine${WINE_VERSION}" unix="patches/x86_64-unix-wine${WINE_VERSION}"
    local _patches_win="$SCRIPT_DIR/$win" _patches_unix="$SCRIPT_DIR/$unix"

    if [[ "$SCRIPT_DIR" == "$DOWNLOAD_DIR" ]] ||
       [[ ! -f "$_patches_win/mfplat.dll" ]] ||
       [[ ! -f "$_patches_win/mfreadwrite.dll" ]] ||
       [[ ! -f "$_patches_win/winegstreamer.dll" ]] ||
       [[ ! -f "$_patches_unix/winegstreamer.so" ]]; then
        if ! _try_fetch_patch "$win/mfplat.dll" || ! _try_fetch_patch "$win/mfreadwrite.dll" ||
           ! _try_fetch_patch "$win/winegstreamer.dll" || ! _try_fetch_patch "$unix/winegstreamer.so"; then
            warn "exact patches not available for Wine ${WINE_VERSION}; video export may not work"
            return
        fi
        _patches_win="$DOWNLOAD_DIR/$win"
        _patches_unix="$DOWNLOAD_DIR/$unix"
    fi

    local _ok=0
    if [[ -f "$_patches_win/mfplat.dll" ]] &&
       [[ -f "$_patches_win/mfreadwrite.dll" ]] &&
       [[ -f "$_patches_win/winegstreamer.dll" ]] &&
       [[ -f "$_patches_unix/winegstreamer.so" ]]; then
        local _wine_win="$WINE_DIR/lib/wine/x86_64-windows"
        [[ -d "$_wine_win" ]] || _wine_win="$WINE_DIR/lib64/wine/x86_64-windows"
        local _wine_unix="$WINE_DIR/lib/wine/x86_64-unix"
        [[ -d "$_wine_unix" ]] || _wine_unix="$WINE_DIR/lib64/wine/x86_64-unix"

        if [[ -d "$_wine_win" && -d "$_wine_unix" ]]; then
            for dll in mfplat.dll mfreadwrite.dll winegstreamer.dll; do
                _copy_patch "$_patches_win/$dll" "$_wine_win/$dll"
                _copy_patch "$_patches_win/$dll" "$SYS32/$dll"
            done
            _copy_patch "$_patches_unix/winegstreamer.so" "$_wine_unix/winegstreamer.so"
            _ok=1
        fi
    fi

    if [[ $_ok -eq 1 ]]; then
        VIDEO_PATCHED=1
        ok "patches applied: video export"
    else
        warn "exact patches not available for Wine ${WINE_VERSION}; video export may not work"
    fi
}

_check_ui_backup() {
    if [[ ! -f $1 || -L $1 ]] || ! _sha256_matches "$1" "$2"; then
        die "Invalid original Wine backup: $1"
    fi
}

# This operation only replaces the native pair. Never start or stop Wine, run
# regedit or change a prefix here. Mixed pairs fall back to stock GetProp.
_switch_paint_ui() {
    local -a files=("$WINESERVER_BIN" "$WINE_DIR/lib/wine/x86_64-unix/win32u.so")
    local -a stock=("$STOCK_WINESERVER_SHA" "$STOCK_WIN32U_SHA") stages=() previous=()
    local i file rel backup src target libc stage check='' alt="$WINE_DIR/lib64/wine/x86_64-unix/win32u.so"
    if [[ -e $alt || -L $alt || -e $alt.csp-stock || -L $alt.csp-stock ]]; then
        file=${files[1]}
        if [[ ! ${file%/*} -ef ${alt%/*} && ( -e $file || -L $file || -e $file.csp-stock || -L $file.csp-stock ) ]]; then
            die 'Conflicting win32u.so files or backups in lib and lib64. Check both directories first.'
        fi
        files[1]=$alt
    fi
    if [[ $PAINT_UI == --restore-ui ]]; then check=restore; fi
    if [[ ! -f $CSP_INSTALL_PATH || $(_detect_installed_wine) != 11.4 ]] || ! _wine_runtime_ready "$WINE_DIR" "$check"; then
        die 'Paint UI patch requires an existing installation with bundled Wine 11.4.'
    fi
    if [[ $PAINT_UI == --paint-ui ]]; then
        libc=$(getconf GNU_LIBC_VERSION 2>/dev/null || true)
        if [[ $(uname -m) != x86_64 || ! $libc =~ ^glibc\ 2\.([0-9]+)$ ]] || (( BASH_REMATCH[1] < 38 )); then
            die 'Paint UI binaries require x86-64 Linux with glibc 2.38 or newer.'
        fi
    fi
    for i in 0 1; do
        file=${files[i]}
        rel="patches/paint-ui/${file##*/}"
        backup="$file.csp-stock"
        if [[ -e $backup || -L $backup ]]; then
            _check_ui_backup "$backup" "${stock[i]}"
        fi
        target=${stock[i]}
        if [[ $check == restore && -f $backup && ! -L $file && ( ! -e $file || ( -f $file && ! -s $file ) ) ]]; then
            if [[ -f $file ]]; then previous[i]=empty; else previous[i]=missing; fi
            info "Restoring missing or empty $file from verified backup"
        else
            [[ -f $file && ! -L $file && -x $file ]] || die "Expected a regular Wine executable: $file"
            if _sha256_matches "$file" "${stock[i]}"; then
                previous[i]=${stock[i]}
            else
                _sha256_matches "$file" "${ASSET_SHA256[$rel]}" || die "Refusing to overwrite a custom Wine file: $file"
                [[ -f $backup ]] || die "Missing original Wine backup: $backup"
                previous[i]=${ASSET_SHA256[$rel]}
            fi
            if [[ $PAINT_UI == --paint-ui ]]; then target=${ASSET_SHA256[$rel]}; fi
            # An older failed install could leave the live server hard-linked
            # to its backup. Restore it to a separate inode even if bytes match.
            if [[ ${previous[i]} == "$target" && ! $file -ef $backup ]]; then continue; fi
            info "$PAINT_UI: $file"
        fi
        if (( DRY_RUN )); then continue; fi
        if [[ $PAINT_UI == --paint-ui ]]; then
            fetch_asset "$rel" src "-$ASSET_REV"
        else
            src=$backup
        fi
        _stage_file "$file"
        stages[i]=$_file_stage
        install -m755 -- "$src" "$_file_stage/new"
        _sha256_matches "$_file_stage/new" "$target" || die "Unexpected Wine component: $src"
        printf '%s  -\n' "$target" > "$_file_stage/digest"
        ln -T -- "$_file_stage/new" "$_file_stage/incoming"
        # A rollback must not make the live executable a hard link to its backup.
        if [[ ! -e $backup ]]; then
            cp -p -- "$_file_stage/old" "$_file_stage/stock"
            _sha256_matches "$_file_stage/stock" "${stock[i]}" || die "Wine file changed: $file"
        fi
    done
    if (( DRY_RUN )); then ok "$PAINT_UI (dry run)"; return; fi
    # Finish both checks and both downloads before creating any persistent files.
    for i in "${!stages[@]}"; do
        file=${files[i]} stage=${stages[i]}
        if [[ -f $stage/stock ]]; then
            ln -T -- "$stage/stock" "$file.csp-stock"
        fi
    done
    # Use the main shell's EXIT and signal handlers for both renames.
    for i in "${!stages[@]}"; do
        file=${files[i]} stage=${stages[i]}
        _publish_file "$stage" "$file" "${previous[i]}"
    done
    for i in 0 1; do
        file=${files[i]} backup=${files[i]}.csp-stock
        target=${stock[i]}
        if [[ $PAINT_UI == --paint-ui ]]; then target=${ASSET_SHA256[patches/paint-ui/${file##*/}]}; fi
        if [[ ! -f $file || -L $file || ! -x $file ]] || ! _sha256_matches "$file" "$target"; then
            die "Wine file changed: $file"
        fi
        if [[ $PAINT_UI == --paint-ui || -n ${stages[i]:-} || -e $backup || -L $backup ]]; then
            _check_ui_backup "$backup" "${stock[i]}"
            [[ ! $file -ef $backup ]] || die "Wine file shares its backup: $file"
        fi
    done
    _committed=1
    ok "$PAINT_UI complete. Log out and back in if the pre-warm service is running."
}

# DXVK uses private interfaces between its DLLs. Require the matching 3.1.1
# pair, and install only alongside Paint. The system32 files stay untouched.
PAINT_DXGI_SHA=5832899d5b7e028a162f4cae64bcfd4088452fb60eb65f8fa321f57153c8d26a
_check_dxvk_pair() {
    local dir=${CSP_INSTALL_PATH%/*}
    shopt -s nullglob
    local -a d3d=("$dir"/[dD]3[dD]11.[dD][lL][lL])
    local -a sys_dxgi=("$SYS32"/[dD][xX][gG][iI].[dD][lL][lL]) sys_d3d=("$SYS32"/[dD]3[dD]11.[dD][lL][lL])
    shopt -u nullglob
    (( ! ${#d3d[@]} )) || die "Conflicting local DLL: ${d3d[0]}"
    if (( ${#sys_dxgi[@]} != 1 || ${#sys_d3d[@]} != 1 )) || [[ ! -f ${sys_dxgi[0]} || ! -f ${sys_d3d[0]} ]] ||
        ! _sha256_matches "${sys_dxgi[0]}" e3c1178eb7f0dd59f91bcfcc257549e5b9cfdb5e8508719293de7f8704f53160 ||
        ! _sha256_matches "${sys_d3d[0]}" 0a203b6255c893430f0a8461c618962df04e62aa41538d5a875b21868317cf9f; then
        die 'Paint idle mode requires the original DXVK 3.1.1 x64 dxgi.dll and d3d11.dll. Use --restore-idle first.'
    fi
}

_check_paint_idle() {
    local dxgi libraries=("${CSP_INSTALL_PATH%/*}"/[dD][xX][gG][iI].[dD][lL][lL])
    for dxgi in "${libraries[@]}"; do
        if [[ -f $dxgi ]] && _sha256_matches "$dxgi" "$PAINT_DXGI_SHA"; then
            if [[ -L $dxgi ]] || (( ${#libraries[@]} > 1 )); then
                die "Resolve duplicate or symlinked DXGI files in ${CSP_INSTALL_PATH%/*} before reinstalling."
            fi
            if [[ $1 == reinstall ]]; then
                die 'Run --restore-idle before reinstalling. A full install can change DXVK versions.'
            fi
            _check_dxvk_pair
        fi
    done
}

_switch_paint_idle() {
    local dir=${CSP_INSTALL_PATH%/*} src="$SCRIPT_DIR/patches/paint-idle/dxgi.dll" target
    [[ -d $dir && ! -L $dir ]] || die 'Paint directory missing or symlinked.'
    # Wine resolves names case-insensitively. Refuse ambiguous directories.
    shopt -s nullglob
    local -a existing=("$dir"/[dD][xX][gG][iI].[dD][lL][lL])
    (( ${#existing[@]} <= 1 )) || die "Multiple local DXGI libraries in $dir"
    target=${existing[0]:-"$dir/dxgi.dll"}
    if [[ -e $target || -L $target ]]; then
        if [[ ! -f $target || -L $target ]] || ! _sha256_matches "$target" "$PAINT_DXGI_SHA"; then
            die "Refusing to change a custom file: $target"
        fi
    fi
    if [[ $PAINT_UI == --restore-idle ]]; then
        if [[ -f $target ]] && (( ! DRY_RUN )); then rm -- "$target"; fi
        ok "--restore-idle: $target"
        exit 0
    fi
    if [[ ! -f $CSP_INSTALL_PATH || -L $CSP_INSTALL_PATH || $(_detect_installed_wine) != 11.4 ]] || ! _wine_runtime_ready "$WINE_DIR"; then
        die 'Paint idle mode requires an existing Paint installation with Wine 11.4.'
    fi
    grep -Fq 'dxgi,*dxgi,d3d11,d3d10core=b"' "$LAUNCH_SCRIPT" ||
        die 'Run --update first to enable WineD3D with a Paint-local DXGI library.'
    _check_dxvk_pair
    if [[ $SCRIPT_DIR == "$DOWNLOAD_DIR" || ! -f $src ]] || ! _sha256_matches "$src" "$PAINT_DXGI_SHA"; then
        die 'Run --paint-idle from a checkout containing the verified DXGI build and licenses.'
    fi
    if (( ! DRY_RUN )) && [[ ! -e $target ]]; then
        _idle_stage=$(mktemp "$dir/.paint-idle.XXXXXXXX")
        install -m644 -- "$src" "$_idle_stage"
        _sha256_matches "$_idle_stage" "$PAINT_DXGI_SHA" || die 'DXGI copy failed verification.'
        ln -T -- "$_idle_stage" "$target"
    fi
    ok "--paint-idle: $target"
}

# Keep standalone scripts self-contained. Check both the spelling of the
# prefix (including a link inside the tree) and its resolved destination.
_protect_prefix() {
    local root prefix mode
    for mode in -ms -m; do
        root=$(realpath "$mode" -- "$1") || die "Cannot resolve $1"
        prefix=$(realpath "$mode" -- "$2") || die "Cannot resolve $2"
        if [[ $prefix == "$root" || $prefix == "$root/"* ]]; then
            die "Unsafe WINEPREFIX inside $1: $2. Move the prefix outside CSPenguin's managed directories first."
        fi
    done
    # An earlier install may have used a different WINEPREFIX. Refuse to
    # discard even an unregistered Wine tree, regardless of today's shell.
    if [[ -d $1 ]]; then
        local nested
        nested=$(find -H "$1" -name drive_c -print -quit) || die "Cannot check $1 for Wine prefixes"
        [[ -z $nested ]] || die "Unsafe WINEPREFIX inside $1: ${nested%/*}. Move it outside CSPenguin's managed directories first."
    fi
}

_lock_directory() {
    local fd
    exec {fd}<"$1"
    flock -n -x "$fd" || die "Another CSPenguin operation is using $1"
    _locks+=("$fd")
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ -z $PAINT_UI ]]; then
    _protect_prefix "$LAUNCHER_DIR" "$WINEPREFIX"
    _protect_prefix "$DOWNLOAD_DIR" "$WINEPREFIX"
fi
if (( ! DRY_RUN )); then
    if [[ -z $PAINT_UI ]]; then mkdir -p "$LAUNCHER_DIR"; fi
    if [[ -d $LAUNCHER_DIR ]]; then _lock_directory "$LAUNCHER_DIR"; fi
    if [[ -d $WINEPREFIX ]]; then _lock_directory "$WINEPREFIX"; fi
    if [[ $PAINT_UI != --restore-idle && $PAINT_UI != --restore-ui ]]; then
        mkdir -p "$DOWNLOAD_DIR"
        LOG_FILE="$DOWNLOAD_DIR/csp-install.log"
        echo "CSPenguin-Installer > $(date)" > "$LOG_FILE"
    fi
fi
_new_prefix=0
if [[ ! -e $WINEPREFIX/drive_c && ! -e $WINEPREFIX/user.reg && ! -e $WINEPREFIX/system.reg ]]; then
    _new_prefix=1
fi

if [[ $PAINT_UI == --paint-idle || $PAINT_UI == --restore-idle ]]; then
    if (( DRY_RUN )); then info 'Dry run; no files will change.'; fi
    _switch_paint_idle
    exit 0
elif [[ -n $PAINT_UI ]]; then
    _switch_paint_ui
    exit 0
fi

# existing install found and no mode flag given -- ask what to do
if [[ $DRY_RUN -eq 0 && $UPDATE_ONLY -eq 0 && $UPDATE_WINE -eq 0 && -f "$LAUNCH_SCRIPT" ]]; then
    _found_wine=$(_detect_installed_wine || echo "unknown")
    echo ""
    echo -e "  ${YELLOW}${BOLD}existing CSPenguin install found${RESET} ${DIM}(Wine $_found_wine, $LAUNCHER_DIR)${RESET}"
    echo ""
    echo "    1) update       - regenerate launch scripts/config only; keeps your CSP install and Wine version as-is (fast)"
    echo "    2) update wine  - install or repair the supported bundled Wine runtime"
    echo "    3) reinstall    - run the full installer again"
    echo "    4) cancel"
    echo ""
    _choice=""
    read -t 10 -rp "  choice [will automatically cancel in 10s]: " _choice </dev/tty || true
    echo ""
    _log "menu (existing install found): choice='${_choice:-<empty/timeout>}'"
    case "${_choice:-4}" in
        1) UPDATE_ONLY=1; info "selected: update" ;;
        2) UPDATE_WINE=1; info "selected: update wine" ;;
        3) ok "proceeding with fresh install" ;;
        *) info "cancelled"; exit 0 ;;
    esac
fi

# --update/--update-wine given but no existing install found
if [[ $UPDATE_ONLY -eq 1 || $UPDATE_WINE -eq 1 ]] && [[ ! -f "$LAUNCH_SCRIPT" ]]; then
    _flag_name="--update"
    [[ $UPDATE_WINE -eq 1 ]] && _flag_name="--update-wine"
    (( ! DRY_RUN )) || die "$_flag_name requires an existing CSPenguin installation"
    echo ""
    echo -e "  ${YELLOW}${BOLD}no existing CSPenguin install found${RESET} ${DIM}($LAUNCHER_DIR)${RESET}"
    echo "  $_flag_name needs an existing install to update."
    echo ""
    echo "    1) install now - run a full fresh install instead"
    echo "    2) cancel"
    echo ""
    _choice=""
    read -t 10 -rp "  choice [will automatically cancel in 10s]: " _choice </dev/tty || true
    echo ""
    _log "menu (no existing install, $_flag_name given): choice='${_choice:-<empty/timeout>}'"
    case "${_choice:-2}" in
        1) UPDATE_ONLY=0; UPDATE_WINE=0; ok "proceeding with fresh install" ;;
        *) info "cancelled"; exit 0 ;;
    esac
fi

if (( UPDATE_ONLY || UPDATE_WINE )) && [[ ! -f "$CSP_INSTALL_PATH" ]]; then
    die "CSP not found at $CSP_INSTALL_PATH — check WINEPREFIX or run a full install first"
fi
if (( UPDATE_ONLY || UPDATE_WINE )); then _check_paint_idle update; fi

# ============================================================
# --update-wine / -w : install the supported Wine runtime without reinstalling CSP
# ============================================================
if [[ $UPDATE_WINE -eq 1 ]]; then
    echo ""
    echo -e "  ${TEAL}${BOLD}[*] Wine update mode${RESET}"
    echo ""

    # detect currently installed Wine version
    _current_wine=$(_detect_installed_wine) \
        || die "could not detect installed Wine version from $LAUNCH_SCRIPT"
    _check_saved_ui "$WINE_DIR"
    info "currently installed:     Wine $_current_wine"
    info "this installer supports: Wine $WINE_VERSION"
    if (( DRY_RUN )); then
        ok "Wine $_current_wine -> $WINE_VERSION, matching patches and launchers (dry run)"
        exit 0
    fi

    # informational only -- let the user know if upstream has moved past
    # what this installer currently supports
    info "checking upstream for newer Wine releases..."
    _upstream_latest=$(_latest_kron4ek_wine || true)
    if [[ -n "$_upstream_latest" ]] && [[ "$_upstream_latest" != "$WINE_VERSION" ]]; then
        warn "Wine $_upstream_latest is available upstream, but this installer's patches are only tested against Wine $WINE_VERSION"
        info "check https://github.com/$REPO for an updated installer script"
    fi

    if [[ "$_current_wine" == "$WINE_VERSION" ]] && _wine_runtime_ready "$WINE_DIR"; then
        echo ""
        echo -e "  ${YELLOW}${BOLD}already at supported Wine $WINE_VERSION${RESET} ${DIM}-- nothing to update${RESET}"
        echo ""
        echo "    1) update    - regenerate launch scripts/config anyway"
        echo "    2) reinstall - run the full installer again"
        echo "    3) cancel"
        echo ""
        _choice=""
        read -t 10 -rp "  choice [will automatically cancel in 10s]: " _choice </dev/tty || true
        echo ""
        _log "menu (already at supported Wine $WINE_VERSION): choice='${_choice:-<empty/timeout>}'"
        case "${_choice:-3}" in
            1) UPDATE_WINE=0; UPDATE_ONLY=1; info "selected: update" ;;
            2) UPDATE_WINE=0; UPDATE_ONLY=0; ok "proceeding with fresh install" ;;
            *) info "cancelled"; exit 0 ;;
        esac
    else
        if [[ "$(_wine_version_cmp "$WINE_VERSION" "$_current_wine")" == "-1" ]]; then
            echo ""
            echo -e "  ${YELLOW}${BOLD}current wine version: $_current_wine is newer than the recommended wine version: $WINE_VERSION${RESET}"
            echo -e "  ${DIM}continuing will downgrade to $WINE_VERSION to ensure compatibility.${RESET}"
            echo ""
            _confirm=""
            read -t 10 -rp "  continue with downgrade? [y/N, cancels in 10s]: " _confirm </dev/tty || true
            _log "downgrade confirmation ($_current_wine -> $WINE_VERSION): answer='${_confirm:-<empty/timeout>}'"
            [[ "$_confirm" =~ ^[Yy]$ ]] || { info "cancelled"; exit 0; }
            ok "downgrading Wine $_current_wine -> $WINE_VERSION"
        elif [[ "$_current_wine" == "$WINE_VERSION" ]]; then
            info "repairing incomplete Wine $WINE_VERSION runtime"
        else
            ok "upgrading Wine $_current_wine -> $WINE_VERSION"
        fi

        # download the supported Wine build
        _wine_url="https://github.com/Kron4ek/Wine-Builds/releases/download/${WINE_VERSION}/wine-${WINE_VERSION}-amd64.tar.xz"
        _wine_tar="$DOWNLOAD_DIR/wine-${WINE_VERSION}-amd64.tar.xz"
        mkdir -p "$DOWNLOAD_DIR"
        download_progress "Wine ${WINE_VERSION}" "$_wine_url" "$_wine_tar"

        _extract_wine "$_wine_tar"
        _bundle_freetype

        export PATH="$WINE_DIR/bin:$PATH"
        export WINEPREFIX WINEARCH WINESERVER="$WINESERVER_BIN"
        _install_runtime_patches
        _write_launchers
        info "launcher scripts regenerated"

        # Keep an existing opt-in pre-warm service pointed at the new runtime.
        _prewarm_service="$HOME/.config/systemd/user/csp-wineserver.service"
        if [[ -f "$_prewarm_service" ]]; then
            _write_prewarm_service
        fi
        _check_paint_idle update
        _apply_runtime_registry
        _committed=1
        if [[ -f $_prewarm_service ]]; then
            systemctl --user daemon-reload 2>/dev/null || warn "could not reload wineserver service"
        fi

        _old_wine_dir="$LAUNCHER_DIR/wine-${_current_wine}"
        if [[ -d "$_old_wine_dir" && "$_old_wine_dir" != "$WINE_DIR" ]]; then
            rm -rf -- "$_old_wine_dir"
            info "removed old Wine ${_current_wine}"
        fi

        # refresh desktop database
        update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true

        ok "update to Wine ${WINE_VERSION} complete!"
        exit 0
    fi
fi

# --update: skip install steps, just regenerate launch scripts + config
if [[ $UPDATE_ONLY -eq 1 ]]; then
    # --update follows the launcher, even if another runtime is also present.
    _installed_wine=$(_detect_installed_wine || true)
    if [[ -n "$_installed_wine" ]]; then
        WINE_VERSION="$_installed_wine"
        WINE_DIR="$LAUNCHER_DIR/wine-${WINE_VERSION}"
        WINE_BIN="$WINE_DIR/bin/wine"
        WINESERVER_BIN="$WINE_DIR/bin/wineserver"
        FREETYPE_DIR="$WINE_DIR/lib/freetype2-${FREETYPE_VERSION}"
    fi

    export PATH="$WINE_DIR/bin:$PATH"
    export WINEPREFIX WINEARCH WINESERVER="$WINESERVER_BIN"

    _wine_runtime_ready "$WINE_DIR" || die "Wine missing or incomplete at $WINE_DIR — run --update-wine to repair it"

    echo ""
    echo -e "  ${TEAL}${BOLD}CSPenguin update mode${RESET}"
    echo -e "  ${DIM}regenerating launch scripts, config, and service${RESET}"
    echo ""

    TOTAL_STEPS=3
    step "configuration"
    if (( DRY_RUN )); then
        ok "registry, DXVK, fonts, FreeType, Gecko and patches (dry run)"
    else
        _bundle_freetype
        _ensure_dxvk_config
        _install_gecko
        _install_runtime_patches
        _check_paint_idle update
        ok "patches + dxvk.conf"
    fi
fi

if [[ $UPDATE_ONLY -eq 0 ]]; then

_check_paint_idle reinstall

# banner + version select

echo ""
echo ""
echo -e "          .--."
echo -e "         |o_o |  ${TEAL}${BOLD}CSPenguin-Installer!${RESET}"
echo -e "         |:_/ |  ${DIM}Never stop drawing.${RESET}"
echo -e "        //   \\ \\"
echo -e "       (|     | )  ${DIM}sudo may ask for your password${RESET}"
echo -e "      /'\_   _/\`\\  ${DIM}to install missing packages.${RESET}"
echo -e "      \___)=(___/"
echo ""
echo ""
echo -e "  ${BOLD}Which version of Clip Studio Paint?${RESET}"
echo "    1) 5.1.2"
echo "    2) 5.0.4 (perpetual)"
echo "    3) 4.1.0"
echo "    4) 4.0.10 (perpetual)"
echo "    5) 3.2.3"
echo "    6) 3.0.8 (perpetual)"
echo "    7) 2.3.4"
echo "    8) 2.0.6 (perpetual)"
echo "    9) 1.13.2"
echo "    10) custom installer path or URL"
echo ""

CSP_VERSION="" CSP_URL="" CSP_INSTALLER=""
while true; do
    if (( DRY_RUN )); then choice=1; else read -rp "  choice [1]: " choice </dev/tty; fi
    choice="${choice:-1}"
    case "$choice" in
        1) CSP_VERSION="512"; break ;;
        2) CSP_VERSION="504"; break ;;
        3) CSP_VERSION="410"; break ;;
        4) CSP_VERSION="4010"; break ;;
        5) CSP_VERSION="323"; break ;;
        6) CSP_VERSION="308"; break ;;
        7) CSP_VERSION="234"; break ;;
        8) CSP_VERSION="206"; break ;;
        9) CSP_VERSION="1132"; break ;;
        10)
            read -rp "  path or URL: " custom </dev/tty
            if [[ "$custom" == https://* || "$custom" == http://* ]]; then
                CSP_URL="$custom"
                # URLs with the same basename can refer to different installers.
                _url_id=$(printf '%s' "$custom" | sha256sum)
                CSP_INSTALLER="$DOWNLOAD_DIR/custom-${_url_id%% *}.exe"
            elif [[ -f "$custom" && -s "$custom" && -r "$custom" ]]; then
                CSP_INSTALLER=$(realpath -- "$custom")
            else
                echo "  file missing, empty or unreadable: $custom"; continue
            fi
            CSP_VERSION="custom"
            break ;;
        *) echo "  pick 1-10" ;;
    esac
done

if [[ "$CSP_VERSION" != "custom" ]]; then
    CSP_URL="https://vd.clipstudio.net/clipcontent/paint/app/${CSP_VERSION}/CSP_${CSP_VERSION}w_setup.exe"
    CSP_INSTALLER="$DOWNLOAD_DIR/CSP_${CSP_VERSION}w_setup.exe"
fi
# [1/7] dependencies

step "dependencies"
info "checking for required system packages..."

_missing=()
command -v wget >/dev/null 2>&1 || _missing+=(wget)
command -v curl >/dev/null 2>&1 || _missing+=(curl)
command -v unzstd >/dev/null 2>&1 || _missing+=(zstd)
command -v wmctrl >/dev/null 2>&1 || _missing+=(wmctrl)
command -v xprop >/dev/null 2>&1 || _missing+=(xprop)
command -v file >/dev/null 2>&1 || _missing+=(file)
command -v cabextract >/dev/null 2>&1 || _missing+=(cabextract)
if (( DRY_RUN )); then
    # gst-inspect creates a registry under XDG_CACHE_HOME even with updates disabled.
    command -v gst-inspect-1.0 >/dev/null || _missing+=("gstreamer tools")
    info "skipping GStreamer plugin scan (dry run)"
else
    _gst_ok || _missing+=("gstreamer plugins")
fi

if [[ ${#_missing[@]} -gt 0 ]]; then
    warn "missing: ${_missing[*]}"
    _pm="$(_detect_pm)"
    if [[ "$_pm" == "unknown" ]]; then
        die "unsupported distro, install wget, curl, and gstreamer plugins manually"
    fi
    if (( DRY_RUN )); then
        _ans=y
    else
        printf '  %b│%b ' "$TEAL" "$RESET" || true
        read -rp "  install automatically? [Y/n]: " _ans </dev/tty
    fi
    if [[ "${_ans:-y}" =~ ^[Yy]$ ]]; then
        if [[ $DRY_RUN -eq 1 ]]; then
            ok "dependencies (dry run)"
        else
            case "$_pm" in
                pacman) _install_deps_pacman ;;
                dnf)    _install_deps_dnf ;;
                apt)    _install_deps_apt ;;
            esac
        fi
    else
        die "install dependencies manually, then re-run"
    fi
fi

if (( ! DRY_RUN )); then _ensure_wine_loader; fi
ok "dependencies"

# [2/7] downloads

step "downloads"
info "grabbing Wine, WebView2, and the CSP installer."
if [[ $DRY_RUN -eq 0 ]]; then
    mkdir -p "$DOWNLOAD_DIR" "$LAUNCHER_DIR"
fi

_wine_tar="$DOWNLOAD_DIR/wine-${WINE_VERSION}-amd64.tar.xz"
_need_wine=0
_wine_runtime_ready "$WINE_DIR" || _need_wine=1

if [[ -n "${CSP_URL:-}" ]]; then
    download_progress "Clip Studio Paint" "$CSP_URL" "$CSP_INSTALLER"
else
    ok "Clip Studio Paint (local file)"
fi

_dl_pids=()
_dl_names=()
_dl_dests=()
_dl_tmps=()

_queue_dl() {
    local name="$1" url="$2" dest="$3"
    if [[ -f "$dest" && -s "$dest" ]]; then
        ok "$name (cached)"
        return
    fi
    if [[ $DRY_RUN -eq 1 ]]; then
        ok "$name (dry run)"
        return
    fi
    local tmp="${dest}.part"
    wget -q --timeout=30 --tries=3 -O "$tmp" "$url" &
    _dl_pids+=($!)
    _dl_names+=("$name")
    _dl_dests+=("$dest")
    _dl_tmps+=("$tmp")
}

if (( _need_wine )); then
    _queue_dl "Wine ${WINE_VERSION}" "$WINE_URL" "$_wine_tar"
else
    ok "Wine ${WINE_VERSION} (cached)"
fi
# On a reinstall, defer downloading until Wine can verify the existing runtime.
if [[ ! -d "$WEBVIEW2_APP" ]]; then
    _queue_dl "WebView2 Runtime" "$WEBVIEW2_URL" "$WEBVIEW2_INSTALLER"
fi
if (( ! SKIP_WINETRICKS )); then
    _queue_dl "winetricks" "$WINETRICKS_URL" "$WINETRICKS_BIN"
fi

if [[ ${#_dl_pids[@]} -gt 0 ]]; then
    _frames=('|' '/' '-' "\\")
    _i=0
    _remaining=${#_dl_pids[@]}
    while [[ $_remaining -gt 0 ]]; do
        for _j in "${!_dl_pids[@]}"; do
            if [[ -n "${_dl_pids[$_j]:-}" ]] && ! kill -0 "${_dl_pids[$_j]}" 2>/dev/null; then
                wait "${_dl_pids[$_j]}" || die "download failed: ${_dl_names[$_j]}"
                mv "${_dl_tmps[$_j]}" "${_dl_dests[$_j]}"
                printf "\r%80s\r" ""
                ok "${_dl_names[$_j]}"
                unset '_dl_pids[$_j]'
                _remaining=$((_remaining - 1))
            fi
        done
        if [[ $_remaining -gt 0 ]]; then
            _pending=""
            for _j in "${!_dl_names[@]}"; do
                [[ -n "${_dl_pids[$_j]:-}" ]] && _pending+="${_dl_names[$_j]}, "
            done
            _pending="${_pending%, }"
            printf "\r  ${TEAL}│${RESET} ${TEAL}%s${RESET} ${DIM}%s${RESET}  " "${_frames[$((_i % 4))]}" "$_pending"
            sleep 0.2
            _i=$((_i + 1))
        fi
    done
fi

if [[ $DRY_RUN -eq 0 ]]; then
    if (( _need_wine )); then _extract_wine "$_wine_tar"; fi
    _bundle_freetype
    if (( ! SKIP_WINETRICKS )); then chmod +x "$WINETRICKS_BIN"; fi
    export PATH="$WINE_DIR/bin:$PATH"
fi

# For debugging when using a VM, avoids error during testing
if [[ -z "${LIBGL_ALWAYS_SOFTWARE:-}" ]] \
    && command -v systemd-detect-virt >/dev/null 2>&1 \
    && [[ "$(systemd-detect-virt 2>/dev/null)" != "none" ]]; then
    export LIBGL_ALWAYS_SOFTWARE=1
    export MESA_LOADER_DRIVER_OVERRIDE=llvmpipe
    ok "Mesa software rendering (VM without working DRI3)"
fi

# [3/7] wine prefix

step "wine prefix"
info "setting up a fresh Wine environment for CSP."
if [[ $DRY_RUN -eq 0 ]]; then
    export WINEPREFIX WINEARCH WINESERVER="$WINESERVER_BIN"
    if [[ ! -d $WINEPREFIX ]]; then
        mkdir -p "$WINEPREFIX"
        _lock_directory "$WINEPREFIX"
    fi
    "$WINESERVER_BIN" -k 2>/dev/null || true
    _started_prefix=1
fi
# Use this runtime's loader explicitly. During initialisation Wine can block
# on Mono/Gecko dialogs until startup times out (kernel32.dll, exit 53).
# The overrides apply only to this command; .NET and Gecko follow in step 4.
wait_for "initialising prefix" env WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml=" \
    "$WINE_BIN" wineboot.exe --init

# [4/7] runtime + patches

step "runtime + patches"
info "installing fonts, libraries, and fixes."

if [[ $SKIP_WINETRICKS -eq 1 ]]; then
    ok "winetricks (skipped)"
else
    _wt_log="$WINEPREFIX/winetricks.log"
    _wt_needed=()
    for pkg in corefonts vcrun2022 dotnet48 dxvk vkd3d; do
        grep -qx "$pkg" "$_wt_log" 2>/dev/null || _wt_needed+=("$pkg")
    done
    if [[ ${#_wt_needed[@]} -eq 0 ]]; then
        ok "winetricks packages (already installed)"
    else
        [[ " ${_wt_needed[*]} " == *" dotnet48 "* ]] && warn "this can take 10-30 min, go pet a cat!"
        _check_paint_idle reinstall
        wait_for "${_wt_needed[*]}" env WINEDEBUG=-all "$WINETRICKS_BIN" -q "${_wt_needed[@]}"
    fi
fi

_install_gecko

# compatibility settings (must be after winetricks, dotnet48 resets the version)
if [[ $DRY_RUN -eq 0 ]]; then
    _ensure_dxvk_config
    _install_runtime_patches
    # The full Windows installer needs these settings before setup.
    _apply_runtime_registry
fi
ok "windows version: win10"
ok "dll overrides + dxvk.conf"

if [[ $DRY_RUN -eq 1 ]]; then
    ok "dcomp.dll (CLIP STUDIO and Paint font cache, login/store panels)"
    ok "mfplat + winegstreamer (video export)"
    ok "CJK font: WenQuanYi Micro Hei (dry run)"
fi

# [5/7] install CSP

step "install CSP"

if [[ $DRY_RUN -eq 1 ]]; then
    ok "WebView2 Runtime (dry run)"
    ok "Clip Studio Paint (dry run)"
else
    if _webview2_ready; then
        ok "WebView2 Runtime (already installed)"
    else
        if [[ ! -s "$WEBVIEW2_INSTALLER" ]]; then
            download_progress "WebView2 Runtime" "$WEBVIEW2_URL" "$WEBVIEW2_INSTALLER"
        fi
        info "installing WebView2 (for login/store panels)."
        _webview_status=0
        env WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe=d" \
            timeout -k 10s 180s "$WINE_BIN" "$WEBVIEW2_INSTALLER" /silent /install \
            >> "$LOG_FILE" 2>&1 || _webview_status=$?
        _log "WebView2 installer exit: $_webview_status"
        if _webview2_ready; then
            ok "WebView2 Runtime"
        else
            warn "WebView2 Runtime not detected (installer exit $_webview_status). Login and the store may not work."
        fi
        "$WINESERVER_BIN" -k 2>/dev/null || true
    fi

    gap
    msg "${BOLD}press enter to launch the CSP installer.${RESET}"
    msg "${DIM}complete the installer as normal.${RESET}"
    gap
    printf '  %b│%b   ' "$TEAL" "$RESET" || true
    read -rp "press enter to continue..." </dev/tty
    info "CSP installer running, come back when done..."
    env WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe=d" \
        wine "$CSP_INSTALLER" >> "$LOG_FILE" 2>&1 &
    wait $! || die "CSP installer failed (exit $?)"
    [[ -f "$CSP_INSTALL_PATH" ]] || die "CSP not found after install, did you complete the installer?"

    ok "Clip Studio Paint"

    # Studio 5 targets Windows 10. Keep Paint and WebView2 on the separate
    # profiles they need on Wine 11.4. Custom installers have no known version.
    _studio_profile=win81
    case $CSP_VERSION in 504|512) _studio_profile=win10 ;; esac
    run "$WINE_BIN" regedit /S - <<REGEOF || die "could not apply application compatibility settings"
REGEDIT4

[HKEY_CURRENT_USER\Software\Wine\AppDefaults\msedgewebview2.exe]
"Version"="win7"

[HKEY_CURRENT_USER\Software\Wine\AppDefaults\CLIPStudioPaint.exe]
"Version"="win81"

[HKEY_CURRENT_USER\Software\Wine\AppDefaults\CLIPStudio.exe]
"Version"="$_studio_profile"
REGEOF
    ok "Wine profiles: CLIP STUDIO $_studio_profile, Paint win81, WebView2 win7"
fi

fi # end UPDATE_ONLY skip

# [6/7] desktop integration

_desktop_string() {
    local value=$1
    value=${value//\\/\\\\}
    value=${value//$'\n'/\\n}
    value=${value//$'\r'/\\r}
    value=${value//$'\t'/\\t}
    printf '%s' "$value"
}

_desktop_exec() {
    local value=$1
    # Generic xdg-open treats quotes as part of the executable name. Leave simple
    # paths unquoted; desktop environments need quoting for special characters.
    if [[ $1 =~ ^[[:alnum:]_./+-]+$ ]]; then
        printf '%s' "$1"
    else
        value=${value//\\/\\\\}
        value=${value//\"/\\\"}
        value=${value//\$/\\\$}
        value=${value//\`/\\\`}
        value=${value//%/%%}
        # Desktop entries unescape string values before parsing Exec quoting.
        # Gio checks the executable before expanding %%. Put a fixed executable
        # first when the real launcher name contains a literal percent sign.
        # nice -n 0 preserves priority and, unlike env, accepts '=' in a path.
        if [[ $1 == *%* ]]; then printf '/usr/bin/nice -n 0 '; fi
        printf '"%s"' "$(_desktop_string "$value")"
    fi
}

_write_thumbnailer_entry() {
    local entry=$1 legacy
    legacy=$(cat <<THUMBEOF
[Thumbnailer Entry]
TryExec=$THUMBNAILER_BIN
Exec="$THUMBNAILER_BIN" %i %o
MimeType=application/x-clip;
THUMBEOF
    )
    # Repair our previous template, but retain a user's custom thumbnailer.
    if [[ -s $entry ]] && ! cmp -s -- "$entry" - <<< "$legacy"; then return 0; fi
    _save_text "$entry" 644 <<THUMBEOF
[Thumbnailer Entry]
TryExec=$(_desktop_string "$THUMBNAILER_BIN")
Exec=$(_desktop_exec "$THUMBNAILER_BIN") %i %o
MimeType=application/x-clip;
THUMBEOF
}

# Generic xdg-mime can fall back to file(1), which ignores shared-mime-info.
_install_file_magic() {
    local rule="$LAUNCHER_DIR/clip.magic" link="$HOME/.magic"
    if [[ -e "$link.mgc" || -L "$link.mgc" || -e "$link" && ! -L "$link" ]] ||
       [[ -L "$link" && $(readlink "$link") != "$rule" ]]; then
        warn "existing ~/.magic or ~/.magic.mgc left untouched"
        return 0
    fi
    _save_text "$rule" 644 << 'MAGIC'
0 string CSFCHUNK Clip Studio Paint
!:mime application/x-clip
MAGIC
    if [[ ! -L "$link" ]]; then ln -sT -- "$rule" "$link"; fi
    if [[ $(printf 'CSFCHUNK\0\0' | file -b --mime-type - 2>/dev/null) == application/x-clip ]]; then
        ok ".clip detection via file(1)"
    else
        warn "file(1) did not pick up ~/.magic"
    fi
}

step "desktop integration"
info "creating app shortcuts and file previews."

if [[ $DRY_RUN -eq 1 ]]; then
    ok "launch scripts (dry run)"
    ok "desktop entries (dry run)"
    if [[ "${XDG_CURRENT_DESKTOP:-}" == *"KDE"* ]]; then
        ok "KDE window rules (dry run)"
    fi
    ok ".clip thumbnails + MIME type (dry run)"
    if (( FILE_MAGIC )); then ok "$HOME/.magic for file(1) if unused (dry run)"; fi
else

# Both entries use the same Wikimedia Commons icon. Keep valid local copies.
ICON_THEME_DIR="$HOME/.local/share/icons/hicolor/512x512/apps"
ICON_PAINT="$ICON_THEME_DIR/clipstudiopaint.png"
ICON_STUDIO="$ICON_THEME_DIR/clipstudio.png"
ICON_URL="https://upload.wikimedia.org/wikipedia/commons/1/14/Clipstudiopaint_app_logo.png"
[[ -d $ICON_THEME_DIR ]] || mkdir -p "$ICON_THEME_DIR"

_fetch_icons() {
    local -a icons=("$ICON_PAINT" "$ICON_STUDIO") formats
    local idx src='' dest tmp
    mapfile -t formats < <(file -b --mime-type -- "${icons[@]}" 2>/dev/null)
    for idx in "${!icons[@]}"; do
        if [[ ${formats[idx]:-} == image/png ]]; then src=${icons[idx]}; fi
    done
    for idx in "${!icons[@]}"; do
        dest=${icons[idx]}
        if [[ ${formats[idx]:-} == image/png ]]; then
            ok "icon: ${dest##*/} (cached)"
            continue
        fi
        tmp=$(mktemp "$dest.XXXXXX")
        if [[ -n $src ]]; then
            cp -- "$src" "$tmp"
        elif ! wget -q --timeout=30 --tries=3 -O "$tmp" "$ICON_URL" || [[ $(file -b --mime-type -- "$tmp") != image/png ]]; then
            rm -f -- "$tmp"
            warn "icon download failed"
            return
        fi
        chmod 644 "$tmp"
        mv -fT -- "$tmp" "$dest"
        src=$dest
        ok "icon: ${dest##*/}"
    done
}

_fetch_icons

_write_launchers
ok "launch scripts"

DESKTOP_FILE="$HOME/.local/share/applications/clipstudiopaint.desktop"
DESKTOP_STUDIO="$HOME/.local/share/applications/clipstudio.desktop"
[[ -d ${DESKTOP_FILE%/*} ]] || mkdir -p "${DESKTOP_FILE%/*}"

_save_text "$DESKTOP_FILE" 755 << EOF
[Desktop Entry]
Name=Clip Studio Paint
Exec=$(_desktop_exec "$LAUNCH_SCRIPT") %F
Terminal=false
Type=Application
Categories=Graphics;
MimeType=application/x-clip;
StartupWMClass=clipstudiopaint.exe
Icon=$(_desktop_string "$ICON_PAINT")
Actions=WineD3D;WineConfig;

[Desktop Action WineD3D]
Name=Launch Paint with WineD3D
Exec=$(_desktop_exec "$LAUNCH_SCRIPT") --wined3d

[Desktop Action WineConfig]
Name=Configure Wine for Paint
Exec=$(_desktop_exec "$LAUNCH_SCRIPT") --winecfg
EOF

_save_text "$DESKTOP_STUDIO" 755 << EOF
[Desktop Entry]
Name=CLIP STUDIO
Exec=$(_desktop_exec "$LAUNCHER_STUDIO")
Terminal=false
Type=Application
Categories=Graphics;
StartupWMClass=clipstudio.exe
Icon=$(_desktop_string "$ICON_STUDIO")
EOF

ok "desktop entries"

_desktop_cache_current() {
    [[ -s $1 && ! $DESKTOP_FILE -nt $1 && ! $DESKTOP_STUDIO -nt $1 &&
       ! $ICON_PAINT -nt $1 && ! $ICON_STUDIO -nt $1 ]]
}

if [[ "${XDG_CURRENT_DESKTOP:-}" == *"KDE"* ]]; then
    if [[ -d $HOME/Desktop ]]; then
        for entry in "$DESKTOP_FILE" "$DESKTOP_STUDIO"; do
            copy="$HOME/Desktop/${entry##*/}"
            if [[ ! -x $copy ]] || ! cmp -s -- "$entry" "$copy"; then
                install -m755 -- "$entry" "$copy" 2>/dev/null || warn "could not refresh $copy"
            fi
        done
    fi

    _kwinrc="${XDG_CONFIG_HOME:-$HOME/.config}/kwinrulesrc"
    _kwc="" _krc=""
    if command -v kwriteconfig6 >/dev/null 2>&1; then
        _kwc=kwriteconfig6; _krc=kreadconfig6
    elif command -v kwriteconfig5 >/dev/null 2>&1; then
        _kwc=kwriteconfig5; _krc=kreadconfig5
    fi

    if [[ -n "$_kwc" ]]; then
        _write_kwin_subwindow_rule() {
            local uuid="$1"
            $_kwc --file kwinrulesrc --group "$uuid" --key Description "CSPenguin: CSP subwindows on top"
            $_kwc --file kwinrulesrc --group "$uuid" --key below false
            $_kwc --file kwinrulesrc --group "$uuid" --key belowrule 3
            $_kwc --file kwinrulesrc --group "$uuid" --key above true
            $_kwc --file kwinrulesrc --group "$uuid" --key aboverule 3
            $_kwc --file kwinrulesrc --group "$uuid" --key fsplevel 3
            $_kwc --file kwinrulesrc --group "$uuid" --key fsplevelrule 2
            $_kwc --file kwinrulesrc --group "$uuid" --key hastransientparent true
            $_kwc --file kwinrulesrc --group "$uuid" --key hastransientparentmatch 1
            $_kwc --file kwinrulesrc --group "$uuid" --key skiptaskbar true
            $_kwc --file kwinrulesrc --group "$uuid" --key skiptaskbarrule 3
            $_kwc --file kwinrulesrc --group "$uuid" --key wmclass "clipstudiopaint.exe clipstudiopaint.exe"
            $_kwc --file kwinrulesrc --group "$uuid" --key wmclasscomplete true
            $_kwc --file kwinrulesrc --group "$uuid" --key wmclassmatch 1
        }

        _register_kwin_rule() {
            local uuid="$1" rules count
            rules=$($_krc --file kwinrulesrc --group General --key rules 2>/dev/null || true)
            count=$($_krc --file kwinrulesrc --group General --key count 2>/dev/null || echo 0)
            if [[ ",$rules," != *",$uuid,"* ]]; then
                local new_rules="${rules:+$rules,}$uuid"
                $_kwc --file kwinrulesrc --group General --key count "$((count + 1))"
                $_kwc --file kwinrulesrc --group General --key rules "$new_rules"
            fi
        }

        _reload_kwin() {
            qdbus org.kde.KWin /KWin reconfigure 2>/dev/null || \
                dbus-send --type=method_call --dest=org.kde.KWin /KWin org.kde.KWin.reconfigure 2>/dev/null || true
        }

        _csp_uuid=""
        _is_old_rule=0
        if grep -q "CSPenguin:" "$_kwinrc" 2>/dev/null; then
            _csp_uuid=$(awk -F'[][]' '/^\[/{grp=$2} grp ~ /^cspenguin-/ && /^Description=CSPenguin: CSP (below for popups|subwindows on top)$/{print grp; exit}' "$_kwinrc" 2>/dev/null || true)
            if [[ -n "$_csp_uuid" ]]; then
                _below_val=$($_krc --file kwinrulesrc --group "$_csp_uuid" --key below 2>/dev/null || true)
                [[ "$_below_val" == "true" ]] && _is_old_rule=1
            fi
        fi

        if [[ -n "$_csp_uuid" ]]; then
            _register_kwin_rule "$_csp_uuid"
            if [[ $_is_old_rule -eq 1 ]]; then
                warn "migrating old CSPenguin window rule..."
                _write_kwin_subwindow_rule "$_csp_uuid"
                _reload_kwin
                ok "KDE window rules (migrated)"
            else
                _wmclass=$($_krc --file kwinrulesrc --group "$_csp_uuid" --key wmclass 2>/dev/null || true)
                _wmclasscomplete=$($_krc --file kwinrulesrc --group "$_csp_uuid" --key wmclasscomplete 2>/dev/null || true)
                _above_val=$($_krc --file kwinrulesrc --group "$_csp_uuid" --key above 2>/dev/null || true)

                if [[ "$_wmclass" != "clipstudiopaint.exe clipstudiopaint.exe" ]] || \
                   [[ "$_wmclasscomplete" != "true" ]] || \
                   [[ "$_above_val" != "true" ]]; then
                    _write_kwin_subwindow_rule "$_csp_uuid"
                    _reload_kwin
                    ok "KDE window rules (updated)"
                else
                    ok "KDE window rules (already set)"
                fi
            fi
        else
            _uuid_above="cspenguin-$(uuidgen 2>/dev/null || echo above-rule)"
            _write_kwin_subwindow_rule "$_uuid_above"
            _register_kwin_rule "$_uuid_above"
            _reload_kwin
            ok "KDE window rules"
        fi
    else
        warn "kwriteconfig not found, set window rules manually"
    fi
    # Only rebuild the current KDE version's menu if its cache is missing or stale.
    for version in 6 5; do
        command -v "kbuildsycoca$version" >/dev/null || continue
        current=0
        for db in "${XDG_CACHE_HOME:-$HOME/.cache}/ksycoca${version}_"*; do
            if _desktop_cache_current "$db"; then current=1; break; fi
        done
        (( current )) || "kbuildsycoca$version" 2>/dev/null || true
        break
    done
fi

db="${DESKTOP_FILE%/*}/mimeinfo.cache"
if ! _desktop_cache_current "$db" || ! grep -Eq '^application/x-clip=([^;]+;)*clipstudiopaint\.desktop;' "$db"; then
    update-desktop-database "${db%/*}" 2>/dev/null || true
fi
db="$HOME/.local/share/icons/hicolor/icon-theme.cache"
if [[ ! -s $db || $ICON_PAINT -nt $db || $ICON_STUDIO -nt $db ]] || ! LC_ALL=C grep -aFq clipstudiopaint "$db"; then
    gtk-update-icon-cache -f -t "${db%/*}" 2>/dev/null || true
fi

# Avoid silently reusing the old, unversioned helper cached by curl installs.
fetch_asset "patches/thumbnailer/clip-thumbnailer" THUMBNAILER_SRC "-$ASSET_REV"
THUMBNAILER_BIN="$HOME/.local/bin/clip-thumbnailer"

if [[ ! -x "$THUMBNAILER_BIN" ]] || ! cmp -s "$THUMBNAILER_SRC" "$THUMBNAILER_BIN"; then
    install -Dm755 "$THUMBNAILER_SRC" "$THUMBNAILER_BIN"
fi

# A previous install can have a working binary but no MIME or thumbnailer entry.
_MIME_DIR="$HOME/.local/share/mime"
[[ -d $_MIME_DIR/packages ]] || mkdir -p "$_MIME_DIR/packages"
if [[ ! -s "$_MIME_DIR/packages/clip.xml" ]]; then
    cat > "$_MIME_DIR/packages/clip.xml" << 'MIMEEOF'
<?xml version="1.0" encoding="UTF-8"?>
<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
  <mime-type type="application/x-clip">
    <comment>Clip Studio Paint file</comment>
    <glob pattern="*.clip"/>
  </mime-type>
</mime-info>
MIMEEOF
fi
if [[ ! -s "$_MIME_DIR/mime.cache" || "$_MIME_DIR/packages/clip.xml" -nt "$_MIME_DIR/mime.cache" ]] ||
   ! LC_ALL=C grep -aFq application/x-clip "$_MIME_DIR/mime.cache"; then
    update-mime-database "$_MIME_DIR" 2>/dev/null || warn "could not refresh the MIME database"
fi

_THUMB_DIR="$HOME/.local/share/thumbnailers"
[[ -d $_THUMB_DIR ]] || mkdir -p "$_THUMB_DIR"
_write_thumbnailer_entry "$_THUMB_DIR/clip.thumbnailer"
ok ".clip thumbnails + MIME type"
if (( FILE_MAGIC )); then _install_file_magic; fi

fi

# [7/7] finishing up

step "finishing up"

if pgrep -fi huion >/dev/null 2>&1; then
    warn "Huion proprietary driver detected"
    info "this can block pen pressure in CSP under Wine"
    info "try uninstalling the Huion driver if pressure"
    info "doesn't work, your kernel likely supports it"
    gap
fi

info "pre-warming the wineserver at login"
info "keeps Wine ready and caches Paint and brush data once per login."
gap
if (( DRY_RUN )); then
    _prewarm=y
elif [[ $UPDATE_ONLY -eq 1 ]] && systemctl --user is-enabled csp-wineserver.service &>/dev/null; then
    _prewarm="y"
    info "updating existing wineserver service"
elif (( UPDATE_ONLY )); then
    _prewarm=n
else
    printf '  %b│%b   ' "$TEAL" "$RESET" || true
    read -rp "enable wineserver pre-warm? [Y/n] " _prewarm </dev/tty
fi
if (( ! DRY_RUN )); then
    if [[ ${_prewarm,,} != n ]]; then _write_prewarm_service; fi
    # On updates import overrides only after all file generation succeeded.
    if (( UPDATE_ONLY )); then _apply_runtime_registry; fi
    _committed=1
fi
if [[ "${_prewarm,,}" != "n" ]]; then
    if [[ $DRY_RUN -eq 1 ]]; then
        ok "wineserver service (dry run)"
    else
        # Avoid reloading all user units if the enabled service is current.
        # A failed previous reload or a changed drop-in still needs attention.
        if (( UPDATE_ONLY )) && [[ $(systemctl --user show csp-wineserver.service -p NeedDaemonReload --value 2>/dev/null) == no ]] &&
           systemctl --user start csp-wineserver.service 2>/dev/null; then
            ok "wineserver service already enabled"
        elif systemctl --user daemon-reload 2>/dev/null && systemctl --user enable --now csp-wineserver.service 2>/dev/null; then
            ok "wineserver service enabled"
        else
            warn "could not enable wineserver service"
        fi
    fi
else
    ok "wineserver pre-warm skipped"
fi

_started_prefix=0
if (( DRY_RUN )); then
    ok "dry run complete; no changes made"
    exit 0
fi

_divider=$(printf '━%.0s' $(seq 1 46))
echo ""
echo -e "  ${TEAL}${_divider}${RESET}"
echo ""
echo -e "  ${AMBER}+${RESET} ${AMBER}${BOLD}all done!${RESET}"
echo ""
echo -e "  find ${BOLD}Clip Studio Paint${RESET} in your"
echo -e "  app menu, or launch via terminal:"
echo -e "  ${DIM}$LAUNCH_SCRIPT${RESET}"
echo ""
echo -e "  ${AMBER}tips${RESET}"
echo -e "    ${DIM}pen pressure${RESET}  Preferences > Tablet > Wintab; check visibility with bash debug.sh --tablet"
echo -e "    ${DIM}hidpi${RESET}         Configure Wine for Paint > Graphics > DPI"
echo -e "    ${DIM}brush lag${RESET}     switch the Tool Group dock to Brush Size while drawing"
echo -e "    ${DIM}thumbnails${RESET}    enable in file manager preview settings"
echo -e "                   (Dolphin: Configure Dolphin > Interface > Previews"
echo -e "                    > tick \"Clip Studio Paint File\", then restart Dolphin)"
echo ""
echo -e "  ${DIM}something not working? open an issue at${RESET}"
echo -e "  ${DIM}https://github.com/$REPO/issues${RESET}"
echo ""
echo -e "  ${DIM}installer by https://eninabox.art${RESET}"
echo ""
echo -e "  ${TEAL}${_divider}${RESET}"
echo ""
