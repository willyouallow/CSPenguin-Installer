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
if [[ ${LEGACY_MV:-} == 1 && $1 == --help ]]; then exit 0; fi
if [[ ${FAIL_RENAME:-} == "${!#}" ]]; then exit 1; fi
if [[ ${EDIT_BEFORE:-} == "${!#}" && ! -e $SENT ]]; then
    touch "$SENT"
    printf custom > "$EDIT_BEFORE.new"
    /usr/bin/mv -T -- "$EDIT_BEFORE.new" "$EDIT_BEFORE"
fi
/usr/bin/mv "$@" || exit 1
if [[ ${EDIT_AFTER:-} == "${!#}" && ! -e $SENT ]]; then
    touch "$SENT"
    printf custom > "$EDIT_TARGET.new"
    /usr/bin/mv -T -- "$EDIT_TARGET.new" "$EDIT_TARGET"
fi
if [[ ${INTERRUPT_AFTER:-} == "${!#}" && ! -e $SENT ]]; then
    touch "$SENT"
    kill -s "$SIGNAL" "$PPID"
fi
EOF
chmod +x "$tmp/bin/"*
ln -s /usr/bin/false "$tmp/bin/wget"
ln -s /usr/bin/false "$tmp/bin/curl"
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
[[ ! $server -ef $server.csp-stock ]]
interrupt() {
    local sig=$1 dest=$2 flag=$3 before
    before=$(stat -c '%i:%a' "$server" "$client")
    rm -f -- "$tmp/sent"
    if SIGNAL=$sig INTERRUPT_AFTER=$dest SENT="$tmp/sent" run "$flag"; then exit 1; fi
    [[ -e $tmp/sent && -z $(find "$wine" \( -name '.paint-ui.*' -o -name '.csp-update.*' \) -print -quit) ]]
    [[ $(stat -c '%i:%a' "$server" "$client") == "$before" ]]
}
for file in "$server" "$client"; do
    interrupt TERM "$file" --paint-ui
    stock
done
LEGACY_MV=1 interrupt HUP "$client" --paint-ui
stock
run --paint-ui
patched
for file in "$server" "$client"; do
    interrupt HUP "$file" --restore-ui
    patched
done
echo 'ok: interrupted UI install and restore keep both original inodes and separate backups'
if EDIT_AFTER=$server EDIT_TARGET=$client SENT="$tmp/edited" run --restore-ui; then exit 1; fi
grep -q 'Wine file changed' "$tmp/log"
[[ $(<"$client") == custom && $(sha "$client.csp-stock") == "$client_hash" ]]
cmp patches/paint-ui/wineserver "$server"
rm "$client"
run --restore-ui
stock
echo 'ok: an intervening edit survives a failed restore while the server rolls back'
if EDIT_AFTER=$server EDIT_TARGET=$client.csp-stock SENT="$tmp/backup-edit" run --paint-ui; then exit 1; fi
grep -q 'Invalid original Wine backup' "$tmp/log"
stock
[[ $(<"$client.csp-stock") == custom ]]
cp -p -- "$client" "$client.csp-stock"
run --paint-ui
patched
if EDIT_AFTER=$server EDIT_TARGET=$server SENT="$tmp/server-edit" FAIL_RENAME=$client run --restore-ui; then exit 1; fi
grep -q 'File changed after publication' "$tmp/log"
[[ $(<"$server") == custom ]]
saved=("$wine"/bin/.csp-update.*/old)
[[ ${#saved[@]} == 1 ]]
cmp patches/paint-ui/wineserver "${saved[0]}"
mv -T -- "${saved[0]}" "$server"
rm -r -- "${saved[0]%/*}"
patched
echo 'ok: detects a changed backup and preserves a later edit plus the original on rollback'
rm "$client"
if EDIT_AFTER=$server EDIT_TARGET=$client.csp-stock SENT="$tmp/lost-backup" run --restore-ui; then exit 1; fi
grep -q 'Backup changed; original Wine component saved' "$tmp/log"
saved=("${client%/*}"/.csp-update.*/incoming)
[[ ${#saved[@]} == 1 && $(sha "${saved[0]}") == "$client_hash" && ! -e $client && $(<"$client.csp-stock") == custom ]]
mv -T -- "${saved[0]}" "$client.csp-stock"
rm -r -- "${saved[0]%/*}"
if EDIT_BEFORE=$client SENT="$tmp/new-file" run --restore-ui; then exit 1; fi
[[ $(<"$client") == custom ]]
cmp patches/paint-ui/wineserver "$server"
rm "$client"
run --restore-ui
stock
if [[ $(LC_ALL=C mv --help) == *--exchange* ]]; then
    if EDIT_BEFORE=$client SENT="$tmp/replaced-file" run --paint-ui; then exit 1; fi
    grep -q 'Wine file changed' "$tmp/log"
    [[ $(<"$client") == custom && $(sha "$server") == "$server_hash" ]]
    rm "$client"
    run --restore-ui
    stock
fi
run --paint-ui
patched
echo 'ok: a lost backup remains recoverable and a concurrent replacement survives rename'
echo invalid > "$client.csp-stock"
if run --restore-ui; then exit 1; fi
cmp patches/paint-ui/wineserver "$server"
printf 'stock client' > "$client.csp-stock"
TEST_LIBC=2.37 run --restore-ui
run --restore-ui
stock
for damage in missing empty; do
    run --paint-ui
    if [[ $damage == missing ]]; then rm "$client" "$server"; else : > "$client"; : > "$server"; fi
    if run --update -n || run --paint-ui; then exit 1; fi
    run --restore-ui -n
    [[ ! -s $client && ! -s $server ]]
    if FAIL_RENAME="$client" run --restore-ui; then exit 1; fi
    if [[ $damage == missing ]]; then [[ ! -e $server ]]; else [[ -f $server && ! -s $server ]]; fi
    run --restore-ui
    stock
    [[ ! $server -ef $server.csp-stock && ! $client -ef $client.csp-stock ]]
done
rm "$client" "$server.csp-stock"
printf custom > "$server"
reject_custom() {
    if run --update -n; then exit 1; fi
    grep -Fq "Custom or damaged $1." "$tmp/log"
    if run --update-wine; then exit 1; fi
    grep -Fq "Custom or damaged $1." "$tmp/log"
    if run --restore-ui; then exit 1; fi
    grep -Fq "Refusing to overwrite a custom Wine file: $1" "$tmp/log"
}
reject_custom "$server"
[[ $(<"$server") == custom && ! -e $client ]]
printf 'stock server' > "$server.csp-stock"
rm "$server"
run --restore-ui
stock
printf 'truncated' > "$client"
rm "$server" "$client.csp-stock"
reject_custom "$client"
mv "$wine/lib" "$wine/lib64"
reject_custom "$wine/lib64/wine/x86_64-unix/win32u.so"
mv "$wine/lib64" "$wine/lib"
[[ $(<"$client") == truncated && ! -e $server ]]
rm "$client"
echo invalid > "$client.csp-stock"
if run --restore-ui; then exit 1; fi
[[ ! -e $client ]]
printf 'stock client' > "$client.csp-stock"
run --restore-ui
stock
mv "$wine/lib" "$wine/lib64"
run --paint-ui
cmp patches/paint-ui/win32u.so "$wine/lib64/wine/x86_64-unix/win32u.so"
run --restore-ui
mv "$wine/lib64" "$wine/lib"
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

sys32="$WINEPREFIX/drive_c/windows/system32"
dir=${paint%/*}
local_dxgi="$dir/dxgi.dll"
mkdir -p "$sys32"
printf dxgi > "$sys32/dxgi.dll"
printf d3d11 > "$sys32/d3d11.dll"
dxgi_hash=$(sha "$sys32/dxgi.dll")
d3d_hash=$(sha "$sys32/d3d11.dll")
sed -e "s/e3c1178eb7f0dd59f91bcfcc257549e5b9cfdb5e8508719293de7f8704f53160/$dxgi_hash/" \
    -e "s/0a203b6255c893430f0a8461c618962df04e62aa41538d5a875b21868317cf9f/$d3d_hash/" \
    -e "s/^STOCK_WIN32U_SHA=.*/STOCK_WIN32U_SHA=$client_hash/" \
    -e "s/^STOCK_WINESERVER_SHA=.*/STOCK_WINESERVER_SHA=$server_hash/" \
    install.sh > "$tmp/install.sh"
if run --paint-idle --dry-run; then exit 1; fi
grep -q 'Run --update first' "$tmp/log"
grep -F 'export WINEDLLOVERRIDES=' install.sh | grep -F '*dxgi' >> "$launcher/csp-launch.sh"
run --paint-idle --dry-run
[[ ! -e $local_dxgi ]]
# Hold a real reinstall just after its DXGI check. Even an installer using a
# different HOME must not publish a local DXGI while our prefix is busy.
mkfifo "$tmp/ready" "$tmp/release"
# Expand TEST_ROOT in the paused installer.
# shellcheck disable=SC2016
sed -e 's#</dev/tty##g' -e '/^_check_paint_idle reinstall$/a echo ready > "$TEST_ROOT/ready"; read -r _ < "$TEST_ROOT/release"; exit 0' \
    "$tmp/install.sh" > "$tmp/reinstall.sh"
TEST_ROOT="$tmp" timeout 10 bash "$tmp/reinstall.sh" <<< 3 > "$tmp/menu" 2>&1 &
pid=$!
timeout 5 cat "$tmp/ready" > /dev/null
for flag in --update --update-wine --paint-idle --restore-idle; do
    if run "$flag"; then exit 1; fi
    grep -q 'Another CSPenguin operation' "$tmp/log"
done
if HOME="$tmp/other" run --paint-idle; then exit 1; fi
grep -q 'Another CSPenguin operation' "$tmp/log"
if bash uninstall.sh <<< y > "$tmp/log"; then exit 1; fi
grep -q 'Another CSPenguin operation' "$tmp/log"
echo release > "$tmp/release"
wait "$pid"
[[ ! -e $local_dxgi ]]
echo 'ok: reinstall, updates, removal and Paint operations share a prefix lock'
if run --paint-idle --restore-ui || run --update --restore-idle; then exit 1; fi
if bash -s -- --paint-idle < "$tmp/install.sh" > "$tmp/log" 2>&1; then exit 1; fi
mv "$wine/bin/wine" "$tmp/saved-wine"
if run --paint-idle --dry-run; then exit 1; fi
mv "$tmp/saved-wine" "$wine/bin/wine"
for dll in dxgi d3d11; do
    echo custom > "$sys32/$dll.dll"
    if run --paint-idle; then exit 1; fi
    printf '%s' "$dll" > "$sys32/$dll.dll"
    if [[ $dll == dxgi ]]; then upper=DXGI.DLL; else upper=D3D11.DLL; fi
    cp "$sys32/$dll.dll" "$sys32/$upper"
    if run --paint-idle; then exit 1; fi
    rm "$sys32/$dll.dll"
    run --paint-idle --dry-run
    mv "$sys32/$upper" "$sys32/$dll.dll"
done
for name in DXGI.DLL D3d11.dll dxgi.dll; do
    echo custom > "$dir/$name"
    if run --paint-idle; then exit 1; fi
    [[ $(grep -c 'ERROR:' "$tmp/log") == 1 ]]
    if [[ $name != D3d11.dll ]] && run --restore-idle; then exit 1; fi
    [[ $(<"$dir/$name") == custom ]]
    rm "$dir/$name"
done
ln -s missing "$local_dxgi"
if run --paint-idle || run --restore-idle; then exit 1; fi
[[ -L $local_dxgi ]]
rm "$local_dxgi"
ln -s "$PWD/patches/paint-idle/dxgi.dll" "$local_dxgi"
if run --paint-idle || run --restore-idle || run --dry-run; then exit 1; fi
grep -q 'symlinked DXGI' "$tmp/log"
[[ -L $local_dxgi ]]
rm "$local_dxgi"
run --paint-idle
run --paint-idle
run --restore-idle --dry-run
cmp patches/paint-idle/dxgi.dll "$local_dxgi"
# Keep debug.sh independent of the checkout and restrict its only service
# query to a stub. Emulate a different live server with a second inode.
while read -r digest; do grep -Fq "$digest" install.sh; done < <(grep -oE '[a-f0-9]{64}' debug.sh)
cat > "$tmp/bin/systemctl" <<'EOF'
#!/bin/bash
echo "$*" >> "$HOME/service-query"
echo 123
EOF
chmod +x "$tmp/bin/systemctl"
mkdir -p "$HOME/proc/123"
ln "$server" "$HOME/proc/123/exe"
# shellcheck disable=SC2016
sed -e 's|/proc/\$pid/exe|$HOME/proc/$pid/exe|g' \
    -e "s/64489e62e6faf2e88daedc3d427c001ec59be10a9fd60191db20370636374c82/$server_hash/" \
    -e "s/482238c175dfd1b4734ecea41273c4689f3a6b6fdd8e707176c29346801a0db2/$client_hash/" \
    -e "s/e3c1178eb7f0dd59f91bcfcc257549e5b9cfdb5e8508719293de7f8704f53160/$dxgi_hash/" \
    -e "s/0a203b6255c893430f0a8461c618962df04e62aa41538d5a875b21868317cf9f/$d3d_hash/" \
    debug.sh > "$tmp/debug.sh"
diagnose() {
    : > "$HOME/service-query"
    bash "$tmp/debug.sh" --paint > "$tmp/report"
    [[ $(<"$HOME/service-query") == '--user show csp-wineserver.service -p MainPID --value' ]]
    for message in "$@"; do grep -Fq -- "$message" "$tmp/report"; done
}
diagnose '--paint-ui pair installed' 'uses the installed wineserver' 'matching DXVK 3.1.1'
alt="$wine/lib64/wine/x86_64-unix/win32u.so"
mkdir -p "${alt%/*}"
echo other > "$alt"
diagnose 'Conflicting win32u.so files'
if grep -Fq -- '--paint-ui pair installed' "$tmp/report" || run --restore-ui; then exit 1; fi
grep -q 'Conflicting win32u.so files' "$tmp/log"
[[ $(<"$alt") == other ]]
rm "$alt"
mv "$client" "$client.csp-stock" "${alt%/*}/"
diagnose '--paint-ui pair installed'
run --restore-ui
diagnose 'stock Wine 11.4'
run --paint-ui
mv "$alt" "$alt.csp-stock" "${client%/*}/"
mv "$dir" "$tmp/real-paint"
ln -s "$tmp/real-paint" "$dir"
diagnose 'the Paint directory is a symlink'
if run --restore-idle; then exit 1; fi
rm "$dir"
mv "$tmp/real-paint" "$dir"
mv "$sys32/dxgi.dll" "$tmp/link-target"
ln -s "$tmp/link-target" "$sys32/dxgi.dll"
diagnose 'matching DXVK 3.1.1'
run --paint-idle -n
mv -fT "$tmp/link-target" "$sys32/dxgi.dll"
run --restore-ui
diagnose 'stock Wine 11.4' 'uses a different executable'
ln -fT "$server" "$server.csp-stock"
diagnose 'wineserver shares its backup'
run --restore-ui -n
[[ $server -ef $server.csp-stock ]]
run --restore-ui
stock
[[ ! $server -ef $server.csp-stock ]]
echo 'ok: restore separates a hard-linked backup left by a previous installer'
cp patches/paint-ui/win32u.so "$client"
mv "$client.csp-stock" "$tmp/backup"
diagnose 'wineserver=stock, win32u.so=patched' 'win32u.so.csp-stock missing or invalid'
mv "$tmp/backup" "$client.csp-stock"
run --paint-ui
patched
echo 'ok: read-only Paint checks distinguish a mixed pair, missing backup and stale pre-warm process'
run --dry-run --update
run --dry-run --update-wine
echo other > "$sys32/d3d11.dll"
diagnose 'cannot verify DXVK 3.1.1 pair'
for op in --update --update-wine; do
    if run "$op"; then exit 1; fi
    grep -q 'original DXVK 3.1.1' "$tmp/log"
    cmp patches/paint-idle/dxgi.dll "$local_dxgi"
done
printf d3d11 > "$sys32/d3d11.dll"
echo custom > "$dir/D3D11.DLL"
if run --update -n; then exit 1; fi
grep -q 'Conflicting local DLL' "$tmp/log"
rm "$dir/D3D11.DLL"
echo 'ok: updates reject a mismatched system pair or a conflicting local D3D11'
echo custom > "$dir/DXGI.DLL"
diagnose 'duplicate Paint-local DXGI'
if run --paint-idle || run --restore-idle || run --dry-run; then exit 1; fi
grep -q 'Resolve duplicate' "$tmp/log"
[[ $(<"$dir/DXGI.DLL") == custom ]]
rm "$dir/DXGI.DLL"
cmp patches/paint-idle/dxgi.dll "$local_dxgi"
mv "$local_dxgi" "$dir/DXGi.DLL"
run --paint-idle
[[ ! -e $local_dxgi ]]
if run --dry-run; then exit 1; fi
grep -q 'before reinstalling' "$tmp/log"
sed 's#</dev/tty##g' "$tmp/install.sh" > "$tmp/menu.sh"
if bash "$tmp/menu.sh" --update-wine > "$tmp/log" 2>&1 <<< 2; then exit 1; fi
grep -q 'before reinstalling' "$tmp/log"
[[ $(sha "$sys32/dxgi.dll") == "$dxgi_hash" && $(sha "$sys32/d3d11.dll") == "$d3d_hash" ]]
rm "$sys32/d3d11.dll"
rm "$launcher/csp-launch.sh"
touch "$tmp/not-a-directory"
XDG_CACHE_HOME="$tmp/not-a-directory" run --restore-idle
run --restore-idle
[[ ! -e $local_dxgi && ! -e $dir/DXGi.DLL && -z $(find "$dir" -name '.paint-idle.*' -print -quit) ]]
echo 'ok: Paint-only DXGI checks the DXVK pair, preserves custom DLLs and restores offline'
