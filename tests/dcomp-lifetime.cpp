// Build with MinGW -static -ldcomp -ld3d11. Use the adjacent native dcomp.dll
// in an isolated prefix: run with "off" by default, then CSP_DCOMP_LOG=1 and "on".
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <dcomp.h>
#include <sys/stat.h>
#include <cerrno>
#include <cstdio>
#include <cstring>

#define CHECK(expr) do { if (!(expr)) { \
    std::fprintf(stderr, "line %d: %s failed\n", __LINE__, #expr); return 1; \
} } while (0)

static int exercise_device()
{
    HWND hwnd = CreateWindowW(L"STATIC", L"", WS_POPUP, 0, 0, 1, 1,
                              nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    CHECK(hwnd);
    ID3D11Device *d3d;
    IDCompositionDesktopDevice *device;
    CHECK(SUCCEEDED(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
        D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION, &d3d, nullptr, nullptr)));
    CHECK(SUCCEEDED(DCompositionCreateDevice2(d3d, __uuidof(IDCompositionDesktopDevice),
                                              reinterpret_cast<void **>(&device))));
    D3D11_TEXTURE2D_DESC desc = {};
    desc.Width = desc.Height = desc.ArraySize = desc.MipLevels = desc.SampleDesc.Count = 1;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET;
    ID3D11Texture2D *content[2];

    IDCompositionTarget *target[2];
    IDCompositionVisual2 *child[2];
    for (int i = 0; i < 2; ++i) {
        IDCompositionVisual2 *root;
        CHECK(SUCCEEDED(device->CreateTargetForHwnd(hwnd, i, &target[i])));
        CHECK(SUCCEEDED(device->CreateVisual(&root)));
        CHECK(SUCCEEDED(device->CreateVisual(&child[i])));
        CHECK(SUCCEEDED(d3d->CreateTexture2D(&desc, nullptr, &content[i])));
        CHECK(SUCCEEDED(child[i]->SetContent(content[i])));
        CHECK(SUCCEEDED(root->AddVisual(child[i], TRUE, nullptr)));
        CHECK(SUCCEEDED(target[i]->SetRoot(root)));
        CHECK(root->Release() == 1);
    }

    d3d->Release();
    // Only the device keeps target 0 alive.
    CHECK(target[0]->Release() == 1);
    CHECK(SUCCEEDED(device->Commit()));
    CHECK(device->Release() == 0);
    CHECK(child[0]->Release() == 0);
    CHECK(content[0]->Release() == 0);

    // Target 1 and its tree must survive the device until the caller releases it.
    child[1]->AddRef();
    CHECK(child[1]->Release() == 2);
    CHECK(target[1]->Release() == 0);
    CHECK(child[1]->Release() == 0);
    CHECK(content[1]->Release() == 0);
    DestroyWindow(hwnd);
    return 0;
}

int main(int argc, char **argv)
{
    if (argc == 2 && !std::strcmp(argv[1], "child")) return exercise_device();
    if (argc != 2 || (std::strcmp(argv[1], "off") && std::strcmp(argv[1], "on"))) return 2;
    const char *path = "C:\\dcomp-csp.log";
    struct _stat64 before = {}, after = {};
    bool existed = _stat64(path, &before) == 0;
    CHECK(existed || errno == ENOENT);

    // Inspect the log after normal process exit, independent of CRT buffering.
    WCHAR exe[MAX_PATH], command[] = L"lifetime.exe child";
    DWORD length = GetModuleFileNameW(nullptr, exe, MAX_PATH), code;
    CHECK(length && length < MAX_PATH);
    STARTUPINFOW startup = {};
    startup.cb = sizeof(startup);
    PROCESS_INFORMATION child = {};
    CHECK(CreateProcessW(exe, command, nullptr, nullptr, TRUE, 0, nullptr, nullptr, &startup, &child));
    CloseHandle(child.hThread);
    CHECK(WaitForSingleObject(child.hProcess, 30000) == WAIT_OBJECT_0);
    CHECK(GetExitCodeProcess(child.hProcess, &code) && !code);
    CloseHandle(child.hProcess);

    if (!std::strcmp(argv[1], "on")) {
        FILE *log = std::fopen(path, "rb");
        CHECK(log);
        CHECK(_fseeki64(log, existed ? before.st_size : 0, SEEK_SET) == 0);
        char line[256];
        bool found = false;
        while (std::fgets(line, sizeof(line), log)) {
            if (std::strstr(line, "[dcomp] Device::Commit")) { found = true; break; }
        }
        std::fclose(log);
        CHECK(found);
    } else if (existed) {
        CHECK(_stat64(path, &after) == 0 && after.st_size == before.st_size);
    } else {
        CHECK(_stat64(path, &after) == -1 && errno == ENOENT);
    }
    std::printf("ok: target and visual lifetimes, logging %s\n", argv[1]);
    return 0;
}
