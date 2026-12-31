// Integration test for the bundled Wine 11.4 and dcomp.dll. Run in a throwaway
// prefix, from a test directory separate from the actual CELSYS installation.
// Build with MinGW -static -ldcomp -ld3d11 -ldwrite. Run as CLIPStudio.exe
// and CLIPStudioPaint.exe with "held", then CSP_FONT_CACHE=0 with "released".
// A different executable name must report "released" in both modes.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <dcomp.h>
#include <dwrite.h>
#include <cstdio>
#include <cstring>
#include <vector>

#define CHECK(call) do { HRESULT hr = (call); if (FAILED(hr)) { \
    std::fprintf(stderr, "%s: HRESULT %#lx\n", #call, (unsigned long)hr); return 1; \
} } while (0)

int main(int argc, char **argv)
{
    if (argc != 2 || (std::strcmp(argv[1], "held") && std::strcmp(argv[1], "released"))) return 2;
    bool held = !std::strcmp(argv[1], "held");
    IDWriteFactory *factory;
    ID3D11Device *device;
    IDCompositionDesktopDevice *composition;
    CHECK(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                              reinterpret_cast<IUnknown **>(&factory)));
    CHECK(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                            nullptr, 0, D3D11_SDK_VERSION, &device, nullptr, nullptr));
    CHECK(DCompositionCreateDevice2(device, __uuidof(IDCompositionDesktopDevice),
                                    reinterpret_cast<void **>(&composition)));

    for (unsigned pass = 0; pass < 3; ++pass) {
        if (pass == 2) composition->Release();
        IDWriteFontCollection *fonts;
        CHECK(factory->GetSystemFontCollection(&fonts));
        UINT32 count = fonts->GetFontFamilyCount();
        if (!count) return 1;
        for (UINT32 i = 0; i < count; ++i) {
            IDWriteFontFamily *family;
            IDWriteLocalizedStrings *names;
            CHECK(fonts->GetFontFamily(i, &family));
            CHECK(family->GetFamilyNames(&names));
            std::printf("%u %u", i, family->GetFontCount());
            for (UINT32 j = 0; j < names->GetCount(); ++j) {
                UINT32 length;
                CHECK(names->GetStringLength(j, &length));
                std::vector<WCHAR> text(length + 1);
                CHECK(names->GetString(j, text.data(), length + 1));
                std::printf(" ");
                for (UINT32 k = 0; k < length; ++k) std::printf("%04x", unsigned(text[k]));
            }
            std::puts("");
            names->Release();
            family->Release();
        }
        ULONG refs = fonts->Release();
        std::fprintf(stderr, "pass %u: %u families, %lu remaining references\n", pass, count, refs);
        if (refs != (held && pass < 2 ? 1u : 0u)) return 1;
    }
    device->Release();
    factory->Release();
    return 0;
}
