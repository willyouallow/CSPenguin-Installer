#!/usr/bin/env bash
# Exercise both modes without starting Wine, contacting GitHub or using a real prefix.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/paint-ui.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp/test home" PATH="$tmp/bin:/usr/bin:/bin" XDG_CACHE_HOME="$tmp/cache"
export WINEPREFIX="$HOME/.wine-csp"
launcher="$HOME/.local/share/cspenguin"
wine="$launcher/wine-11.4"
server="$wine/bin/wineserver"
client="$wine/lib/wine/x86_64-unix/win32u.so"
paint="$WINEPREFIX/drive_c/Program Files/CELSYS/CLIP STUDIO 1.5/CLIP STUDIO PAINT/CLIPStudioPaint.exe"
mkdir -p "$tmp/bin" "$wine/bin" "$wine/lib/wine/"x86_64-{windows,unix} "${paint%/*}"
touch "$paint"
echo 'wine-11.4' > "$launcher/csp-launch.sh"
for file in "$wine/bin/"{wine,winepath} "$wine/lib/wine/"{x86_64-unix/{ntdll,winex11}.so,x86_64-windows/{kernel32.dll,winepath.exe}}; do
    install -m755 /usr/bin/false "$file"
done
cat > "$tmp/bin/getconf" <<'EOF'
#!/bin/sh
echo "glibc ${TEST_LIBC:-2.38}"
EOF
cat > "$tmp/bin/mv" <<'EOF'
#!/bin/bash
if [[ ${FAIL_RENAME:-} == "${!#}" ]]; then exit 1; fi
exec /usr/bin/mv "$@"
EOF
chmod +x "$tmp/bin/"*
ln -s /usr/bin/false "$tmp/bin/wget"
printf 'stock server' > "$server"
printf 'stock client' > "$client"
chmod +x "$server" "$client"
sha() { sha256sum < "$1" | cut -d' ' -f1; }
server_hash=$(sha "$server")
client_hash=$(sha "$client")
sed -e "s/64489e62e6faf2e88daedc3d427c001ec59be10a9fd60191db20370636374c82/$server_hash/" \
    -e "s/482238c175dfd1b4734ecea41273c4689f3a6b6fdd8e707176c29346801a0db2/$client_hash/" \
    install.sh > "$tmp/install.sh"
ln -s "$PWD/patches" "$tmp/patches"
run() { bash "$tmp/install.sh" "$@" > "$tmp/log" 2>&1; }
stock() { [[ $(sha "$server") == "$server_hash" && $(sha "$client") == "$client_hash" ]]; }
patched() {
    cmp patches/paint-ui/wineserver "$server"
    cmp patches/paint-ui/win32u.so "$client"
    [[ -x $server && -x $client && $(sha "$server.csp-stock") == "$server_hash" && $(sha "$client.csp-stock") == "$client_hash" ]]
}
run --paint-ui --dry-run
[[ ! -e $XDG_CACHE_HOME && ! -e $server.csp-stock ]]
if run --paint-ui --restore-ui || run --update --paint-ui || TEST_LIBC=2.37 run --paint-ui; then exit 1; fi
echo custom > "$client"
if run --paint-ui; then exit 1; fi
[[ $(<"$client") == custom && ! -e $server.csp-stock ]]
printf 'stock client' > "$client"
stock
echo 'ok: dry run, mutually exclusive modes, older libc and custom Wine'
if FAIL_RENAME="$client" run --paint-ui; then exit 1; fi
stock
run --paint-ui
patched
run --paint-ui
patched
echo invalid > "$client.csp-stock"
if run --restore-ui; then exit 1; fi
cmp patches/paint-ui/wineserver "$server"
printf 'stock client' > "$client.csp-stock"
TEST_LIBC=2.37 run --restore-ui
run --restore-ui
stock
echo 'ok: atomic replacement, rollback, repeated install and verified restore'
cache="$XDG_CACHE_HOME/csp-install/patches/paint-ui"
rev=$(sed -n 's/^ASSET_REV=//p' install.sh)
mkdir -p "$cache"
cp patches/paint-ui/wineserver "$cache/wineserver-$rev"
echo bad > "$cache/win32u.so-$rev"
if bash -s -- --paint-ui < "$tmp/install.sh" > "$tmp/log" 2>&1; then exit 1; fi
grep -q 'checksum mismatch' "$tmp/log"
stock
cp patches/paint-ui/win32u.so "$cache/win32u.so-$rev"
bash -s -- --paint-ui < "$tmp/install.sh" > "$tmp/log" 2>&1
patched
[[ -z $(find "$wine" -name '.paint-ui.*' -print -quit) ]]
echo 'ok: standalone UI mode rejects corrupt cache entries and accepts verified assets'
