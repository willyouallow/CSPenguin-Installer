# CSPenguin-Installer

This is a community fork of [parka6060/CSPenguin-Installer](https://github.com/parka6060/CSPenguin-Installer) for running CLIP STUDIO PAINT on Linux. Please report problems with this version in [the fork's issue tracker](https://github.com/willyouallow/CSPenguin-Installer/issues).

![CSP running on Linux](assets/Screenshot_20260318_041049.png)

## Original video tutorial

[![Watch the tutorial](https://img.youtube.com/vi/iYhEm32Lr4Y/maxresdefault.jpg)](https://www.youtube.com/watch?v=iYhEm32Lr4Y)

**CSPenguin-Installer** sets up CLIP STUDIO PAINT on Linux with a bundled Wine runtime, desktop integration and patches for the asset store, login panels and video export. See [what we tested](docs/upstream-issues.md#what-we-checked-in-this-fork) for the current scope and limitations.

The installer targets CSP 4.x and 5.x. Older versions in the menu are experimental.

## Requirements

- A **Vulkan-capable GPU**
- A little bit of patience

Everything else (Wine, Winetricks, GStreamer plugins) is detected and installed automatically by the script.

## Install

Close Clip Studio and Paint before changing an existing installation. Back up your materials and settings first.

One-liner via curl:

```bash
curl -fsSL https://raw.githubusercontent.com/willyouallow/CSPenguin-Installer/main/install.sh | bash
```

Or clone the repo via:

```bash
git clone https://github.com/willyouallow/CSPenguin-Installer.git
cd CSPenguin-Installer
./install.sh
```

Select a CSP version or supply your own installer by URL or local path. The script downloads the required files, sets up a Wine prefix, applies patches and creates desktop entries. Complete the graphical CSP setup when it opens. Keep an internet connection available: Winetricks queries GitHub for the latest DXVK and VKD3D versions even when older archives are cached.

Local installers run directly from the selected path. Downloads from custom URLs are cached separately, even when the filenames match. Reinstalling preserves your existing `dxvk.conf` and checks WebView2 before downloading it again.

`./install.sh --dry-run` previews a fresh install with the default version without prompts or writes. Add `--update` or `--update-wine` to preview that operation on an existing installation. Dry runs skip downloads, the GStreamer plugin scan and service changes.

## Updating

To refresh your existing installation (reapplies config, patches, and fonts without re-downloading Wine or CSP):

```bash
./install.sh --update
```

Or via curl:

```bash
curl -fsSL https://raw.githubusercontent.com/willyouallow/CSPenguin-Installer/main/install.sh | bash -s -- --update
```

This requires Wine and CSP to already be installed. The update preserves an existing `dxvk.conf` and the current pre-warm opt-in. It repairs missing `.clip` preview registration and restores matching runtime patches. Changed launchers are backed up as `~/.local/share/cspenguin/*.sh.bak.*`. Reapply any custom launcher edits you still need.

Wine 11.4 archives and downloaded or cached CSPenguin binaries, patches and fonts are checked against pinned SHA-256 hashes before use. Files supplied directly in a local checkout can be custom builds. This check does not cover every third-party installer or Winetricks download.

### Opening .clip files with xdg-open

Some desktops, including Niri, use `file` for MIME detection when `mimetype` is missing. If `xdg-mime query filetype drawing.clip` returns `application/octet-stream` while your file manager recognises the drawing, run `./install.sh --update --file-magic`. This optional flag links `~/.magic` to a rule for the `CSFCHUNK` header. It leaves existing user rules alone. The uninstaller removes only the link to CSPenguin's rule.

## Updating Wine

To install or repair the supported bundled Wine runtime without reinstalling CSP:

```bash
./install.sh --update-wine
```

Or via curl:

```bash
curl -fsSL https://raw.githubusercontent.com/willyouallow/CSPenguin-Installer/main/install.sh | bash -s -- --update-wine
```

This installs the Wine version tested with the bundled patches. If you installed Paint in a custom prefix, set `WINEPREFIX` to that directory before running either update command. The installer checks for Paint there before replacing Wine. If a required component such as `ntdll.so` or `kernel32.dll` is missing or empty, `--update-wine` verifies the archive and extracts Wine again.

Wine repair refreshes the launcher scripts. To add the WineD3D and Wine configuration actions to an older desktop shortcut, run `./install.sh --update` as well.

## Windows and menus

**Empty Save As dialog:** if the folder list is blank and Save has no effect, run `./debug.sh` and check the Wine Desktop and Documents links. In one test the Desktop link pointed to a missing Linux directory. Restoring the directory and reopening Save As fixed the dialog. If a link points to an external drive, check that the drive is mounted first.

Use **Configure Wine for Paint** in the application shortcut menu or run `~/.local/share/cspenguin/csp-launch.sh --winecfg`. This opens the bundled Wine configuration for the Paint prefix, including Graphics and DPI settings.

If a tiling compositor splits Paint and its popups into separate tiles, try **Graphics → Emulate a virtual desktop** in that configuration. Close Paint and CLIP STUDIO before switching. Wine then manages the menus and dialogs inside one window. With a Wine virtual desktop and Python Xlib installed (`python3-xlib` on Fedora/Debian or `python-xlib` on Arch), the launcher restores covered Paint dialogs above their parent without clicking or selecting anything. To disable the launcher's window workarounds for one run, set `CSP_WINDOW_FIXES=0`.

**Niri:** [docs/niri.kdl](docs/niri.kdl) is an optional rule for opening Paint or a virtual desktop named `CSP` at full column width. Copy the rule into your Niri configuration, validate it with `niri validate` and reopen Paint. The installer leaves compositor configuration alone outside KDE. Other tiling compositors can match `explorer.exe` and the title prefix `CSP - ` for that desktop. Avoid forcing every `clipstudiopaint.exe` window to maximize: dialogs share that class.

### Updating KWin Rules

If you're on KDE and the window rules aren't working properly (subwindows/menus appearing behind CSP), or you're not a fan of the main CSP window being forced underneath everything, you can update the KDE Window rules:

```bash
./kwin-rules.sh
```

This will migrate any old rules previous versions created and apply the current configuration.

## What gets installed

1. Wine (bundled, portable) at `~/.local/share/cspenguin/wine-<VERSION>/`
2. Wine prefix at `~/.wine-csp`
3. Corefonts, vcrun2022, and dotnet48 as runtime dependencies, plus a lightweight CJK font (WenQuanYi Micro Hei) for the asset store and brushes.
4. DXVK + VKD3D
5. WebView2 Runtime (silent standalone installer). Reinstalling CSP reuses the registered runtime if its matching executable exists.
6. Wine Gecko (the MSHTML/IE engine) installed into the prefix, so any IE-based UI renders instead of showing a blank/grey page
7. dcomp.dll + libwinpthread-1.dll, a DirectComposition shim + dependency so WebView2 panels render correctly
8. mfplat/mfreadwrite/winegstreamer patches for timelapse/video export
9. `.clip` file thumbnails via a native thumbnailer binary (must be enabled in your file manager — on Dolphin/KDE: _Configure Dolphin → Interface → Previews_ → tick "Clip Studio Paint File", then restart Dolphin)
10. `.clip` file association so double-clicking opens CSP
11. KDE window rules (KDE only) so ribbon bar dropdowns appear on top of CSP instead of behind it. If this doesn't apply properly you can right click your CSP icon in your taskbar or set up window rules yourself!
12. An optional wineserver service that warms brush data at login. The launcher skips the library scan when opening a drawing.

## Startup and brushes

**High CPU usage with a canvas open:** close all Paint windows, then choose **Launch Paint with WineD3D** from the Paint shortcut's context menu. From a terminal, run:

```bash
~/.local/share/cspenguin/csp-launch.sh --wined3d
```

You can add drawing paths after `--wined3d`, or set `CSP_RENDERER=wined3d` for a launcher invocation. This uses Wine's built-in DXGI and Direct3D 11 libraries for that session. It leaves DXVK installed and preserves the prefix settings. To switch back, close Paint and launch it normally. A running Paint instance keeps its renderer when opening another drawing.

With a 2D drawing open on an Intel/NVIDIA laptop, Paint used about 49% of one CPU core at idle with DXVK and 11% with WineD3D in one sample per mode. Repeated software-rendered tests showed a similar drop. We found no consistent startup improvement. The regular shortcut keeps the existing graphics settings. 3D layers remain untested. [Measurements and limitations](docs/upstream-issues.md#performance-measurements)

**If switching from the eraser back to a brush feels slow:** choose the brush, then switch the **Tool Group** dock to **Brush Size** or **Tool Settings** while drawing. You can also collapse just that dock with its double arrow. Keep using `E` and `B` to switch tools. Return to **Tool Group** to pick another brush. This avoids redrawing the list on each switch and keeps your brushes intact. [Test results and limitations](docs/upstream-issues.md#performance-measurements)

The optional user service starts Wine's server first, then reads up to 8 MiB each from at most eight tool, preset, catalog and cache files. It checks `AppData/Roaming/CELSYSUserData/CELSYS` first, falling back to older locations without walking the material library. This warms Linux's file cache. Paint still builds its own brush previews. For large groups, try **Tool Group menu → View → Text** to skip stroke previews; switch back to **Stroke** for the original view.

Wine 11.4 uses NTSync automatically when supported. `./debug.sh` reports whether `/dev/ntsync` is available and checks whether the running CSPenguin service has the device open. Wine can also run without it. The installer leaves system and user file descriptor limits unchanged.

The desktop shortcut accepts multiple drawings in one launch. With the standard C: and Z: drives, the launcher converts ordinary absolute and relative paths directly. Custom drives, paths inside the prefix and paths containing `..` use a single bundled `winepath` call for the whole selection.

> **Note:** `.clip` file thumbnails need to be **enabled in your file manager's preview settings** — on Dolphin/KDE, open _Configure Dolphin → Interface → Previews_ and tick the "Clip Studio Paint File" entry (after running the installer, restart your file manager).

## Running wine/winetricks manually

The bundled Wine is not in your system PATH. To run wine or winetricks against the CSP prefix:

```bash
export PATH="$HOME/.local/share/cspenguin/wine-<VERSION>/bin:$PATH"
export WINEPREFIX="$HOME/.wine-csp"
wine --version
winetricks <package>
```

Find the installed version with `ls ~/.local/share/cspenguin/wine-*/`.

## Known issues

- Timelapse and animation export depend on the Wine patches and GStreamer plugins. Non-default framerates may cause encoding problems.
- Wine updates require an exact matching timelapse patch set; newer upstream Wine releases are not selected automatically.
- The installer can take a while, especially if downloading dotnet files.
- If WebView2 takes longer than three minutes, the installer checks for a registered runtime and warns if it is missing. The login and store panels require WebView2.

## Support

Before opening an issue, please search the existing issues and run `./debug.sh`. Include its output along with your distribution, desktop environment, GPU, and what you were doing when the problem occurred. The [upstream issue index](docs/upstream-issues.md) groups reports by symptom and distinguishes upstream status from tests in this fork.

## Testing

Run `bash tests/regression.sh` and `bash tests/runtime-deps.sh` from the checkout. The offline tests use a temporary home and stand-ins for Wine, system services, downloads and X11. Python 3 enables the interactive installation tests via a pseudo-terminal. Testing CSP itself requires a separate installation.

Run `python3 -I tests/dialogs.py` to test modal stacking in a private Weston/Xwayland session. It uses Bubblewrap and Python Xlib, and skips if unavailable.

Run `python3 tests/thumbnailer.py` to test the bundled Linux x86-64 thumbnailer with generated SQLite and PNG fixtures. To test a local build:

```bash
cargo build --locked --release --manifest-path patches/thumbnailer/Cargo.toml
THUMBNAILER=patches/thumbnailer/target/release/clip-thumbnailer python3 tests/thumbnailer.py
```

## Uninstall

The uninstaller removes the default `~/.wine-csp` prefix, including settings and materials stored inside it. It keeps custom or symlinked prefixes. If you set `WINEPREFIX` during installation, supply the same value when uninstalling. The uninstaller backs up `kwinrulesrc` before removing CSPenguin rules.

```bash
curl -fsSL https://raw.githubusercontent.com/willyouallow/CSPenguin-Installer/main/uninstall.sh | bash
```

Or if you cloned the repo:

```bash
./uninstall.sh
```

---

Brought to you by <https://eninabox.art/>

Maybe I'll go use krita instead...
