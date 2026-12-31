#!/usr/bin/env bash
# Offline tablet diagnostics: only the xinput stub and awk are on the query path.
set -Eeuo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/csp-tablet.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
trap 'echo "Failed at line $LINENO" >&2; cat "$tmp/out" "$tmp/calls" >&2' ERR
mkdir "$tmp/bin"
ln -s "$(command -v awk)" "$tmp/bin/awk"
# Also catch the grep/head launcher lookup from the standard report.
for tool in wine wineserver winetricks sudo systemctl grep head; do
    cat > "$tmp/bin/$tool" <<'EOF'
#!/bin/bash
echo "${0##*/} $*" >> "$CALLS"
exit 1
EOF
    chmod +x "$tmp/bin/$tool"
done

run_debug() {
    local expected=$1
    shift
    : > "$tmp/calls"
    env -i PATH="$tmp/bin" HOME="$tmp/home" TMPDIR="$tmp" CALLS="$tmp/calls" "$@" > "$tmp/out" 2>&1
    [[ $(<"$tmp/calls") == "$expected" && ! -e $tmp/home ]]
}

run() {
    run_debug "$@" "$BASH" "$root/debug.sh" --tablet
    grep -Fqx '[tablet]' "$tmp/out"
    grep -Fq 'cannot confirm Wintab' "$tmp/out"
    grep -Fq 'physical pen' "$tmp/out"
    if grep -Fq '[system]' "$tmp/out"; then return 1; fi
}

run '' DISPLAY=:99
grep -Fq 'xinput not found' "$tmp/out"
cat > "$tmp/bin/xinput" <<'EOF'
#!/bin/bash
echo "xinput $*" >> "$CALLS"
[[ $# == 2 && $1 == list && $2 == --long && $LC_ALL == C ]] || exit 1
case $SCENE in
    x11)
        echo '⎡ Virtual core pointer                   id=2   [master pointer (3)]
⎜   ↳ Wacom Intuos Pen pad               id=9   [slave  pointer (2)]
⎜   ↳ Wacom Intuos Pen stylus            id=10  [slave  pointer (2)]
          Label: Abs X
          Label: Abs Y
⎜   ↳ Wacom Intuos Pen eraser            id=11  [slave  pointer (2)]
          Label: Abs Pressure
⎜   ↳ HUION Tablet Pen                   id=12  [slave  pointer (2)]
          Label: Abs Pressure
          Label: Abs Tilt X
⎣ Virtual core keyboard                  id=3   [master keyboard (2)]' ;;
    bamboo)
        echo 'Wacom Bamboo Pen and touch Pen stylus  id=20  [slave  pointer (2)]
          Label: Abs X
Wacom Bamboo Pen and touch Pen eraser          id=21  [slave  pointer (2)]
          Label: Abs Pressure
Wacom Bamboo Pen and touch Finger touch        id=22  [slave  pointer (2)]
          Label: Abs Pressure
Wacom Intuos Pen and touch S Pen               id=23  [slave  pointer (2)]
          Label: Abs Pressure' ;;
    wayland|warning)
        if [[ $SCENE == warning ]]; then
            echo 'WARNING: running xinput against an Xwayland server. See the xinput man page for details.' >&2
        fi
        echo '    ↳ xwayland-tablet stylus:14   id=15  [slave  pointer (2)]
          Label: Abs Pressure
    ↳ xwayland-tablet stylus:16          id=16  [slave  pointer (2)]
          Label: Abs X
    ↳ xwayland-tablet eraser:16          id=17  [slave  pointer (2)]
          Label: Abs Pressure
    ↳ xwayland-touch:16                  id=18  [slave  pointer (2)]
          Label: Abs Pressure' ;;
    other)
        echo '    ↳ Open Virtual Device        id=5   [slave  pointer (2)]
    ↳ Wacom Tablet Finger touch          id=6   [slave  pointer (2)]
          Label: Abs Pressure
    ↳ Wacom Bamboo Pen and touch         id=7   [slave  pointer (2)]
    ↳ Wacom Tablet                       id=8   [slave  pointer (2)]
          Label: Abs Pressure
          Class originated from: 8. Type: XITouchClass
    ↳ Tablet Pen Buttons                 id=9   [slave  keyboard (3)]' ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$tmp/bin/xinput"
run '' WAYLAND_DISPLAY=wayland-1
grep -Fq 'DISPLAY is not set; cannot query XInput on XWayland' "$tmp/out"
query='xinput list --long'
run "$query" DISPLAY=:99 SCENE=failed
grep -Fq 'cannot query XInput on X11' "$tmp/out"
echo 'ok: missing xinput, absent DISPLAY and inaccessible X server'

run "$query" DISPLAY=:99 SCENE=x11
grep -Fq 'XInput available on X11' "$tmp/out"
[[ $(grep -c 'Stylus candidate' "$tmp/out") == 2 ]]
grep -Fq 'id=10): no labeled pressure axis' "$tmp/out"
grep -Fq 'id=12): pressure axis visible (Abs Pressure)' "$tmp/out"
run "$query" DISPLAY=:99 SCENE=bamboo
[[ $(grep -c 'Stylus candidate' "$tmp/out") == 2 ]]
grep -Fq 'id=20): no labeled pressure axis' "$tmp/out"
grep -Fq 'id=23): pressure axis visible' "$tmp/out"
run "$query" DISPLAY=:99 SCENE=other
grep -Fq 'No stylus candidate visible' "$tmp/out"
echo 'ok: X11 reports pressure per stylus and ignores unrelated devices'

run "$query" DISPLAY=:99 WAYLAND_DISPLAY=wayland-1 SCENE=wayland
grep -Fq 'XInput available on XWayland' "$tmp/out"
grep -Fq 'native Wayland input is not checked' "$tmp/out"
[[ $(grep -c 'Stylus candidate' "$tmp/out") == 2 ]]
grep -Fq 'id=15): pressure axis visible' "$tmp/out"
grep -Fq 'id=16): no labeled pressure axis' "$tmp/out"
tablet=$(<"$tmp/out")
run "$query" DISPLAY=:99 SCENE=warning
[[ $(<"$tmp/out") == "$tablet" ]]
echo 'ok: XWayland visibility, Wintab limits and physical pen check'

# Exercise only the standard report's tablet section, without its Wine and desktop probes.
# Expand TMPDIR inside the generated script.
# shellcheck disable=SC2016
sed -n '
    1,/^WINEPREFIX=/p
    /^indent() {$/,/^}$/p
    /^echo "\[tablet drivers\]"$/,/^echo ""$/ {
        s@/proc/bus/input/devices@"$TMPDIR/devices"@
        p
    }
' "$root/debug.sh" > "$tmp/report.sh"
ln -sf "$(command -v grep)" "$tmp/bin/grep"
echo 'N: Name="Wacom Bamboo Pen"' > "$tmp/devices"
printf '%s\n' '#!/bin/bash' 'echo "wacom 123 0"' > "$tmp/bin/lsmod"
cat > "$tmp/bin/dpkg" <<'EOF'
#!/bin/bash
echo "ii  $2  1.0"
EOF
chmod +x "$tmp/bin/"{lsmod,dpkg}
run_debug "$query" DISPLAY=:99 XDG_SESSION_TYPE=wayland SCENE=wayland "$BASH" "$tmp/report.sh"
grep -Fqx '[tablet drivers]' "$tmp/out"
grep -Fq 'wacom 123 0' "$tmp/out"
grep -Fq 'N: Name="Wacom Bamboo Pen"' "$tmp/out"
grep -Fq 'libwacom2: installed' "$tmp/out"
[[ $(<"$tmp/out") == *"$tablet"* ]]
echo 'ok: standard report keeps kernel and package checks and runs the same XInput query once'
