// Build with MinGW -DUNICODE -luser32. In a disposable prefix run as
// CLIPStudioPaint.exe, with CSP_PROP_CACHE=0, and under another name.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>

static HWND window;
static HANDLE changed, consumed;
static const WCHAR name[] = L"TestProperty";
static const WCHAR alternate[] = L"testproperty";
#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "error: %s line %d, error code %lu\n", #condition, __LINE__, GetLastError()); \
    ExitProcess(1); \
} } while (0)

static DWORD WINAPI writer(void *param)
{
    for (uintptr_t i = 1; i <= 300; ++i) {
        if (i % 2) CHECK(SetPropW(window, name, (HANDLE)i));
        else CHECK(RemovePropW(window, alternate) == (HANDLE)(i-1));
        SetEvent(changed);
        CHECK(WaitForSingleObject(consumed, 5000) == WAIT_OBJECT_0);
    }
    return 0;
}

static void check_other_process(void)
{
    STARTUPINFOW startup = { .cb = sizeof(startup) };
    PROCESS_INFORMATION child;
    DWORD status;
    WCHAR path[MAX_PATH], command[64];
    DWORD length = GetModuleFileNameW(NULL, path, MAX_PATH);
    CHECK(length && length < MAX_PATH);
    swprintf(command, 64, L"writer %lu", (unsigned long)(uintptr_t)window);
    CHECK(CreateProcessW(path, command, NULL, NULL, FALSE, 0, NULL, NULL, &startup, &child));
    CHECK(WaitForSingleObject(child.hProcess, 15000) == WAIT_OBJECT_0);
    CHECK(GetExitCodeProcess(child.hProcess, &status) && !status);
    CloseHandle(child.hProcess);
    CloseHandle(child.hThread);
}

int main(int argc, char **argv)
{
    if (argc == 2) {
        HWND owner = (HWND)(uintptr_t)strtoul(argv[1], NULL, 10);
        CHECK(GetPropW(owner, name) == (HANDLE)1);
        CHECK(SetPropW(owner, alternate, (HANDLE)2));
        return 0;
    }
    window = CreateWindowW(L"STATIC", L"test", WS_POPUP, 0, 0, 20, 20, 0, 0, 0, 0);
    CHECK(window);
    CHECK(GetPropW(window, name) == NULL);
    CHECK(SetPropW(window, name, (HANDLE)1));
    for (int i = 0; i < 20; i++) CHECK(GetPropW(window, name) == (HANDLE)1);
    SetLastError(1234);
    CHECK(GetPropW(window, name) == (HANDLE)1 && GetLastError() == 1234);
    check_other_process();
    CHECK(GetPropW(window, name) == (HANDLE)2);
    CHECK(SetPropW(window, alternate, (HANDLE)3));
    CHECK(GetPropW(window, name) == (HANDLE)3);
    CHECK(RemovePropW(window, alternate) == (HANDLE)3);
    CHECK(!GetPropW(window, name));
    ATOM atom = GlobalAddAtomW(name);
    CHECK(atom);
    CHECK(SetPropW(window, MAKEINTATOM(atom), (HANDLE)5));
    CHECK(GetPropW(window, name) == (HANDLE)5);
    CHECK(GetPropW(window, MAKEINTATOM(atom)) == (HANDLE)5);
    CHECK(SetPropW(window, MAKEINTATOM(atom), (HANDLE)9));
    CHECK(GetPropW(window, name) == (HANDLE)9);
    CHECK(GetPropW(window, MAKEINTATOM(atom)) == (HANDLE)9);
    CHECK(RemovePropW(window, MAKEINTATOM(atom)) == (HANDLE)9);
    CHECK(!GetPropW(window, MAKEINTATOM(atom)));
    CHECK(!GetPropW(window, name));
    CHECK(SetPropW(window, name, (HANDLE)4));
    CHECK(GetPropW(window, MAKEINTATOM(atom)) == (HANDLE)4);
    CHECK(RemovePropW(window, name) == (HANDLE)4);
    CHECK(!GetPropW(window, MAKEINTATOM(atom)));
    // Numeric properties do not keep the spelling of a global atom alive.
    CHECK(SetPropW(window, MAKEINTATOM(atom), (HANDLE)6));
    CHECK(GetPropW(window, name) == (HANDLE)6);
    CHECK(!GlobalDeleteAtom(atom));
    CHECK(!GetPropW(window, name));
    CHECK(RemovePropW(window, MAKEINTATOM(atom)) == (HANDLE)6);
    const WCHAR long_name[] = L"This property has a longer name than the cache entry can hold";
    CHECK(SetPropW(window, long_name, (HANDLE)42));
    CHECK(GetPropW(window, long_name) == (HANDLE)42);
    CHECK(RemovePropW(window, long_name) == (HANDLE)42);
    changed = CreateEventW(NULL, FALSE, FALSE, NULL);
    consumed = CreateEventW(NULL, FALSE, FALSE, NULL);
    HANDLE thread = CreateThread(NULL, 0, writer, NULL, 0, NULL);
    CHECK(changed && consumed && thread);
    for (uintptr_t i = 1; i <= 300; ++i) {
        CHECK(WaitForSingleObject(changed, 5000) == WAIT_OBJECT_0);
        for (int j = 0; j < 10; ++j) CHECK(GetPropW(window, name) == (i % 2 ? (HANDLE)i : NULL));
        SetEvent(consumed);
    }
    CHECK(WaitForSingleObject(thread, 5000) == WAIT_OBJECT_0);
    CHECK(SetPropW(window, name, (HANDLE)7));
    LARGE_INTEGER start, end, freq;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&start);
    for (int i = 0; i < 100000; i++) CHECK(GetPropW(window, name) == (HANDLE)7);
    QueryPerformanceCounter(&end);
    printf("100000 GetPropW calls: %.2f ms\n", 1000.0 * (end.QuadPart-start.QuadPart) / freq.QuadPart);
    CHECK(DestroyWindow(window));
    CHECK(!GetPropW(window, name));
    CHECK(GetLastError() == ERROR_INVALID_WINDOW_HANDLE);
    window = CreateWindowW(L"STATIC", L"new", WS_POPUP, 0, 0, 20, 20, 0, 0, 0, 0);
    CHECK(window && !GetPropW(window, name));
    CHECK(DestroyWindow(window));
    CloseHandle(thread);
    CloseHandle(changed);
    CloseHandle(consumed);
    return 0;
}
