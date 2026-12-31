// Build with MinGW -O2 -static -std=c++17 -ldxgi. In a disposable Wine
// prefix, use a separate test directory with the patched DXGI library.
// Run as CLIPStudioPaint.exe with DXVK_CSP_VBLANK=0 and 1, and as other.exe.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <dxgi.h>
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <vector>

#define CHECK(call) do { if (FAILED(call)) { std::fprintf(stderr, "%s failed\n", #call); return 1; } } while (0)

static LONGLONG now()
{
    LARGE_INTEGER time;
    QueryPerformanceCounter(&time);
    return time.QuadPart;
}

static ULONGLONG cpu_time()
{
    FILETIME creation, exit, kernel, user;
    if (!GetThreadTimes(GetCurrentThread(), &creation, &exit, &kernel, &user)) std::exit(1);
    auto ticks = [](FILETIME t) { return (ULONGLONG(t.dwHighDateTime) << 32) | t.dwLowDateTime; };
    return ticks(kernel) + ticks(user);
}

int main()
{
    IDXGIFactory1 *factory;
    IDXGIAdapter1 *adapter;
    IDXGIOutput *output;
    CHECK(CreateDXGIFactory1(__uuidof(IDXGIFactory1), reinterpret_cast<void **>(&factory)));
    CHECK(factory->EnumAdapters1(0, &adapter));
    CHECK(adapter->EnumOutputs(0, &output));
    LARGE_INTEGER frequency;
    if (!QueryPerformanceFrequency(&frequency)) return 1;
    std::vector<double> intervals(300);
    for (int i = 0; i < 30; ++i) CHECK(output->WaitForVBlank());
    const auto cpu = cpu_time();
    auto last = now();
    const auto start = last;
    for (double &interval : intervals) {
        CHECK(output->WaitForVBlank());
        auto current = now();
        interval = (current - last) * 1000.0 / frequency.QuadPart;
        last = current;
    }
    const double seconds = double(last - start) / frequency.QuadPart;
    const auto ticks = cpu_time() - cpu;
    if (seconds <= 0) return 1;
    std::sort(intervals.begin(), intervals.end());
    const double median = (intervals[149] + intervals[150]) / 2;
    const auto long_waits = std::count_if(intervals.begin(), intervals.end(),
                                          [median](double t) { return t > 1.5 * median; });
    std::printf("300 waits: %.2f Hz, median %.3f ms, p95 %.3f ms, p99 %.3f ms, >1.5x median %ld, thread CPU %.2f%%\n",
                intervals.size() / seconds, median, intervals[284], intervals[296],
                long(long_waits), ticks * 1e-5 / seconds);
    output->Release();
    adapter->Release();
    factory->Release();
    return 0;
}
