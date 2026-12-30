// SPDX-License-Identifier: Apache-2.0
// Capture only the explicitly verified HWND, never a display or account window.
// Windows 11 SDK C++/WinRT. Output a lossless top-down 32-bit BGRA BMP.
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <dwmapi.h>
#include <d3d11.h>
#include <dxgi.h>
#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <winrt/base.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Graphics.h>
#include <winrt/Windows.Graphics.Capture.h>
#include <winrt/Windows.Graphics.DirectX.h>
#include <winrt/Windows.Graphics.DirectX.Direct3D11.h>
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <utility>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

using namespace winrt;
using namespace winrt::Windows::Graphics::Capture;
using namespace winrt::Windows::Graphics::DirectX;
using namespace winrt::Windows::Graphics::DirectX::Direct3D11;

static void fail(char const* reason) { throw std::runtime_error(reason); }

static std::wstring canonical_path(std::wstring const& path)
{
    auto raw = CreateFileW(path.c_str(), FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        nullptr, OPEN_EXISTING, 0, nullptr);
    if (raw == INVALID_HANDLE_VALUE) winrt::throw_last_error();
    winrt::handle file{raw};
    std::wstring result(32768, L'\0');
    DWORD count = GetFinalPathNameByHandleW(file.get(), &result[0],
        static_cast<DWORD>(result.size()), FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    if (!count || count >= result.size()) winrt::throw_last_error();
    result.resize(count);
    return result;
}

static void verify_window(HWND hwnd, DWORD expected_pid, std::wstring const& exe)
{
    if (!IsWindow(hwnd) || GetAncestor(hwnd, GA_ROOT) != hwnd || !IsWindowVisible(hwnd))
        fail("Expected a visible, non-child application window");
    DWORD pid = 0;
    if (!GetWindowThreadProcessId(hwnd, &pid) || pid != expected_pid)
        fail("Window PID changed or does not match supplied application PID");
    winrt::handle process{OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid)};
    if (!process) winrt::throw_last_error();
    DWORD count = 32768;
    std::wstring actual(count, L'\0');
    if (!QueryFullProcessImageNameW(process.get(), 0, &actual[0], &count))
        winrt::throw_last_error();
    actual.resize(count);
    auto want = canonical_path(exe);
    auto got = canonical_path(actual);
    if (CompareStringOrdinal(want.c_str(), -1, got.c_str(), -1, TRUE) != CSTR_EQUAL)
        fail("Window executable identity does not match the supplied path");
    auto base = got.substr(got.find_last_of(L"\\/") + 1);
    if (CompareStringOrdinal(base.c_str(), -1, L"mtt-file-manager.exe", -1, TRUE) != CSTR_EQUAL)
        fail("Only mtt-file-manager.exe windows are permitted");
    DWORD cloaked = 0;
    if (SUCCEEDED(DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &cloaked, sizeof(cloaked))) && cloaked)
        fail("MTT window is cloaked, not just occluded");
    if (IsIconic(hwnd)) fail("MTT window is minimized");
}

static void write_all(HANDLE file, void const* bytes, DWORD size)
{
    DWORD written = 0;
    if (!WriteFile(file, bytes, size, &written, nullptr) || written != size)
        winrt::throw_last_error();
}

static void write_bmp(std::wstring const& path, int width, int height,
    std::vector<std::uint8_t> const& pixels)
{
    static_assert(sizeof(BITMAPFILEHEADER) == 14);
    static_assert(sizeof(BITMAPINFOHEADER) == 40);
    BITMAPFILEHEADER file{};
    file.bfType = 0x4D42;
    file.bfOffBits = sizeof(file) + sizeof(BITMAPINFOHEADER);
    file.bfSize = file.bfOffBits + static_cast<DWORD>(pixels.size());
    BITMAPINFOHEADER info{};
    info.biSize = sizeof(info);
    info.biWidth = width;
    info.biHeight = -height; // Top-down, unchanged pixel order.
    info.biPlanes = 1;
    info.biBitCount = 32;
    info.biCompression = BI_RGB;
    info.biSizeImage = static_cast<DWORD>(pixels.size());
    auto raw = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr,
        CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (raw == INVALID_HANDLE_VALUE) winrt::throw_last_error();
    winrt::handle output{raw};
    write_all(output.get(), &file, sizeof(file));
    write_all(output.get(), &info, sizeof(info));
    write_all(output.get(), pixels.data(), static_cast<DWORD>(pixels.size()));
}

static std::vector<std::uint8_t> copy_pixels(ID3D11Device* device, ID3D11DeviceContext* context,
    Direct3D11CaptureFrame const& frame, int width, int height)
{
    auto access = frame.Surface().as<
        ::Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess>();
    winrt::com_ptr<ID3D11Texture2D> source;
    winrt::check_hresult(access->GetInterface(__uuidof(ID3D11Texture2D), source.put_void()));
    D3D11_TEXTURE2D_DESC src{};
    source->GetDesc(&src);
    if (src.Format != DXGI_FORMAT_B8G8R8A8_UNORM ||
        src.Width < static_cast<UINT>(width) || src.Height < static_cast<UINT>(height))
        fail("Capture surface size or BGRA8 encoding mismatch");

    D3D11_TEXTURE2D_DESC dst{};
    dst.Width = static_cast<UINT>(width);
    dst.Height = static_cast<UINT>(height);
    dst.MipLevels = 1;
    dst.ArraySize = 1;
    dst.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    dst.SampleDesc.Count = 1;
    dst.Usage = D3D11_USAGE_STAGING;
    dst.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    winrt::com_ptr<ID3D11Texture2D> staging;
    winrt::check_hresult(device->CreateTexture2D(&dst, nullptr, staging.put()));
    D3D11_BOX box{0, 0, 0, dst.Width, dst.Height, 1};
    context->CopySubresourceRegion(staging.get(), 0, 0, 0, 0, source.get(), 0, &box);
    D3D11_MAPPED_SUBRESOURCE map{};
    winrt::check_hresult(context->Map(staging.get(), 0, D3D11_MAP_READ, 0, &map));
    struct Unmap {
        ID3D11DeviceContext* ctx; ID3D11Texture2D* tex;
        ~Unmap() { ctx->Unmap(tex, 0); }
    } unmap{context, staging.get()};

    const size_t stride = static_cast<size_t>(width) * 4u;
    if (map.RowPitch < stride) fail("GPU pitch smaller than image row");
    std::vector<std::uint8_t> pixels(stride * static_cast<size_t>(height));
    auto data = static_cast<std::uint8_t const*>(map.pData);
    for (int y = 0; y < height; ++y)
        std::memcpy(pixels.data() + stride * y, data + static_cast<size_t>(map.RowPitch) * y, stride);
    // WGC rgb pixels remain unchanged. Normalize the BMP unused alpha channel
    // only; this does not alter any of the ClearType subpixel colors.
    for (size_t i = 3; i < pixels.size(); i += 4) pixels[i] = 255;
    return pixels;
}

static bool has_content(std::vector<std::uint8_t> const& pixels)
{
    // Reject uniform/blank capture surfaces. Never substitute desktop content.
    const auto b = pixels[0], g = pixels[1], r = pixels[2];
    for (size_t i = 4; i < pixels.size(); i += 4)
        if (pixels[i] != b || pixels[i+1] != g || pixels[i+2] != r) return true;
    return false;
}

static void capture(HWND hwnd, DWORD pid, std::wstring const& exe, std::wstring const& output)
{
    verify_window(hwnd, pid, exe);
    if (!GraphicsCaptureSession::IsSupported()) fail("Windows Graphics Capture unsupported");

    auto factory = winrt::get_activation_factory<GraphicsCaptureItem, IGraphicsCaptureItemInterop>();
    GraphicsCaptureItem item{nullptr};
    winrt::check_hresult(factory->CreateForWindow(hwnd, winrt::guid_of<GraphicsCaptureItem>(),
        winrt::put_abi(item)));
    auto expected = item.Size();
    int width = expected.Width, height = expected.Height;
    if (width < 64 || height < 64 || width > 16384 || height > 16384 ||
        static_cast<uint64_t>(width) * height * 4 > 512ull * 1024ull * 1024ull)
        fail("Unexpected capture dimensions");
    RECT dwm{};
    if (SUCCEEDED(DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, &dwm, sizeof(dwm))))
        std::printf("DWM physical bounds: %ld,%ld to %ld,%ld\n", dwm.left,dwm.top,dwm.right,dwm.bottom);
    std::printf("WGC size: %d x %d physical pixels, HWND 0x%llx PID %lu\n",
        width, height, static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(hwnd)), pid);

    winrt::com_ptr<ID3D11Device> device;
    winrt::com_ptr<ID3D11DeviceContext> context;
    auto create_device = [&](D3D_DRIVER_TYPE driver) {
        return D3D11CreateDevice(nullptr, driver, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            nullptr, 0, D3D11_SDK_VERSION, device.put(), nullptr, context.put());
    };
    if (FAILED(create_device(D3D_DRIVER_TYPE_HARDWARE))) {
        device = nullptr;
        context = nullptr;
        winrt::check_hresult(create_device(D3D_DRIVER_TYPE_WARP));
        std::puts("D3D device: WARP");
    } else std::puts("D3D device: hardware");

    auto dxgi_device = device.as<IDXGIDevice>();
    winrt::com_ptr<::IInspectable> direct_inspectable;
    winrt::check_hresult(CreateDirect3D11DeviceFromDXGIDevice(dxgi_device.get(), direct_inspectable.put()));
    auto direct = direct_inspectable.as<IDirect3DDevice>();

    auto pool = Direct3D11CaptureFramePool::CreateFreeThreaded(
        direct, DirectXPixelFormat::B8G8R8A8UIntNormalized, 2, expected);
    auto session = pool.CreateCaptureSession(item);
    session.IsCursorCaptureEnabled(false);
    // No capture picker, borderless access request, or account interaction.
    auto signal = std::make_shared<winrt::handle>(CreateEventW(nullptr, FALSE, FALSE, nullptr));
    if (!*signal) winrt::throw_last_error();
    auto arrived = pool.FrameArrived(winrt::auto_revoke,
        [signal](auto const&, auto const&) noexcept { SetEvent(signal->get()); });
    session.StartCapture();

    std::vector<std::uint8_t> pixels;
    ULONGLONG deadline = GetTickCount64() + 15000;
    while (GetTickCount64() < deadline)
    {
        // Poll the pool in addition to frame-arrival notifications.
        auto result = WaitForSingleObject(signal->get(), 250);
        if (result == WAIT_FAILED) winrt::throw_last_error();
        auto frame = pool.TryGetNextFrame();
        if (!frame) continue;
        auto actual = frame.ContentSize();
        if (actual.Width != width || actual.Height != height)
            fail("Window resized during capture; retry after layout settles");
        auto current = copy_pixels(device.get(), context.get(), frame, width, height);
        frame.Close();
        if (has_content(current)) { pixels = std::move(current); break; }
    }
    arrived.revoke();
    session.Close();
    pool.Close();
    if (pixels.empty()) fail("No non-uniform frame within 15 seconds");
    // Verify target identity again after capture, before writing any artifact.
    verify_window(hwnd, pid, exe);
    auto final = item.Size();
    if (final.Width != width || final.Height != height)
        fail("Window size changed after capture");
    write_bmp(output, width, height, pixels);
    std::printf("Saved verified %d x %d BGRA BMP (no resampling)\n", width, height);
}

int wmain(int argc, wchar_t** argv)
{
    if (argc != 5)
    {
        std::fwprintf(stderr, L"Usage: %ls <HWND-decimal-or-0xhex> <PID> <expected-app-exe> <new-output.bmp>\n", argv[0]);
        return 2;
    }
    try
    {
        size_t end = 0;
        auto raw = std::stoull(argv[1], &end, 0);
        if (end != std::wcslen(argv[1]) || !raw || raw > std::numeric_limits<uintptr_t>::max())
            fail("Invalid HWND");
        auto expected_pid = std::stoull(argv[2], &end, 10);
        if (end != std::wcslen(argv[2]) || !expected_pid || expected_pid > MAXDWORD)
            fail("Invalid PID");
        winrt::init_apartment(winrt::apartment_type::multi_threaded);
        // Called by a DPI-aware host. This helper also marks its own thread.
        SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        capture(reinterpret_cast<HWND>(static_cast<uintptr_t>(raw)), static_cast<DWORD>(expected_pid), argv[3], argv[4]);
        return 0;
    }
    catch (winrt::hresult_error const& ex)
    {
        std::fwprintf(stderr, L"WGC failure HRESULT 0x%08lx: %ls\n",
            static_cast<unsigned long>(ex.code().value), ex.message().c_str());
        return 1;
    }
    catch (std::exception const& ex)
    {
        std::fprintf(stderr, "WGC failure: %s\n", ex.what());
        return 1;
    }
}
