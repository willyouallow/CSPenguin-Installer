#!/usr/bin/env bash
# uninstall script!
set -euo pipefail

WINEPREFIX="${WINEPREFIX:-$HOME/.wine-csp}"
LAUNCHER_DIR="$HOME/.local/share/cspenguin"
DOWNLOAD_CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/csp-install"
WINE_SHORTCUTS="$HOME/.local/share/applications/wine/Programs/CLIP STUDIO"

DESKTOP_FILE="$HOME/.local/share/applications/clipstudiopaint.desktop"
DESKTOP_STUDIO="$HOME/.local/share/applications/clipstudio.desktop"
DESKTOP_SHORTCUT="$HOME/Desktop/clipstudiopaint.desktop"
DESKTOP_SHORTCUT_STUDIO="$HOME/Desktop/clipstudio.desktop"

THUMBNAILER_BIN="$HOME/.local/bin/clip-thumbnailer"
THUMBNAILER_ENTRY="$HOME/.local/share/thumbnailers/clip.thumbnailer"
MIME_FILE="$HOME/.local/share/mime/packages/clip.xml"

owns_magic_link() {
    [[ -L "$HOME/.magic" && $(readlink "$HOME/.magic") == "$LAUNCHER_DIR/clip.magic" ]]
}

ok()    { echo "  + $1"; }
warn()  { echo "  ! $1"; }

# Refuse before stopping services or removing anything. realpath -ms keeps a
# link inside a managed tree visible even when its target lives elsewhere.
protect_prefix() {
    local root prefix mode
    for mode in -ms -m; do
        root=$(realpath "$mode" -- "$1")
        prefix=$(realpath "$mode" -- "$2")
        if [[ $prefix == "$root" || $prefix == "$root/"* ]]; then
            warn "Unsafe WINEPREFIX inside $1: $2. Move the prefix outside CSPenguin's managed directories first."
            exit 1
        fi
    done
    if [[ -d $1 ]]; then
        local nested
        nested=$(find -H "$1" -name drive_c -print -quit)
        if [[ -n $nested ]]; then
            warn "Unsafe WINEPREFIX inside $1: ${nested%/*}. Move the prefix outside CSPenguin's managed directories first."
            exit 1
        fi
    fi
}

remove_file() {
    local path="$1" label="${2:-$1}"
    if [[ -f "$path" ]]; then
        if rm -f -- "$path"; then ok "$label removed"; else warn "could not remove $label"; fi
    fi
}

remove_dir() {
    local path="$1" label="${2:-$1}"
    if [[ -d "$path" ]]; then
        if rm -rf -- "$path"; then ok "$label removed"; else warn "could not remove $label"; fi
    fi
}

echo ""
echo "  This will remove:"
if [[ "$WINEPREFIX" == "$HOME/.wine-csp" && ! -L "$WINEPREFIX" ]]; then
    echo "  - Wine prefix (including settings and materials): $WINEPREFIX"
else
    warn "Keeping custom or linked Wine prefix: $WINEPREFIX"
fi
echo "  - Launcher + bundled Wine: $LAUNCHER_DIR"
echo "  - Desktop entries"
echo "  - Thumbnailer: $THUMBNAILER_BIN"
echo "  - MIME type, thumbnailer entry"
if owns_magic_link; then echo "  - CSPenguin ~/.magic link"; fi
echo "  - Wineserver service and any legacy CSPenguin esync settings"
echo "  - KDE window rules (if any)"
echo ""
if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
    read -rp "  Are you sure? [y/N] " confirm
else
    read -rp "  Are you sure? [y/N] " confirm </dev/tty
fi
[[ "${confirm,,}" == "y" ]] || { echo "  Aborted."; exit 0; }

for dir in "$LAUNCHER_DIR" "$WINEPREFIX"; do
    [[ -d $dir ]] || continue
    exec {fd}<"$dir"
    flock -n -x "$fd" || { warn "Another CSPenguin operation is using $dir"; exit 1; }
done
for dir in "$LAUNCHER_DIR" "$DOWNLOAD_CACHE" "$WINE_SHORTCUTS"; do
    protect_prefix "$dir" "$WINEPREFIX"
done

echo ""

# Stop the service before removing its executable and prefix.
if [[ -f "$HOME/.config/systemd/user/csp-wineserver.service" ]]; then
    if systemctl --user disable --now csp-wineserver.service 2>/dev/null; then
        ok "wineserver service disabled"
    else
        warn "could not disable wineserver service"
    fi
    remove_file "$HOME/.config/systemd/user/csp-wineserver.service" "wineserver service file"
    systemctl --user daemon-reload 2>/dev/null || true
fi

if [[ "$WINEPREFIX" == "$HOME/.wine-csp" && ! -L "$WINEPREFIX" ]]; then
    remove_dir "$WINEPREFIX" "wineprefix"
fi

# desktop entries
remove_file "$DESKTOP_FILE" "desktop entry (clipstudiopaint)"
remove_file "$DESKTOP_STUDIO" "desktop entry (clipstudio)"
remove_file "$DESKTOP_SHORTCUT" "desktop shortcut (clipstudiopaint)"
remove_file "$DESKTOP_SHORTCUT_STUDIO" "desktop shortcut (clipstudio)"

# winemenubuilder leftovers
rm -f "$HOME/Desktop/CLIP STUDIO.desktop" 2>/dev/null
rm -rf -- "$WINE_SHORTCUTS" 2>/dev/null

# launcher dir (includes bundled wine, dcomp.dll, launch scripts)
if owns_magic_link; then rm -- "$HOME/.magic"; fi
remove_dir "$LAUNCHER_DIR" "launcher + bundled wine"

# download cache
remove_dir "$DOWNLOAD_CACHE" "download cache"

# thumbnailer
remove_file "$THUMBNAILER_BIN" "clip-thumbnailer"
remove_file "$THUMBNAILER_ENTRY" "thumbnailer entry"

# mime type
if [[ -f "$MIME_FILE" ]]; then
    remove_file "$MIME_FILE" "MIME type"
    update-mime-database "$HOME/.local/share/mime" 2>/dev/null || true
fi

# Only remove unmodified limits written by older CSPenguin releases.
_user_limits="$HOME/.config/systemd/user.conf.d/cspenguin-limits.conf"
if [[ -f $_user_limits && ! -L $_user_limits && $(<"$_user_limits") == $'[Manager]\nDefaultLimitNOFILE=524288' ]]; then
    remove_file "$_user_limits" "esync systemd config"
fi
_limits=/etc/security/limits.d/cspenguin.conf
_user=$(id -un)
_legacy="# CSPenguin-Installer : esync file descriptor limit
$_user soft nofile 524288
$_user hard nofile 524288"
if [[ -f $_limits && ! -L $_limits && -r $_limits && $(<"$_limits") == "$_legacy" ]]; then
    if sudo rm -f "$_limits" 2>/dev/null; then
        ok "esync limits.d config removed"
    else
        warn "could not remove /etc/security/limits.d/cspenguin.conf (needs root)"
    fi
fi

# KConfig sorts keys, so Description need not follow the group header.
# Resolve our IDs before rewriting [General], which may precede the rules.
remove_kwin_rules() (
    local rc="${XDG_CONFIG_HOME:-$HOME/.config}/kwinrulesrc" tmp backup
    [[ -f "$rc" && ! -L "$rc" ]] && grep -q '^\[cspenguin-' "$rc" || return 0
    tmp=$(mktemp "$rc.tmp.XXXXXX")
    trap 'rm -f -- "$tmp"' EXIT
    awk '
        FNR == 1 { group = "" }
        /^\[/ { group = substr($0, 2, length($0)-2) }
        NR == FNR {
            if (group ~ /^cspenguin-/ && /^Description=CSPenguin: (CSP subwindows on top|CSP below for popups|Hide Wine ghost windows)$/)
                owned[group] = 1
            if (group == "General" && /^rules=/) n = split(substr($0, 7), ids, ",")
            next
        }
        FNR == 1 {
            for (i=1; i<=n; i++) {
                if (ids[i] in owned) { removed++; continue }
                if (ids[i] != "") { kept = kept (count ? "," : "") ids[i]; count++ }
            }
        }
        group in owned { next }
        group == "General" && removed && /^rules=/ { print "rules=" kept; next }
        group == "General" && removed && /^count=/ { print "count=" (count+0); next }
        { print }
    ' "$rc" "$rc" > "$tmp"
    if cmp -s "$rc" "$tmp"; then return 0; fi
    backup=$(mktemp "$rc.cspenguin-backup.XXXXXX")
    cp -p -- "$rc" "$backup"
    chmod --reference="$rc" "$tmp"
    mv -- "$tmp" "$rc"
    qdbus org.kde.KWin /KWin reconfigure 2>/dev/null || \
        dbus-send --type=method_call --dest=org.kde.KWin /KWin org.kde.KWin.reconfigure 2>/dev/null || true
    ok "CSPenguin window rules removed (backup: $backup)"
)
remove_kwin_rules

update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
kbuildsycoca6 2>/dev/null || kbuildsycoca5 2>/dev/null || true

echo ""
echo "  done."
