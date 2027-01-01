# CSPenguin-Installer

**Install and run CLIP STUDIO and Clip Studio Paint on Linux with Wine.** This community fork of [CSPenguin](https://github.com/parka6060/CSPenguin-Installer) sets up a dedicated Wine environment, adds app shortcuts and lets you open `.clip` drawings from your file manager.

[Install](#install) · [Update an existing installation](#updating) · [Test results](docs/upstream-issues.md#what-we-checked-in-this-fork) · [Report an issue](https://github.com/willyouallow/CSPenguin-Installer/issues)

## This fork vs. the original

Both installers support **CSP 4.x and 5.x**, bundle **Wine 11.4** and include DXVK, WebView2, `.clip` previews and KDE window rules.

| What you do | [Original · parka6060](https://github.com/parka6060/CSPenguin-Installer/tree/868d022adfdc3740449241f4721debbf4b1b1426) | This fork · willyouallow |
| :--- | :--- | :--- |
| **Start CLIP STUDIO** (Projects & Materials) | Standard DirectWrite font lookups | [Reuses the full font list](#clip-studio-startup) while the manager is open |
| **Start Paint** | Lightweight CJK font | Same font + [reuse of the full font list](#startup-and-brushes) |
| **Switch from eraser to brush** | Standard Wine window queries | [Optional cache](#faster-tool-switching) with Tool Group visible |
| **Open several drawings** | One file per launcher call | **All selected files** open as tabs |
| **Open another file** | Scans material databases on each launch | **Skips the scan**; optional preload at login |
| **Generate a `.clip` thumbnail** | 10.3 ms | **3.3 ms** · [same pixels](docs/upstream-issues.md#original-vs-fork-thumbnail-test) |
| **Find a hidden dialog** | Standard Wine window stacking | [Raises covered dialogs](#windows-and-menus) in CLIP STUDIO and Paint on a Wine desktop with Python Xlib |
| **Switch renderer** | DXVK by default | DXVK + [WineD3D shortcut](#startup-and-brushes) for one session |
| **Update custom settings** | Rewrites `dxvk.conf` and launchers | **Keeps `dxvk.conf`** and backs up changed launchers |
| **Repair the same Wine version** | Offers a configuration update or reinstall | [Restores missing Wine components](#updating-wine) without reinstalling Paint |
| **Verify downloads** | SHA-256 for Gecko | Also checks Wine, downloaded patches, the font and thumbnailer |

**CLIP STUDIO startup:** in [offline tests of the manager](docs/upstream-issues.md#clip-studio-manager-startup), enabling this fork’s font cache cut the median time to the sidebar from **32.6 to 16.5 s** on Intel HD 630 and **30.1 to 14.8 s** on a GTX 1050 Ti. Material previews took about the same time to load after opening the section.

**Paint startup:** in [separate tests of this fork](docs/upstream-issues.md#paint-startup-with-directwrite), enabling the font cache cut the median time to the workspace from **52.0 to 26.0 s**. With a 4096 × 3072 PNG, time to the first stroke fell from **48.3 to 32.1 s**. The thumbnail row above compares the two repositories directly.

**While drawing:** on Intel HD 630, the median time from pressing `B` to seeing the brush icon change fell from **666 to 303 ms** with the [optional Wine patch](#faster-tool-switching). We compared the cache off and on in this fork. [Test details and limitations](docs/upstream-issues.md#tool-switching-in-paint)

**Idle CPU:** with a canvas open, the optional `--paint-idle` mode reduced Paint’s CPU use from **46.2% to 8.0%** of one logical CPU on Intel HD 630 and **48.7% to 11.2%** on NVIDIA GTX 1050 Ti. Both settings used DXVK 3.1.1. [Measurements and UI response times](docs/upstream-issues.md#reducing-idle-cpu-with-dxvk)

We tested **Paint EX 5.0.4** on Fedora 44 with Intel and NVIDIA graphics. A two-layer drawing retained both layers and the brush stroke after saving and reopening. Pen pressure, 3D layers and cloud sync remain untested. [Full test notes](docs/upstream-issues.md#what-we-checked-in-this-fork)

## Requirements

- x86-64 Linux with X11 or Xwayland and a Vulkan-capable GPU for the default DXVK setup.
- An internet connection for setup. The installer downloads Wine and Winetricks and can install missing packages through `dnf`, `apt` or `pacman` with your approval.

The installer targets **Clip Studio Paint 4.x and 5.x**. Older versions in the menu are experimental. You’ll need your own Clip Studio Paint license or trial.

## Install

Already using CSPenguin? Close Clip Studio and Paint, back up your materials and settings, then [update your existing installation](#updating).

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

The 5.0.4 and 5.1.2 presets set the **CLIP STUDIO manager** to Windows 10. Paint keeps its Windows 8.1 profile and WebView2 keeps Windows 7. Older presets and custom installers retain the previous Windows 8.1 manager setting. Neither update mode writes these profiles. On existing installations, use **Configure Wine for Paint → Applications**, select `CLIPStudio.exe` and change its Windows version separately.

Run `bash debug.sh --compat` to print the saved Wine profiles and check the Linux desktop handlers for `https:`, `clipstudio:` and `clipstudiopaint:`. It opens no links and makes no changes. A Linux browser uses its own platform information. If a page asks to open the app, a Wine registration alone may be insufficient. This check cannot establish sign-in or [trial eligibility](https://support.clip-studio.com/en-us/faq/articles/20200135).

`./install.sh --dry-run` previews a fresh install with the default version without prompts or writes. Add `--update` or `--update-wine` to preview that operation on an existing installation. Dry runs skip downloads, the GStreamer plugin scan and service changes.

## Updating

**Switching from the original CSPenguin installer?** You can keep your existing Paint installation. Run `--update` from a clone of this fork or use the curl command below to fetch this fork’s installer directly.

Close Clip Studio and Paint and back up your materials and settings first. If you used a custom `WINEPREFIX`, export it in the same terminal. The update refreshes your launchers, shortcuts, patches, configuration and fonts without downloading Wine or Paint again.

Keep your prefix outside `~/.local/share/cspenguin` and the `csp-install` download cache. Installation and removal stop if they find a prefix inside those directories. Run one installer operation at a time. Updates preserve existing `dxvk.conf` files (including empty files and links), Source Han Sans and personal font substitutions. The installer seeds the default font mappings only in a fresh prefix.

```bash
./install.sh --update
```

Or via curl:

```bash
curl -fsSL https://raw.githubusercontent.com/willyouallow/CSPenguin-Installer/main/install.sh | bash -s -- --update
```

This requires Wine and CSP to already be installed. The update preserves an existing `dxvk.conf` and the current pre-warm opt-in. It repairs missing `.clip` preview registration and restores matching runtime patches. Changed launchers are backed up as `~/.local/share/cspenguin/*.sh.bak.*`. Reapply any custom launcher edits you still need.

Wine 11.4 archives and downloaded or cached CSPenguin binaries, patches and fonts are checked against pinned SHA-256 hashes before use. Files supplied directly in a local checkout can be custom builds, except for the optional Wine UI pair. This check does not cover every third-party installer or Winetricks download.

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

This installs the Wine version tested with the bundled patches. If you installed Paint in a custom prefix, set `WINEPREFIX` to that directory before running either update command. The installer checks for Paint there before replacing Wine. If a required component such as `ntdll.so`, `win32u.so` or `kernel32.dll` is missing or empty, `--update-wine` verifies the archive and extracts Wine again. With verified backups from `--paint-ui`, try `--restore-ui` first for a missing or empty `wineserver` or `win32u.so`.

During a Wine replacement the installer pauses the active pre-warm service. It keeps the previous bundle until FreeType, patches, launchers and registry import succeed, then resumes the service. A failed update restores replaced libraries and launcher files. Keep a separate backup of the prefix: this rollback does not undo registry writes, Windows setup actions or a power loss.

Wine repair refreshes the launcher scripts. To add the WineD3D and Wine configuration actions to an older desktop shortcut, run `./install.sh --update` as well.

## Windows and menus

**Empty Save As dialog:** if the folder list is blank and Save has no effect, run `./debug.sh` and check the Wine Desktop and Documents links. In one test the Desktop link pointed to a missing Linux directory. Restoring the directory and reopening Save As fixed the dialog. If a link points to an external drive, check that the drive is mounted first.

**Copying images:** in our [Paint 5.0.4 clipboard tests](docs/upstream-issues.md#copying-images), PNG and BMP pasted from Linux into Paint. Copying between Paint documents worked, but Linux applications received no usable image from Paint. If this happens, export a PNG and open it in the other application. CELSYS lists an external paste fix in [5.1.0](https://www.clipstudio.net/en/dl/release_note/v5/#510); we have not verified it on Wine.

Use **Configure Wine for Paint** in the application shortcut menu or run `~/.local/share/cspenguin/csp-launch.sh --winecfg`. This opens the bundled Wine configuration for the Paint prefix, including Graphics and DPI settings.

If a tiling compositor splits Paint and its popups into separate tiles, try **Graphics → Emulate a virtual desktop** in that configuration. Close Paint and CLIP STUDIO before switching. Wine then manages the menus and dialogs inside one window.

**Dimmed CLIP STUDIO window:** a dialog can slip behind the main window and block input. With a Wine virtual desktop and Python Xlib installed (`python3-xlib` on Fedora/Debian or `python-xlib` on Arch), the CLIP STUDIO and Paint shortcuts bring covered dialogs back into view. The helper never clicks a button or chooses a response. If a notice reappears, dismiss it again. Set `CSP_WINDOW_FIXES=0` to disable the window workarounds for one launch.

When you launch Paint with **Draw** in CLIP STUDIO, the helper also keeps the PRO/EX chooser above Paint. It continues watching Paint if you close CLIP STUDIO. Opening another drawing shares the existing watcher. In separate-window mode, the new launcher's X11 fullscreen workaround skips windows that were already open.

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
7. `dcomp.dll` for WebView2 panels and font caching in CLIP STUDIO and Paint, plus `libwinpthread-1.dll` for compatibility
8. mfplat/mfreadwrite/winegstreamer patches for timelapse/video export
9. `.clip` file thumbnails via a native thumbnailer binary (must be enabled in your file manager — on Dolphin/KDE: _Configure Dolphin → Interface → Previews_ → tick "Clip Studio Paint File", then restart Dolphin)
10. `.clip` file association so double-clicking opens CSP
11. KDE window rules (KDE only) so ribbon bar dropdowns appear on top of CSP instead of behind it. If this doesn't apply properly you can right click your CSP icon in your taskbar or set up window rules yourself!
12. An optional wineserver service that caches Paint and brush data at login. The launcher skips the library scan when opening a drawing.

## CLIP STUDIO startup

The **CLIP STUDIO** shortcut starts the manager for Projects and Manage Materials. [Update the installation](#updating) to enable font caching there. Each process keeps its own list in memory. Restart the manager to pick up newly installed fonts. To test one launch without caching, close the manager and run:

```bash
CSP_FONT_CACHE=0 ~/.local/share/cspenguin/clipstudio-launch.sh
```

If Home stays gray after you close a notification, open **Projects**, then return to **Home**. This restored the offline page in our NVIDIA test. For a dimmed window that ignores clicks, see [Windows and menus](#windows-and-menus).

DirectComposition logging is off by default. For troubleshooting, start the manager or Paint with `CSP_DCOMP_LOG=1` and exit normally to flush the log to `C:\dcomp-csp.log` in the prefix. Existing logs are left in place.

The optional `--paint-ui` patch below applies only to Paint. CLIP STUDIO does not need it.

## Faster tool switching

If `E` → `B` feels slow with **Tool Group** visible, try the optional window property cache. It requires the bundled Wine 11.4 on x86-64 Linux with glibc 2.38 or newer. It keeps the palette layout, brush previews and renderer settings intact. A regular install or `--update` leaves this option alone.

Close Paint and CLIP STUDIO. From a checkout run `./install.sh --paint-ui`, or use:

```bash
curl -fsSL https://raw.githubusercontent.com/willyouallow/CSPenguin-Installer/main/install.sh | bash -s -- --paint-ui
```

If the login pre-warm service is running, log out and back in after installing or restoring. Otherwise, start Paint normally. For one session without the cache, close Paint and run `CSP_PROP_CACHE=0 ~/.local/share/cspenguin/csp-launch.sh`.

The installer backs up `wineserver` and `win32u.so` before replacing them. To restore both original files, run `./install.sh --restore-ui` or replace `--paint-ui` with `--restore-ui` in the command above. [Source, build and compatibility notes](patches/paint-ui/README.md)

Run `bash debug.sh --paint` to check the installed Wine pair, its backups, the pre-warm service’s executable and the optional Paint-local DXGI. It does not start Wine or change files. If a service still uses an older executable, save your work and log out and back in. The report cannot tell which settings an open Paint window inherited.

**Pen pressure:** run `bash debug.sh --tablet` with the tablet connected. It checks which styluses and pressure axes XInput exposes without launching Wine or changing the devices. On Wayland this shows the XWayland view. Check Wintab in Paint’s **Preferences → Tablet**, then compare light and firm strokes with a pressure-sensitive brush. A visible axis alone cannot confirm working pressure in Paint.

## Startup and brushes

**Font list at startup:** [Update](#updating) to enable the cache. Paint reuses the full DirectWrite font collection in memory. If you install a font while Paint is open, restart Paint to refresh the list. To compare startup times or troubleshoot a missing font, close Paint and run `CSP_FONT_CACHE=0 ~/.local/share/cspenguin/csp-launch.sh` for one session.

**Lower CPU use with DXVK 3.1.1:** close Paint and run `./install.sh --paint-idle` from a checkout. If you have an older launcher, run `./install.sh --update` first. The optional [modified DXGI library](patches/paint-idle/README.md) lets the CPU sleep longer while waiting for the next refresh. It lives beside Paint and keeps the original system DLLs. Run `./install.sh --restore-idle` to remove it before upgrading DXVK or reinstalling. This option requires the original x64 DXVK 3.1.1 pair and Wine 11.4.

Both update commands check the system DXVK pair when the optional Paint DLL is present. If the versions conflict, `--restore-idle` can remove the verified local DLL even without a working download cache, launcher or Wine bundle.

**WineD3D:** close all Paint windows, then choose **Launch Paint with WineD3D** from the Paint shortcut's context menu. From a terminal, run:

```bash
~/.local/share/cspenguin/csp-launch.sh --wined3d
```

You can add drawing paths after `--wined3d`, or set `CSP_RENDERER=wined3d` for a launcher invocation. This uses Wine's built-in DXGI and Direct3D 11 libraries for that session. It leaves DXVK installed and preserves the prefix settings. To switch back, close Paint and launch it normally. A running Paint instance keeps its renderer when opening another drawing.

With a 2D drawing open on an Intel/NVIDIA laptop, Paint used about 49% of one CPU core at idle with unmodified DXVK and 11% with WineD3D in one sample per mode. Repeated software-rendered tests showed a similar drop. We found no consistent startup improvement. The regular shortcut keeps the existing graphics settings. 3D layers remain untested. [Measurements and limitations](docs/upstream-issues.md#performance-measurements)

**If switching from the eraser back to a brush feels slow:** choose the brush, then switch the **Tool Group** dock to **Brush Size** or **Tool Settings** while drawing. You can also collapse just that dock with its double arrow. Keep using `E` and `B` to switch tools. Return to **Tool Group** to pick another brush. This avoids redrawing the list on each switch and keeps your brushes intact. [Test results and limitations](docs/upstream-issues.md#performance-measurements)

**First launch after login:** the optional `csp-wineserver.service` starts Wine's server, then reads up to 64 MiB of brush and catalog data, 96 MiB of the Paint executable and 8 MiB each from five DLLs. This moves some disk reads to login without opening the editor. Linux can reclaim the cached pages. The reader runs at low CPU priority and requests idle I/O priority when `ionice` is available. [File read measurements](docs/upstream-issues.md#cold-file-cache)

To keep just the original brush preload, run `systemctl --user edit csp-wineserver.service` and add the following lines. The change takes effect the next time the service starts.

```ini
[Service]
Environment=CSP_PRELOAD_PAINT=0
```

Paint still builds its own brush previews. For large groups, try **Tool Group menu → View → Text** to skip stroke previews; switch back to **Stroke** for the original view.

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

Please [report problems with this fork here](https://github.com/willyouallow/CSPenguin-Installer/issues). Search existing issues first, then run `./debug.sh` from this fork and remove any personal information from its output before sharing it. Include your distribution, desktop environment, GPU and the steps that triggered the problem. The [upstream issue index](docs/upstream-issues.md) groups reports by symptom and distinguishes upstream status from tests in this fork.

## Testing

GitHub Actions runs the offline shell suites, path tests and thumbnailer tests
on Ubuntu 24.04 for branch pushes and pull requests. It does not install CSP,
start the user's Wine prefix, publish release files or validate real GPU, pen
pressure, cloud sync or interactive dialog behavior.

Run `bash tests/regression.sh`, `bash tests/runtime-deps.sh`, `bash tests/paint-ui.sh` and `bash tests/tablet.sh` from the checkout. The offline tests use a temporary home and stand-ins for Wine, system services, downloads and X11. Python 3 enables the interactive installation tests via a pseudo-terminal. Testing CSP itself requires a separate installation.

Run `python3 -I tests/paths.py` to check literal paths in generated launchers, desktop and thumbnailer entries, and the pre-warm unit. It uses fake Wine. Gio, `desktop-file-validate` and `systemd-analyze` checks run when available, without starting a service.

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

## Original project and tutorial

Thanks to [parka6060](https://github.com/parka6060/CSPenguin-Installer) and the original CSPenguin contributors. [Original project website](https://eninabox.art/) · [Video tutorial](https://www.youtube.com/watch?v=iYhEm32Lr4Y)

The video shows the original installer. Use the [commands above](#install) to install this fork.

![Clip Studio Paint and Clip Studio Assets running on Linux, from the original project](assets/Screenshot_20260318_041049.png)
