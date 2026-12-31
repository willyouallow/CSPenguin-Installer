# Paint window properties on Wine 11.4

Paint repeatedly asks Wine for the same window properties while drawing the Tool Group palette. The two x86-64 Linux binaries in this folder are an optional build of Wine 11.4. Run `./install.sh --paint-ui` from the repository root after installing Paint. Close Wine applications first. If the pre-warm service is running, log out and back in to load the new server. `./install.sh --restore-ui` restores the original pair offline.

The installer checks for glibc 2.38 or newer and the exact bundled files. It saves `bin/wineserver.csp-stock` and `lib/wine/x86_64-unix/win32u.so.csp-stock` in the Wine directory. A full Wine replacement also replaces that directory. Run `--paint-ui` again after a Wine repair if needed.

`--restore-ui` can recover either or both missing or empty files from verified backups, including installations with the Wine libraries under `lib64`. It also separates a working file from its backup if a previous failed install left them hard-linked. It refuses to overwrite unrecognized builds. Use `bash debug.sh --paint` to check the pair, backups and running pre-warm service.

Both operations roll back interrupted replacements on HUP, INT and TERM. If rollback detects another edit, it preserves the edit and prints the recovery directory. Avoid editing files during installation: on systems without `mv --exchange`, another writer can still replace a file between the last check and the rename. Power loss and SIGKILL can interrupt the pair between renames.

## How it works

- Only `CLIPStudioPaint.exe` caches results, and only for its own windows with full handles. Set `CSP_PROP_CACHE=0` before starting Paint to disable caching. Other processes still use the standard request path.
- A thread gets 128 slots on first use, released at thread exit. Each entry holds the shared window object ID, an integer atom or a copy of up to 48 UTF-16 code units, a value and a generation number. Reusing an HWND does not reuse the object ID. Errors, long names and foreign windows go through Wine's server.
- The server reserves eight bytes after the session's handle array. It increments the generation on property writes, removals and global atom allocation or release. This includes changes made by other processes. A cache hit requires a matching generation and key. No timer or polling is involved.
- A client requests the generation as optional reply data. The fixed Wine 11.4 request and reply layouts are unchanged. A stock client never asks for this data. A stock server never supplies it, so no entry is populated. The client reads the extra shared field only after receiving a generation.

## Source and build

Modified December 31, 2026 for CSPenguin. Wine and these modifications are licensed under the [GNU LGPL 2.1 or later](COPYING.LIB). The [source download](https://github.com/willyouallow/CSPenguin-Installer/releases/tag/wine-ui-11.4-1) provides the complete Wine 11.4 source archive. Apply [wine-11.4.patch](wine-11.4.patch) using [build.sh](build.sh). The script also accepts the [WineHQ archive](https://dl.winehq.org/wine/source/11.x/wine-11.4.tar.xz) and verifies its SHA-256 before extraction.

The shipped build used Fedora 44, Clang and LLD 22.1.8. Use Wine's build dependencies, including Linux headers with NTSync, FreeType, Fontconfig, EGL and Vulkan development files. Building does not start Wine or install anything into a prefix.

```bash
cd patches/paint-ui
CC=clang CXX=clang++ ./build.sh /path/to/wine-11.4.tar.xz
```

The installer accepts only the pinned binary pair, including in a checkout. To test a custom build, copy `wineserver` to `bin/` and `win32u.so` to `lib/wine/x86_64-unix/` in a separate copy of the bundled Wine runtime. Use a disposable prefix and private display. From a separate test directory, build [the Win32 test](../../tests/window-properties.c) as `CLIPStudioPaint.exe` with `x86_64-w64-mingw32-gcc -std=c11 -O2 -DUNICODE -static -o CLIPStudioPaint.exe window-properties.c -luser32`. Never overwrite the editor. Repeat under another executable name, with caching disabled and with each stock component individually.
