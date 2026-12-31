// MinGW -O2 -static -ld3d11. Run with the native shim in a disposable prefix.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <dcomp.h>
#include <cstdio>

#define CHECK(expr) do { if (!(expr)) { \
    std::fprintf(stderr, "line %d: %s failed\n", __LINE__, #expr); return 1; \
} } while (0)

static HANDLE start;
static ID3D11Device *d3d;
static decltype(&DCompositionCreateDevice2) create;

static DWORD WINAPI worker(void *)
{
    CHECK(WaitForSingleObject(start, 5000) == WAIT_OBJECT_0);
    for (int i = 0; i < 128; ++i) {
        IDCompositionDesktopDevice *device;
        CHECK(SUCCEEDED(create(d3d, __uuidof(IDCompositionDesktopDevice), (void **)&device)));
        CHECK(SUCCEEDED(device->Commit()));
        CHECK(!device->Release());
    }
    return 0;
}

int main()
{
    CHECK(SUCCEEDED(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
        D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION, &d3d, nullptr, nullptr)));
    IDXGIDevice *dxgi;
    IDXGIAdapter *adapter;
    IDXGIFactory2 *factory;
    CHECK(SUCCEEDED(d3d->QueryInterface(IID_PPV_ARGS(&dxgi))));
    CHECK(SUCCEEDED(dxgi->GetAdapter(&adapter)));
    CHECK(SUCCEEDED(adapter->GetParent(IID_PPV_ARGS(&factory))));
    auto table = *reinterpret_cast<void ***>(factory);
    auto legacy = table[10], hwnd = table[15], composition = table[24];
    MEMORY_BASIC_INFORMATION before, after;
    CHECK(VirtualQuery(table + 24, &before, sizeof(before)));
    start = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    CHECK(start);
    HANDLE threads[12];
    for (auto &thread : threads) {
        thread = CreateThread(nullptr, 0, worker, nullptr, 0, nullptr);
        CHECK(thread);
    }
    auto dll = LoadLibraryW(L"dcomp.dll");
    CHECK(dll);
    create = reinterpret_cast<decltype(create)>(GetProcAddress(dll, "DCompositionCreateDevice2"));
    CHECK(create && SetEvent(start));
    CHECK(WaitForMultipleObjects(12, threads, TRUE, 30000) == WAIT_OBJECT_0);
    for (auto thread : threads) {
        DWORD code;
        CHECK(GetExitCodeThread(thread, &code) && !code);
        CloseHandle(thread);
    }
    CloseHandle(start);
    CHECK(table[10] == legacy && table[15] == hwnd && table[24] != composition);
    CHECK(VirtualQuery(table + 24, &after, sizeof(after)) && after.Protect == before.Protect);
    DXGI_SWAP_CHAIN_DESC1 desc = {};
    desc.Width = desc.Height = 16;
    desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    desc.SampleDesc.Count = 1;
    desc.BufferCount = 2;
    IDXGISwapChain1 *chain;
    CHECK(SUCCEEDED(factory->CreateSwapChainForComposition(d3d, &desc, nullptr, &chain)));
    ID3D11Texture2D *tex;
    CHECK(SUCCEEDED(chain->GetBuffer(0, IID_PPV_ARGS(&tex))));
    tex->Release();
    chain->Release();
    factory->Release();
    adapter->Release();
    dxgi->Release();
    d3d->Release();
    std::puts("ok: 1536 concurrent device creations, ordinary DXGI slots and page protection unchanged");
}
