# CSPenguin-Installer upstream issues

Snapshot of the original tracker on **December 30, 2026**: **135 issues** (82 open, 53 closed) and 301 comments, excluding pull requests. Each issue appears once under its main symptom or request. **Open** and **Closed** are upstream states. Some closed reports describe workarounds or symptoms that went away without an explanation.

## What we checked in this fork

On Fedora 44 with an isolated Wine 11.4 environment, Weston, XWayland and llvmpipe software rendering:

- **Fresh prefix:** reached the CSP 5.1.2 setup wizard. The check stopped there.
- **Copy of an existing Paint EX 5.0.4 installation:** drew with a mouse, used Undo and Redo, worked with layers and saw rotated text on the canvas. The File menu opened in a Wine virtual desktop.
- **Local files:** used Save As to create a `.clip` drawing, reopened the saved strokes and layers after restarting Paint, exported a 3840 × 2160 PNG and generated a thumbnail from the actual `.clip` file. A later save after adding text prompted for a license, so that edit was discarded.
- **Brush settings:** duplicated a brush, renamed the copy and changed its size to 44.3 px. The new brush, its size and the palette view survived a normal exit and restart. Shutdown during a save and importing a new brush set remain untested.
- **Nested Niri 26.04 and xwayland-satellite 0.8.3:** reproduced a dialog hidden behind Paint in a Wine virtual desktop. With the dialog helper, the grade chooser, Duplicate tool and Save As stayed above the main window even after raising it. In separate-window mode the main window filled the 1600 × 1000 output, the File menu opened and Save As floated with focus. Wine also created four untitled 1 × 1 windows in this mode. Leave those windows open.
- **Draw in CLIP STUDIO 5.0.4:** the manager launches Paint without the Paint shortcut. On a 1920 × 1080 Wine desktop, the PRO/EX chooser opened behind Paint with only the manager's dialog helper running. With the fix, the chooser came back into view after raising Paint three times on both Intel and NVIDIA. Keyboard focus stayed unchanged. In a separate run, closing the manager left the Paint helper working.
- **Desktop integration:** launched the bundled Wine configuration from the Paint launcher and opened a `.clip` file with Cyrillic letters, spaces and `&` through `xdg-open`. The resulting canvas showed both layers and strokes. Launching the generated desktop entry with two drawings via `gio launch` opened both tabs in a single Paint process.
- **Runtime libraries:** isolated the Fedora library directories to simulate missing 32-bit dependencies and missing `libbz2.so.1.0` aliases. The installer identified the required packages and both FreeType builds loaded with local aliases.

In a separate hardware test, Paint EX 5.0.4 opened a 4096 × 3072 PNG on Intel HD Graphics 630 with DXVK. We created a layer, drew a stroke, undid and redid it, zoomed, rotated the view and saved a `.clip`. The file contained both layers and produced a 256 × 192 preview. We reopened it with DXVK on a GeForce GTX 1050 Ti and with WineD3D. In both cases the same 940 × 680 region of the canvas matched the saved view pixel for pixel.

**Save As:** in the isolated copy, Wine's Desktop symlink pointed to a missing directory. The folder list stayed empty and Save had no effect, even with a valid Documents link. Creating the missing directory and reopening the dialog restored saving. `debug.sh` now reports broken Desktop and Documents links and leaves them untouched.

**Untested here:** tablet input, 3D layers, KDE, Hyprland, Linux Mint, file manager previews, sign-in, ASSETS, cloud sync and video export.

### Copying images

We tested Paint 5.0.4 on Wine 11.4 in private Niri/Xwayland sessions with Intel HD 630 and GeForce GTX 1050 Ti. On each GPU, we sent four different 640 × 480 two-color images to the clipboard: PNG and BMP via `xclip`, then PNG and BMP via `wl-copy`. All eight pastes showed both expected colors. Undo restored the sampled canvas pixels in every case.

After **Select All → Copy** and switching to another window, the Win32 clipboard listed only a private format (`0x02ff`). Neither `xclip` nor `wl-paste` could obtain a PNG or BMP. We tested a 640 × 480 source on Intel and a 4096 × 3072 source on NVIDIA. On Intel, pasting the small image into a second Paint document reproduced both colors. A separate Win32 program in each session published a standard `CF_DIB` bitmap. Both Linux clients retrieved the exact 192 × 128 image after the focus change. The test did not establish why this copy of Paint omitted standard image formats. [CELSYS's Windows release notes for 5.1.0](https://www.clipstudio.net/en/dl/release_note/v5/#510) mention pasting into certain external applications. We did not test that change.

## Performance measurements

Unless marked as hardware tests, the measurements below used llvmpipe. The installed fonts, the selected tool group and CPU load all affect the timings.

- **Eraser to brush:** in the Wine virtual desktop, alternated between the Tool Group and Brush Size tabs twice. Each run included seven `E` → `B` switches on the same canvas. The median delay from `B` to the toolbar icon changing was 207.8 and 209.4 ms with Tool Group visible, 79.9 and 76.8 ms with Brush Size visible. The Tool Group list was already in Text view. This measures UI response; pen latency remains untested.
- **Separate-window mode:** repeated the same test with the dock visible (208.7 and 207.1 ms) and collapsed (83.3 and 83.2 ms). In single runs with another tab selected, the median was 78 ms for Brush Size and 107 ms for Tool Settings. The launcher leaves the workspace layout alone.
- **File cache:** after evicting the pages of five test databases from the isolated copy, `fincore` showed 0 bytes resident after the old preload and about 3.9 MB after the new one. This measures cache coverage. Switching already-loaded tools did not require reopening those files.
- **Preparing a file path:** with a running Wine server, the launcher took 119.84 ms with `winepath` and 2.15 ms with default drive mapping (medians of 12 runs each). Both produced the same Windows path. The timer stopped before launching Paint.
- **Launching Paint:** in six interleaved runs with a 3840 × 2160 `.clip` in the virtual desktop, the median time to the canvas was 19.78 s with the launcher from `4fd412c` and 19.72 s with the changes. This includes a fixed delay for choosing the edition. The grade dialog was covered in all three baseline runs and visible in all three runs with the helper. The timing difference was smaller than the run-to-run variation.

### CLIP STUDIO manager startup

**Windows profiles:** In a copy of 5.0.4, Wine reported Windows 10 (10.0.19045) to the manager with `CLIPStudio.exe` set to `win10`. We kept Paint on `win81` and WebView2 on `win7`. Changing WebView2 to `win10` left Home gray in our test. The 5.1.2 preset uses the same settings; only its installer was tested. A browser running on Linux uses its own platform information.

**DirectComposition:** The [lifetime test](../tests/dcomp-lifetime.cpp) reproduced an extra target reference with the previous DLL. The new DLL released both visual trees and their D3D11 textures when the last owner let go. It also passed the 233-family font test. The old DLL wrote six lines (505 bytes) to a fresh debug log; the new one created no log by default. We did not measure a reduction in the manager’s working set.

**Concurrent device creation:** the shim now serializes changes to the single composition entry and leaves the two ordinary swap-chain functions alone. The [concurrency test](../tests/dcomp-concurrent.cpp) created 1,536 devices across 12 threads on each GPU, checked the ordinary function pointers and memory protection, then obtained a texture from a composition swap chain. This covers a possible race; we did not reproduce a corresponding crash in CSP. In instrumented offline runs through Projects and Manage Materials, neither GPU logged a call to the shim’s texture copy path. We have no evidence that skipping the row copy would speed up previews.

With the updated DLL and [dialog helper](../tests/dialogs.py), all 13 manager snapshots matched the preceding build on each GPU. Draw recovered from three forced overlaps with keyboard focus unchanged. The private Xwayland tests also cover a child dialog slipping below its parent, a change to `WM_TRANSIENT_FOR` while mapped and cyclic ownership hints.

In the first offline comparisons on Intel and NVIDIA with 5.0.4, all 13 snapshots of the manager, including Home, Projects, Materials and the sync notice, matched the previous DLL’s Intel run pixel for pixel. In a follow-up run, the background behind the initial notice differed while Home was loading. The notice itself and all 12 views after dismissal still matched.

We tested **CLIP STUDIO 5.0.4** (`CLIPStudio.exe`, the Projects and Manage Materials manager). A Wine trace showed DirectWrite releasing its last reference to the system font collection 16 times before the first window appeared. With the [font cache](../README.md#clip-studio-startup), we saw one such release by the time the sync notice appeared. The [font test](../tests/font-collection.cpp) found the same localized names and face counts for all 233 families with caching off and on.

Each timed run started the manager from its shortcut script in a fresh, offline copy of the installation. We used Fedora 44, a Core i7-7700HQ in power saver mode, Wine 11.4, DXVK 3.1.1 and a 1600 × 1000 Wine desktop inside Niri/Xwayland. Both settings used the same DLL and dialog helper. Times are medians from launcher invocation, comparing `CSP_FONT_CACHE=0` with the default. CPU frequency varied.

- **Intel HD Graphics 630**, three launches per setting: the first window appeared in **25.6 → 9.1 s**, the sidebar in **32.6 → 16.5 s** (ranges 32.0–34.6 and 12.4–17.6 s), and the sync notice in 35.9 → 19.8 s. By the first window, median read calls by the manager fell from 209,566 to 31,448. These counts include reads served from memory.
- **GeForce GTX 1050 Ti**, two launches per setting: the first window appeared in **21.9 → 8.8 s**, the sidebar in **30.1 → 14.8 s** (ranges 27.2–32.9 and 13.5–16.2 s), and the notice in 33.2 → 17.9 s.
- **Local content:** we timed each click until the section contents appeared, including previews in Manage Materials. On Intel, Projects took 1.34 → 1.34 s and Manage Materials took 4.65 → 4.49 s on first opening, then 0.42 → 0.41 s on returning to Materials. The first preview times overlapped on both GPUs. We saw no consistent improvement after the sections opened. Across all ten runs, each section matched its reference image pixel for pixel below the title bar, including after repeated switches. The manager exited normally each time.

**Dialogs and Home:** without the helper, clicking Close on a sync notice could leave a modal window behind the manager and block input. The helper now keeps the dialog visible. Only the test clicked Close. The [window test](../tests/dialogs.py) also runs both helpers on the same desktop and checks focus and button events. On NVIDIA, the offline Home panel sometimes went gray after the notice with either cache setting. Switching sections and returning to Home restored the offline page in the follow-up test. We did not measure online pages, ASSETS or sync.

### Paint startup with DirectWrite

In a diagnostic run, Wine 11.4 built the shared system font collection 43 times while starting Paint EX 5.0.4. Keeping a reference on Paint’s DirectComposition device reduced that to two. The device releases the reference when destroyed. The change uses Wine’s existing `dwrite.dll` and leaves font files and Fontconfig alone.

For timings we used stock Wine 11.4, DXVK and a copy of the installation in a private Niri/Xwayland session on Fedora 44 (Core i7-7700HQ, power saver). We alternated `CSP_FONT_CACHE=0` and the default with the same DLL. Each run started a new Paint process with a persistent wineserver. Times below are medians from the launcher invocation, including the test’s selection of EX when the grade chooser appeared. The installed launcher leaves that choice to the user.

- **Launch without a file argument, GeForce GTX 1050 Ti:** three runs per setting. The main window appeared in 28.9 → 7.4 s. The workspace controls were visible in 52.0 → 26.0 s (ranges 51.1–56.2 and 25.3–27.3 s). On the first run Paint also opened a blank canvas. We then opened a test image, drew a stroke and undid it in each session.
- **Launch with a 4096 × 3072 PNG, Intel HD Graphics 630:** five runs per setting across two sessions. The main window appeared in 25.0 → 6.9 s, the canvas in 47.9 → 31.5 s and the first visible mouse stroke in 48.3 → 32.1 s (ranges 44.2–55.7 and 28.1–32.8 s). Undo restored the sampled pixels in every run. In the first session the test shell reported a quoting error after all six editor exits and timing records; the second session completed cleanly.

The [DirectWrite integration test](../tests/font-collection.cpp) compared localized names and face counts for all 233 families in this prefix. Output matched with caching on, with caching off and with the test executable renamed. The additional reference disappeared after releasing the device. Restart Paint after installing fonts during a session.

### Tool switching in Paint

We tested Paint EX 5.0.4 in an isolated copy of the installation on Fedora 44, a Core i7-7700HQ in power saver mode, Intel HD Graphics 630, DXVK 3.1.1 and a 1600 × 1000 virtual desktop inside Niri/Xwayland. The Tool Group palette stayed visible. Each launch opened the same 4096 × 3072 PNG. We used the [same patched Wine 11.4 build](../patches/paint-ui/README.md) throughout, with the property cache off, on, on, then off. These are comparisons within the fork.

- **Returning to the brush:** after a warm-up, we timed nine `E` → `B` cycles per launch. Across 18 returns per setting, median time from sending `B` to the toolbar icon changing was **666 → 303 ms**. The corresponding Tool Group pixels changed in **668 → 306 ms**. Per-launch medians for the icon were 667 and 643 ms off, 139 and 309 ms on. Switching the other way took 205 → 198 ms overall.
- **What changed:** in the same nine cycles, median read calls by Paint fell from 91,722 to 16,496. Linux reported zero bytes fetched from storage by Paint in each case. The cache avoids repeated round trips to wineserver and invalidates entries on changes, including writes from other processes.
- **Subsequent documents:** opening three more PNGs per session through the launcher took a median of 3.62 → 2.32 s from invocation to the new canvas. Closing a tab took 291 → 164 ms. The opening times overlapped (2.07–4.31 s off and 1.69–3.01 s on); CPU frequency varied during the runs. This small sample does not establish a general speedup for loading files.
- **Drawing:** median time from mouse down to a visible test stroke was 45.7 → 47.4 ms and Undo took 51.1 → 57.5 ms. Selecting another brush in the list and zooming showed no clear gain. The 940 × 680 canvas area and the tool palette matched pixel for pixel across all four runs after brush selection, zoom and fit. The test used mouse input and sampled visible pixels; it did not measure pen pressure or device latency.

On the **GeForce GTX 1050 Ti**, we repeated the test in the order on, off, on. DXVK logged device creation on the NVIDIA GPU each time. Median time to the brush icon was 129, 727 and 192 ms respectively (nine switches per launch). Opening the next PNG took 3.46, 3.61 and 3.88 s respectively. These three runs support the tool-switching result but show no consistent improvement in file loading. All three runs produced identical canvas and palette samples after brush selection, zoom and fit.

**Compatibility:** the [Win32 test](../tests/window-properties.c) exercises property changes from another process, 300 alternating writes and removals from another thread, integer atoms, long names and destroyed windows. We ran it with the modified pair, a stock server and modified client, and a modified server and stock client. Both mixed combinations passed and used the slower server path. The [installer test](../tests/paint-ui.sh) covers repeated installation, a failed second rename, invalid backups and restoring the original binaries without a download.

**Recovery:** in an offline copy of the installation we interrupted `--restore-ui` with SIGTERM after each rename in turn. Both times the installed pair matched its original checksums after rollback. We then removed both components, recovered them from the local backups and verified that another restore separated a deliberately hard-linked `wineserver` backup. A full repair from the cached Wine archive and a fresh `--paint-ui` also passed. The Paint executable, DXVK files, `dxvk.conf` and palette layout matched their initial checksums.

### First stroke after returning to a brush

We tested two per-launch settings in separate offline copies of Paint 5.0.4 on the same Core i7-7700HQ with the Wine property cache and Paint-local DXGI enabled. Tool Group stayed visible. The 1600 × 1000 virtual desktop displayed a 4096 × 3072 PNG. We verified `dxgi.maxFrameLatency = 1` in DXVK's effective configuration and `uclamp.min = 512` in the Paint thread's Linux scheduler diagnostics. The median sampled CPU frequency across cores after each cycle was about 900 MHz in all modes. Those samples do not capture the clock throughout a stroke.

Each run included 25 eraser-to-brush switches. About 28 ms after `B`, we pressed the mouse button, moved 260 screen pixels and released it. We measured time from `B` until more than 20 dark pixels appeared in a 50 × 12 region midway through the stroke, then checked that Undo cleared the region. This includes input scheduling and X11 sampling. Physical pen latency and monitor presentation remain unmeasured.

We used two launches per mode per GPU, in mirrored order. The figures below give the median and nearest-rank p95 in milliseconds for 50 strokes per mode. Results are listed in the order **default, DXVK queue limit, CPU clamp**.

- **Intel HD 630:** 128.0/148.0, 121.9/141.7 and 122.9/144.0 ms. Median zoom-to-fit took 36.5, 54.5 and 53.9 ms (12 samples per mode).
- **GeForce GTX 1050 Ti:** 127.6/147.4, 129.6/144.8 and 129.4/147.6 ms. Median zoom-to-fit took 47.7, 52.7 and 31.8 ms. The clamp's two per-run zoom-to-fit medians varied from 30.1 to 56.5 ms.

All 300 strokes and their Undo events reached the test thresholds. After settling, 299 strokes had 50 dark pixels in the sample; one Intel run with the queue limit had 26. The cause is unknown. Brush selection, zoom and fit screenshots matched across modes. Neither experiment improved the first stroke consistently across GPUs, so both settings remain unchanged.

**Follow-up on stroke coverage:** we ran another 240 mouse strokes across Intel and NVIDIA, once per GPU with the default queue and once with the queue limit. Each run shuffled 20 repetitions each of 0, 28 and 180 ms delays after `B`. We compared a 400 × 30 pixel strip with the actual blank canvas, which contained two slightly different shades. All 240 strokes covered the same 260 consecutive columns at red < 225, with 50 dark pixels in the middle sample. Undo returned the entire strip to its original pixels each time. We could not reproduce the earlier outlier. These screen samples cannot establish whether every motion event reached Paint.

### CPU affinity experiment

On the same laptop we temporarily pinned Paint’s main thread and wineserver’s main thread to the same logical CPU after the canvas opened. We left the other existing threads alone. Each GPU had one run with CPU 2 and one with CPU 3. Within each run we compared the default and pinned settings in four blocks (ABBA or BAAB), reversing the order between GPUs and runs. Each block included 12 `E` → `B` cycles with 140 ms pauses after each key, followed by six mouse strokes with the brush already selected. Timings below are pooled medians per setting.

- **Tool switching:** compared with default scheduling, pinning reduced the combined CPU time of Paint and wineserver during those cycles by 13–20% across the four runs. Median time to the brush icon fell by 1.4–6.4 ms. The CPU 2 tests also showed faster strokes, from 42.4 to 36.3 ms on Intel and 41.3 to 36.6 ms on NVIDIA.
- **CPU 3 follow-up:** strokes with the brush already selected took 36.2 → 35.7 ms on Intel and 32.7 → 37.2 ms on NVIDIA. Median Undo time rose from 30.3 to 41.6 ms on Intel and 29.1 to 40.8 ms on NVIDIA. Zoom took 32.8 → 33.7 and 34.0 → 30.8 ms respectively (16 samples per setting). For a separate set of strokes starting 28 ms after `B`, time from `B` to visible ink was 122.3 → 122.1 ms on Intel and 124.7 → 121.5 ms on NVIDIA. All 96 strokes covered 260 dark columns and Undo restored the sampled strip.

CPU frequency varied between blocks. The small tool-switching gains came with slower responses in some drawing and Undo tests. The launcher leaves CPU scheduling unchanged.

### Cold file cache

On an NVMe drive with Btrfs, we compared the login script from `cd385cf` with the version that also reads the Paint executable and five large DLLs. We used an isolated copy of Paint EX 5.0.4 and identified 30 local DLLs in its import table. Before each run we evicted only those 31 test files from the page cache with `POSIX_FADV_DONTNEED` and checked with `mincore` that no pages remained resident. Each result is the median of nine runs per version, alternating the order.

- The login job took 5.79 ms before and 87.09 ms after. It left 115.62 MiB of the 119.61 MiB test set in cache, up from zero.
- After the job finished, reading those files with `pread` in 256 KiB chunks took 76.97 ms before and 24.55 ms after. A separate test that mapped the files and touched one byte per 4 KiB page took 78.48 ms before and 17.47 ms after.

These tests time file access only. The host was still failing to create threads, so we could not measure the effect on time to canvas. Already cached files may see little benefit.

### Reducing idle CPU with DXVK

We tested the [optional DXGI build](../patches/paint-idle/README.md) in two ways on a 60 Hz Wine desktop. `DXVK_CSP_VBLANK=0` selects the original wait in the same DLL. The default uses a short final spin. All tests kept the original DXVK 3.1.1 x64 `d3d11.dll`.

**Paint EX 5.0.4, Intel HD 630:** four launches in separate offline copies on Fedora 44 (Core i7-7700HQ, Wine 11.4, 1600 × 1000 Niri/Xwayland desktop). We used the original wait, modified wait, modified wait, original wait. Each run opened the same 4096 × 3072 PNG with Tool Group visible and the Wine property cache enabled. After the canvas appeared, we waited 1.1 s and sampled Paint’s CPU time over five seconds with the pointer still. Linux reported 100 accounting ticks per second. We timed tool changes by polling X11 pixels about every 2 ms. We pooled the timings per mode and used nearest-rank percentiles.

- Median idle CPU fell from **46.2% to 8.0% of one logical CPU** (48.0 and 44.4% versus 8.4 and 7.6%). The separate wineserver used 5.1% and 5.4% respectively.
- After one warm-up cycle, Paint used **4.87 → 2.84 CPU-seconds** per 15 `E` → `B` cycles, including 140 ms pauses after each key. Elapsed time was similar (7.45 → 7.38 s). The CPU savings include those idle pauses.
- Across 30 returns per mode, the brush icon changed in 117.4 → 109.5 ms (median), with p95 of 166.5 → 139.1 ms. Per-launch medians overlapped (117.1 and 122.8 ms versus 105.3 and 121.2 ms). Clicking two brushes in the list took 82.5 → 85.9 ms and 78.7 → 93.4 ms (12 selections each per mode). Zoom took 32.2 → 37.6 ms. We found no consistent improvement in responsiveness. The canvas and palettes matched pixel for pixel after tool selection, zoom and fit. The mouse stroke and Undo checks passed throughout.

**GeForce GTX 1050 Ti:** we ran one pair before installation in a test copy and the reverse pair on fresh copies of the updated installation. Both pairs used the same DXGI and D3D11 binaries. DXVK logged device creation on NVIDIA in all four runs.

- Median Paint idle CPU fell from **48.7% to 11.2% of one logical CPU** (49.2 and 48.2% versus 11.0 and 11.4%). The separate wineserver used 6.5% and 7.1% respectively. Paint used 4.965 → 3.135 CPU-seconds per 15 cycles, with elapsed time of 7.37 → 7.51 s.
- The brush icon changed in 117.7 → 120.4 ms (median across 30 returns per mode). The p95 was 264.3 → 143.1 ms, but each p95 represents just the second-slowest sample. The zoom-to-fit check took 37.3 → 62.1 ms (12 samples per mode). Use this option for the CPU savings. The small samples and mixed response times do not establish a speedup for drawing.

**Compatibility checks:** with the optional DLL present, the previous `--wined3d` command mixed Wine’s D3D11 with the local DXGI and aborted on `DXGID3D10CreateDevice`. Wine 11.4 checks `*dxgi` before `dxgi` for libraries outside `system32`. The updated launcher requests built-ins for both keys. Paint loaded Wine’s own DXGI, opened the canvas and passed the tool, stroke and Undo checks, even with conflicting inherited overrides.

In a separate DXVK session we checked Redo, a new raster layer, text entry, and opening and closing three more documents. When launching Paint via Draw, we verified the loaded DLLs by hash: the manager used the original system DXGI and Paint used its local build. The grade dialog returned to the front after three forced overlaps without changing focus.

**Wait timing:** the [DXGI probe](../tests/vblank.cpp) warmed up for 30 calls, then timed 300 calls per run, alternating original, modified, modified, original. In two such series the median was 16.667 ms throughout, and p95 stayed within 16.667–16.669 ms. CPU use on the calling thread fell from 39.6–39.8% of one core to 0.4–0.8%. The modified wait had more variation at p99 (16.681–16.840 ms versus 16.668–16.672 ms). One of 1,200 modified waits exceeded 1.5 times the median (about 25 ms), compared with none of the original waits. With the probe renamed to `other.exe`, CPU stayed near 40%. This probe measures DXGI call intervals. It does not measure displayed frames or physical pen latency.

### Renderer and idle CPU

With Paint EX 5.0.4, Wine 11.4, a 1600 × 1000 virtual desktop at 60 Hz and llvmpipe, `perf` samples showed one thread spending much of its time in DXGI and high-resolution clock calls. DXVK 3.1.1 also logged `DxgiOutput::WaitForVBlank: Inaccurate`. WineD3D can avoid this busy wait. The launcher offers it per session with `--wined3d`.

Alternated DXVK and WineD3D three times each, opening the same 3840 × 2160 PNG. The measurements below are medians. The optional wineserver service was simulated by keeping the bundled server running in the sandbox.

- **Idle CPU:** after the canvas appeared, waited 1.5 s, then sampled process CPU time over four seconds with the pointer stationary. Paint used 50.24% of one core with DXVK and 12.50% with WineD3D. The separate wineserver process used 9.50% with either renderer.
- **Canvas visible:** 18.14 s and 18.08 s respectively, including the grade dialog. The difference falls within run-to-run variation.
- **Eraser to brush, Tool Group visible:** 213 ms and 216 ms respectively. Each run included one warm-up and seven measured switches. Changing the visible palette tab had a much larger effect.
- **Functional check:** drew a stroke, undid and redid it with WineD3D. Three PNGs supplied as a mix of absolute and relative paths opened in separate tabs. The Save As dialog remained visible after the main window was raised. Saved a `.clip` from Paint, then generated its preview.

### Hardware test: Intel and NVIDIA

We ran a copy of Paint EX 5.0.4 with Wine 11.4 in a private Niri/Xwayland session inside Weston (1600 × 1000, 60 Hz). GLX reported hardware acceleration on Intel HD Graphics 630 with Mesa 26.3.2. When both GPUs were available, the DXVK log showed device creation on the GeForce GTX 1050 Ti (driver 580.196.07). With `--wined3d`, the process loaded Wine's `wined3d.dll`. This 2D test checks device selection and process CPU usage. It does not measure 3D performance or pen latency.

With the same two-layer `.clip` open, we waited 1.5 seconds after the canvas appeared and measured Paint's CPU time for about four seconds with the pointer still. In the first completed sample for each renderer, Paint used 48.9% of one core with DXVK and 11.1% with WineD3D. These figures exclude wineserver. The test host also had intermittent process creation failures, and one DXVK relaunch did not show the main window within 64 seconds. We could not establish a reliable difference in startup or brush switching times on this system.

### Original vs. fork thumbnail test

We ran the shipped Linux thumbnailers from [upstream `868d022`](https://github.com/parka6060/CSPenguin-Installer/tree/868d022adfdc3740449241f4721debbf4b1b1426) and [this fork `5f2c010`](https://github.com/willyouallow/CSPenguin-Installer/tree/5f2c010c449bf41fb1e3cc5afaa6aebbaa606d4b) on the same synthetic `.clip` fixture. It used the `CanvasPreview` database layout and a solid 1024 × 576 RGB preview from [the test suite](../tests/thumbnailer.py). After one warm-up each, we reversed the order every round for 31 rounds on a single CPU. Median time including process startup and output was 10.34 ms and 3.31 ms respectively. The decoded 256 × 144 images matched pixel for pixel. This measures file manager previews; Paint opens the drawing separately.

### Launcher, previews and updates

Compared with `5381c8a` on the same machine:

- **Path preparation:** one relative path took 119.86 → 2.61 ms, eight took 952.70 → 2.98 ms. One absolute path stayed near 2 ms. Medians of seven runs after a warm-up, comparing the resulting argument lists before starting Paint. For custom drives the launcher calls `winepath` once, preserving the order and boundaries of the selected files.
- **Window events:** in a private Xwayland session, moved a nested dialog 250 times and raised its parent. Instrumenting the helper's stacking checks over three runs counted 262 window-tree queries per run before batching and 13–14 afterwards. The regression test also unmaps and remaps a dialog during the drag and checks focus and button events.
- **CLIP thumbnails:** on the 3840 × 2160 drawing saved by Paint, the shipped binaries produced byte-identical 256 × 144 PNGs. Over 31 alternating runs on one CPU, median runtime fell from 13.76 to 4.91 ms and peak resident memory from 13.3 to 4.9 MiB. With a synthetic 4096 × 4096 RGB preview (13 runs), runtime fell from 331.6 to 51.5 ms and peak resident memory from 116.9 to 4.8 MiB. These timings include process startup and writing the output. The dimensions of a document and its embedded preview can differ substantially.
- **Repeat `--update`:** 1.400 → 0.243 s (nine timed runs per version, warm local checkout and wineserver, no downloads, `systemctl` stubbed). The installer applies registry settings in a single import and skips redundant desktop cache refreshes. Changed DLL overrides, service values and font substitutions were checked with Wine's `reg query` on a disposable prefix.
- **Special characters in paths:** the [template tests](../tests/paths.py) use fake Wine to check dollar signs, quotes, backticks, backslashes, percent signs and control characters without executing the path text as shell code. Gio launches the generated desktop commands and actions; the desktop and systemd validators check their syntax. An update repairs the previous stock thumbnailer entry but preserves custom entries. Relative files in a physical directory ending with a newline now use `winepath` even when entered through a differently named symlink. These are launcher checks, not tests inside CSP.

### Opening another drawing and moving dialogs

Compared the generated scripts with `73dfc49` on a private Xwayland display under Weston with Pixman. These tests used synthetic windows matching Paint's X11 properties. The host failed to create threads during the separate Paint launch tests, so we have no new measurements of time to canvas, brush switching or the first stroke.

- **Moving a dialog:** moved a nested dialog 250 times at 4 ms intervals, then raised the main window and checked that both dialogs returned to the front. We counted the helper's stacking queries from startup through the final restack. Over three runs per version, a single launch went from 255–256 queries to 6–7. With two overlapping launches, the combined count went from 509–510 to 6–7. The helper skips repeated moves when the neighboring window stays the same. On filesystems that support `flock`, only one helper per application at a time connects to X11 for that installation.
- **Separate windows:** used `xprop` and `wmctrl` with two fullscreen windows belonging to the same test process. The old launcher sent the request to leave fullscreen to the existing window in both runs. The updated launcher sent it to the new window in both runs. We also checked that the virtual desktop helper exits after switching to native windows, including when the window manager adds a frame.

## What to test first

1. **Protect existing work.** Use disposable copies. Compare drawings, brushes, settings, unrelated Wine prefixes and KWin rules before and after updates, interrupted installs and removal. Check downloaded files against trusted releases before running them.
2. **Get to a usable canvas.** Finish setup on clean systems, then test an upgrade. Check both launchers, time the first and second launches, open a drawing, save a copy and reopen it. Repeat with a cloud download separately.
3. **Test real desktops and devices.** Start with KDE Plasma and Mint Cinnamon. Try menus after restoring the window, reconnect a display, then alternate pen, touch and mouse. Test drawing and 3D layers on hardware GPUs.
4. **Check connected and export workflows.** Test sign-in, an ASSETS download and a cloud round trip separately. Play back timelapse and animation exports at default and custom frame rates.

## Installation safety and data retention

- Unrelated KWin rules lost during uninstall: **Open** [#136](https://github.com/parka6060/CSPenguin-Installer/issues/136). Reported Wine version conflicts after enabling pre-warm and unexpected removal of another Wine installation: **Closed** [#128](https://github.com/parka6060/CSPenguin-Installer/issues/128).
- Failed package transaction followed by loss of display output; cause unclear: **Open** [#47](https://github.com/parka6060/CSPenguin-Installer/issues/47).
- Download checksum request: **Open** [#54](https://github.com/parka6060/CSPenguin-Installer/issues/54). Scanner alerts on graphics libraries, still unclassified: **Open** [#126](https://github.com/parka6060/CSPenguin-Installer/issues/126).
- Brushes or workspace changes missing after restart: **Open** [#122](https://github.com/parka6060/CSPenguin-Installer/issues/122). Locating and restoring materials and settings: **Closed** [#89](https://github.com/parka6060/CSPenguin-Installer/issues/89).

## Downloads and setup

- Manual dependencies on NixOS: **Open** [#96](https://github.com/parka6060/CSPenguin-Installer/issues/96). Package hooks and Wine package conflicts: **Closed** [#3](https://github.com/parka6060/CSPenguin-Installer/issues/3), [#13](https://github.com/parka6060/CSPenguin-Installer/issues/13).
- Wine or Winetricks download failures: **Open** [#23](https://github.com/parka6060/CSPenguin-Installer/issues/23) · **Closed** [#6](https://github.com/parka6060/CSPenguin-Installer/issues/6).
- Downloads stopping before setup, including missing size headers and transfer errors: **Open** [#28](https://github.com/parka6060/CSPenguin-Installer/issues/28) · **Closed** [#12](https://github.com/parka6060/CSPenguin-Installer/issues/12), [#16](https://github.com/parka6060/CSPenguin-Installer/issues/16), [#52](https://github.com/parka6060/CSPenguin-Installer/issues/52).
- Older installers failing by URL or from the download cache: **Open** [#37](https://github.com/parka6060/CSPenguin-Installer/issues/37), [#74](https://github.com/parka6060/CSPenguin-Installer/issues/74) · **Closed** [#57](https://github.com/parka6060/CSPenguin-Installer/issues/57). Some users got past setup with a local installer and still had launch problems.
- Tiny, blank or unusable setup windows: **Open** [#27](https://github.com/parka6060/CSPenguin-Installer/issues/27), [#49](https://github.com/parka6060/CSPenguin-Installer/issues/49) · **Closed** [#25](https://github.com/parka6060/CSPenguin-Installer/issues/25). Check display scaling and font libraries separately.
- WebView2 or CSP setup stalls, crashes or never appears: **Open** [#50](https://github.com/parka6060/CSPenguin-Installer/issues/50) · **Closed** [#40](https://github.com/parka6060/CSPenguin-Installer/issues/40), [#82](https://github.com/parka6060/CSPenguin-Installer/issues/82). WebView2 title only, no symptoms supplied: **Open** [#124](https://github.com/parka6060/CSPenguin-Installer/issues/124).

## Wine prefix and runtime dependencies

- Prefix initialization failures: **Open** [#38](https://github.com/parka6060/CSPenguin-Installer/issues/38), [#75](https://github.com/parka6060/CSPenguin-Installer/issues/75), [#121](https://github.com/parka6060/CSPenguin-Installer/issues/121) · **Closed** [#139](https://github.com/parka6060/CSPenguin-Installer/issues/139). Check for the 32-bit loader and libraries even on 64-bit systems.
- Wine cannot load `kernel32.dll`: **Open** [#91](https://github.com/parka6060/CSPenguin-Installer/issues/91), [#123](https://github.com/parka6060/CSPenguin-Installer/issues/123). The latter has an empty description; comments identify the prefix step and suggest checking which Wine starts it.
- Missing build or extraction tools, including `cabextract` and `zstd`: **Open** [#35](https://github.com/parka6060/CSPenguin-Installer/issues/35) · **Closed** [#1](https://github.com/parka6060/CSPenguin-Installer/issues/1), [#22](https://github.com/parka6060/CSPenguin-Installer/issues/22), [#66](https://github.com/parka6060/CSPenguin-Installer/issues/66), [#69](https://github.com/parka6060/CSPenguin-Installer/issues/69).
- Visual C++ runtime failures, including exits with status 130: **Open** [#68](https://github.com/parka6060/CSPenguin-Installer/issues/68), [#100](https://github.com/parka6060/CSPenguin-Installer/issues/100) · **Closed** [#33](https://github.com/parka6060/CSPenguin-Installer/issues/33), [#51](https://github.com/parka6060/CSPenguin-Installer/issues/51), [#62](https://github.com/parka6060/CSPenguin-Installer/issues/62).
- DXVK download failure: **Open** [#78](https://github.com/parka6060/CSPenguin-Installer/issues/78). Other runtime step failures with limited detail: **Closed** [#24](https://github.com/parka6060/CSPenguin-Installer/issues/24), [#102](https://github.com/parka6060/CSPenguin-Installer/issues/102).
- Finding the right `winecfg`, applying DPI and drive changes: **Open** [#53](https://github.com/parka6060/CSPenguin-Installer/issues/53) · **Closed** [#20](https://github.com/parka6060/CSPenguin-Installer/issues/20), [#103](https://github.com/parka6060/CSPenguin-Installer/issues/103).

## Startup and shutdown

- No window or a very long wait: **Open** [#36](https://github.com/parka6060/CSPenguin-Installer/issues/36), [#45](https://github.com/parka6060/CSPenguin-Installer/issues/45), [#60](https://github.com/parka6060/CSPenguin-Installer/issues/60) · **Closed** [#14](https://github.com/parka6060/CSPenguin-Installer/issues/14), [#93](https://github.com/parka6060/CSPenguin-Installer/issues/93), [#130](https://github.com/parka6060/CSPenguin-Installer/issues/130), [#137](https://github.com/parka6060/CSPenguin-Installer/issues/137). Some windows eventually appeared. Compare font sets, caches and XWayland availability before attributing a delay to graphics initialization.
- Launch exits, blank windows or CLIP STUDIO opens but Paint does not: **Open** [#30](https://github.com/parka6060/CSPenguin-Installer/issues/30), [#88](https://github.com/parka6060/CSPenguin-Installer/issues/88) · **Closed** [#9](https://github.com/parka6060/CSPenguin-Installer/issues/9), [#48](https://github.com/parka6060/CSPenguin-Installer/issues/48), [#67](https://github.com/parka6060/CSPenguin-Installer/issues/67).
- Blocking operating system warning after reboot: **Open** [#120](https://github.com/parka6060/CSPenguin-Installer/issues/120).
- Pre-warm service setup or restart failures: **Closed** [#10](https://github.com/parka6060/CSPenguin-Installer/issues/10), [#94](https://github.com/parka6060/CSPenguin-Installer/issues/94). Background updater still running after exit: **Open** [#85](https://github.com/parka6060/CSPenguin-Installer/issues/85).

## Windows, menus and displays

- Missing dropdowns, menus closing immediately or a white canvas behind them: **Open** [#17](https://github.com/parka6060/CSPenguin-Installer/issues/17), [#29](https://github.com/parka6060/CSPenguin-Installer/issues/29), [#106](https://github.com/parka6060/CSPenguin-Installer/issues/106) · **Closed** [#2](https://github.com/parka6060/CSPenguin-Installer/issues/2).
- Paint stays behind other windows: **Open** [#21](https://github.com/parka6060/CSPenguin-Installer/issues/21), [#64](https://github.com/parka6060/CSPenguin-Installer/issues/64) · **Closed** [#77](https://github.com/parka6060/CSPenguin-Installer/issues/77). Test main window focus and popup visibility together when changing KWin rules.
- Blank helper windows or extra taskbar entries after restore: **Open** [#59](https://github.com/parka6060/CSPenguin-Installer/issues/59), [#84](https://github.com/parka6060/CSPenguin-Installer/issues/84). Users report that closing these can disable dialogs.
- Gaps, clipping or the wrong height when maximized: **Open** [#43](https://github.com/parka6060/CSPenguin-Installer/issues/43), [#63](https://github.com/parka6060/CSPenguin-Installer/issues/63), [#107](https://github.com/parka6060/CSPenguin-Installer/issues/107), [#111](https://github.com/parka6060/CSPenguin-Installer/issues/111).
- Floating palettes that cannot be moved or command bar actions switching displays: **Open** [#76](https://github.com/parka6060/CSPenguin-Installer/issues/76), [#117](https://github.com/parka6060/CSPenguin-Installer/issues/117).
- Lost clicks or shifted coordinates after unlocking, sleep or a display change: **Open** [#90](https://github.com/parka6060/CSPenguin-Installer/issues/90), [#140](https://github.com/parka6060/CSPenguin-Installer/issues/140) · **Closed** [#72](https://github.com/parka6060/CSPenguin-Installer/issues/72) (stylus scaling across monitors).

## Pen, touch and mouse

- Tablet detection, Wintab and missing pressure: **Open** [#71](https://github.com/parka6060/CSPenguin-Installer/issues/71), [#129](https://github.com/parka6060/CSPenguin-Installer/issues/129) · **Closed** [#4](https://github.com/parka6060/CSPenguin-Installer/issues/4), [#8](https://github.com/parka6060/CSPenguin-Installer/issues/8), [#11](https://github.com/parka6060/CSPenguin-Installer/issues/11), [#15](https://github.com/parka6060/CSPenguin-Installer/issues/15).
- Pressure depends on launch order or a second start: **Open** [#87](https://github.com/parka6060/CSPenguin-Installer/issues/87), [#97](https://github.com/parka6060/CSPenguin-Installer/issues/97). Compare direct Paint launch with opening CLIP STUDIO first.
- Canvas freezes with a pen, misses transform clicks or stops accepting the mouse: **Open** [#70](https://github.com/parka6060/CSPenguin-Installer/issues/70), [#101](https://github.com/parka6060/CSPenguin-Installer/issues/101), [#114](https://github.com/parka6060/CSPenguin-Installer/issues/114).
- Stroke stabilization, gaps and lasso fill lag at corners: **Open** [#113](https://github.com/parka6060/CSPenguin-Installer/issues/113), [#134](https://github.com/parka6060/CSPenguin-Installer/issues/134).
- Pen barrel rotation: **Open** [#125](https://github.com/parka6060/CSPenguin-Installer/issues/125). Two-finger panning and distinguishing pen from touch: **Open** [#135](https://github.com/parka6060/CSPenguin-Installer/issues/135). Check pan, zoom and rotation independently.

## Fonts, drawing and performance

- Missing interface text or CJK glyphs in brush names: **Open** [#99](https://github.com/parka6060/CSPenguin-Installer/issues/99), [#118](https://github.com/parka6060/CSPenguin-Installer/issues/118) · **Closed** [#5](https://github.com/parka6060/CSPenguin-Installer/issues/5). Check both 32-bit and 64-bit FreeType dependencies.
- Rotated or circular text disappearing: **Closed** [#34](https://github.com/parka6060/CSPenguin-Installer/issues/34), [#46](https://github.com/parka6060/CSPenguin-Installer/issues/46). One user confirmed that both rendered after an update. Circular text still needs testing in this fork.
- Invisible Smart Shape controls in CSP 5: **Open** [#26](https://github.com/parka6060/CSPenguin-Installer/issues/26), [#112](https://github.com/parka6060/CSPenguin-Installer/issues/112).
- Flicker, blank canvases or crashes while editing 3D layers: **Closed** [#41](https://github.com/parka6060/CSPenguin-Installer/issues/41), [#44](https://github.com/parka6060/CSPenguin-Installer/issues/44).
- Idle CPU use and drawing stutter: **Open** [#58](https://github.com/parka6060/CSPenguin-Installer/issues/58). Brush list loading and eraser-to-brush lag: **Open** [#86](https://github.com/parka6060/CSPenguin-Installer/issues/86), [#110](https://github.com/parka6060/CSPenguin-Installer/issues/110).

## Files and desktop integration

- Save As, Save Duplicate or export fails for cloud downloads: **Open** [#80](https://github.com/parka6060/CSPenguin-Installer/issues/80). The reporter said saving worked after a fresh install from an upstream test branch. Existing downloads and upgrades still need testing. Similar file dialog trouble without a stated cloud connection: **Closed** [#92](https://github.com/parka6060/CSPenguin-Installer/issues/92).
- Missing `.clip` previews in Nemo: **Open** [#138](https://github.com/parka6060/CSPenguin-Installer/issues/138). Missing previews in Dolphin: **Closed** [#81](https://github.com/parka6060/CSPenguin-Installer/issues/81).
- Missing desktop entry directory or application icon: **Closed** [#7](https://github.com/parka6060/CSPenguin-Installer/issues/7), [#39](https://github.com/parka6060/CSPenguin-Installer/issues/39).
- Copying images from Paint into another app: **Open** [#42](https://github.com/parka6060/CSPenguin-Installer/issues/42). Screen sharing client crashes while Paint keeps running: **Open** [#108](https://github.com/parka6060/CSPenguin-Installer/issues/108).

## Sign-in, ASSETS and cloud

- Google sign-in (title only): **Open** [#116](https://github.com/parka6060/CSPenguin-Installer/issues/116). Account and license dialog sign-in problems: **Closed** [#61](https://github.com/parka6060/CSPenguin-Installer/issues/61), [#79](https://github.com/parka6060/CSPenguin-Installer/issues/79).
- Repeated sign-in prompts on cloud access: **Open** [#98](https://github.com/parka6060/CSPenguin-Installer/issues/98). Missing launcher elements in version 2: **Open** [#109](https://github.com/parka6060/CSPenguin-Installer/issues/109).
- Browser handoff and in-app ASSETS download buttons: **Open** [#55](https://github.com/parka6060/CSPenguin-Installer/issues/55), [#56](https://github.com/parka6060/CSPenguin-Installer/issues/56). Check that the material actually arrives in Paint.
- Cloud backup, missing materials, screen color picker and communication between the two apps: **Open** [#104](https://github.com/parka6060/CSPenguin-Installer/issues/104). The reporter still saw the communication problem after the material and picker issues cleared.

## Animation, video and color

- Unplayable MP4 files or stalled timelapse export: **Open** [#18](https://github.com/parka6060/CSPenguin-Installer/issues/18) · **Closed** [#32](https://github.com/parka6060/CSPenguin-Installer/issues/32). Visible compression artifacts: **Open** [#65](https://github.com/parka6060/CSPenguin-Installer/issues/65).
- Timeline fails to update and export crashes: **Open** [#83](https://github.com/parka6060/CSPenguin-Installer/issues/83).
- Canvas color profiles and missing export dialog: **Closed** [#132](https://github.com/parka6060/CSPenguin-Installer/issues/132). The reporter found the profile setting; the dialog question remained.

## Compatibility and project requests

- CSP 4.0.3 compatibility: **Open** [#19](https://github.com/parka6060/CSPenguin-Installer/issues/19). Users reported success with that release. This fork targets 4.x and 5.x; earlier versions are experimental.
- XDG prefix location, parallel installs and custom directories: **Open** [#105](https://github.com/parka6060/CSPenguin-Installer/issues/105), [#115](https://github.com/parka6060/CSPenguin-Installer/issues/115). Bottles integration: **Open** [#119](https://github.com/parka6060/CSPenguin-Installer/issues/119).
- Project license discussion: **Open** [#95](https://github.com/parka6060/CSPenguin-Installer/issues/95).
