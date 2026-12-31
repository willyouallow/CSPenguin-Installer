# Paint idle CPU on DXVK 3.1.1

This directory contains an **altered x86-64 build** of [DXVK v3.1.1](https://github.com/doitsujin/dxvk/releases/tag/v3.1.1) for CSPenguin. The only source change is [inside `DxgiOutput::WaitForVBlank`](csp-vblank.patch). DXVK estimates the next refresh from the monitor mode and performance counter. For the last part of each wait it normally polls the clock. The modified code sleeps until about 200 µs before the same deadline and checks the clock for the remaining interval. A late wakeup returns immediately. If the system delay function is unavailable or fails, DXVK handles the remaining wait. Other DXVK sleep calls are unchanged.

## Scope and rollback

Close Paint. From the checkout root run `./install.sh --paint-idle`. If the installer reports an older launcher, run `./install.sh --update` first so the WineD3D shortcut also overrides a local DXGI file. The idle option installs `dxgi.dll` alongside `CLIPStudioPaint.exe`. It checks the hashes of the original x64 DXVK 3.1.1 pair in `system32` and refuses to overwrite an existing custom DLL. It leaves the system libraries, the manager directory, `dxvk.conf` and registry alone. DXVK passes private C++ objects between DXGI and D3D11; do not mix DXVK versions.

To compare both waits with the same DLL, exit Paint and launch once with `DXVK_CSP_VBLANK=0 ~/.local/share/cspenguin/csp-launch.sh`. This setting applies at process startup. The patch recognizes only `CLIPStudioPaint.exe` and `CLIPStudio.exe`. The installer places the file only in Paint’s directory. The manager does not need it to launch Paint via Draw.

To return to the original library, close Paint and run `./install.sh --restore-idle`. Do this **before changing DXVK or reinstalling CSP**. Removal works offline, even if the system DXVK files have already changed. Standard updates leave this optional file in place. The WineD3D launcher uses Wine’s built-in DXGI instead.

## Source and build

The included build used Fedora 44, GCC 16.2.1 (MinGW-w64 x86-64, POSIX), Meson 1.11.2, Ninja 1.11.1 and glslang 16.2.0. The local build uses MSVCRT and the release uses UCRT. With the cross compiler and `glslangValidator` on `PATH`, run the following in a fresh build directory, setting `patch_dir` to this directory:

```bash
git clone --branch v3.1.1 --depth 1 https://github.com/doitsujin/dxvk.git dxvk
test "$(git -C dxvk rev-parse HEAD)" = b1a1c99ab52b687cf950d62c88bc2fa316b41663 || exit 1
git -C dxvk submodule update --init --recursive
git -C dxvk apply "$patch_dir/csp-vblank.patch"
meson setup build dxvk --cross-file "$PWD/dxvk/build-win64.txt" \
  --buildtype release --strip -Db_ndebug=if-release -Dbuild_id=false \
  -Denable_d3d8=false -Denable_d3d9=false -Denable_d3d10=false -Denable_d3d11=false \
  --wrap-mode=nodownload
ninja -j3 -C build src/dxgi/dxgi.dll
x86_64-w64-mingw32-strip --strip-all -o dxgi.dll build/src/dxgi/dxgi.dll
```

Build timestamps and toolchains can change the digest. Only the supplied build is accepted by the installer. Test custom builds in a disposable Wine prefix with the matching D3D11 version. In a separate test folder, compile [the timing probe](../../tests/vblank.cpp) with `x86_64-w64-mingw32-g++ -O2 -static -std=c++17 -o CLIPStudioPaint.exe vblank.cpp -ldxgi` and put the test DLL beside it. Never overwrite Paint. Compare `DXVK_CSP_VBLANK=0` and `1` and repeat with a different executable name. The probe measures wait intervals and CPU time on the calling thread. It does not measure frames displayed, pen latency or power consumption.

DXVK is distributed under the [zlib/libpng license](LICENSE). This directory also carries notices for libdisplay-info, dxbc-spirv, OpenVR, the Vulkan and SPIR-V headers and MinGW-w64. Keep these notices with redistributions.
