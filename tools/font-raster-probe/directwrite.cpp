#define NOMINMAX
#include <windows.h>
#include <d2d1.h>
#include <dwrite_3.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cwchar>
#include <filesystem>
#include <fstream>
#include <vector>

using Microsoft::WRL::ComPtr;

static void check(HRESULT result, const char* action) {
    if (FAILED(result)) {
        std::fprintf(stderr, "%s: HRESULT 0x%08X\n", action, static_cast<unsigned>(result));
        std::exit(1);
    }
}

static void bmp(const std::filesystem::path& file, UINT width, UINT height, const std::vector<BYTE>& bgr) {
    BITMAPFILEHEADER h{};
    h.bfType = 0x4D42;
    h.bfOffBits = sizeof(h) + sizeof(BITMAPINFOHEADER);
    h.bfSize = h.bfOffBits + static_cast<DWORD>(bgr.size());
    BITMAPINFOHEADER info{};
    info.biSize = sizeof(info);
    info.biWidth = width;
    info.biHeight = -static_cast<LONG>(height);
    info.biPlanes = 1;
    info.biBitCount = 32;
    info.biCompression = BI_RGB;
    std::ofstream out(file, std::ios::binary);
    out.write(reinterpret_cast<const char*>(&h), sizeof(h));
    out.write(reinterpret_cast<const char*>(&info), sizeof(info));
    out.write(reinterpret_cast<const char*>(bgr.data()), bgr.size());
    if (!out) std::exit(2);
}

int main() {
    std::setvbuf(stdout, nullptr, _IONBF, 0);
    std::setvbuf(stderr, nullptr, _IONBF, 0);
    std::puts("Starting the native RGB comparator");
    struct ComApartment {
        ComApartment() { check(CoInitializeEx(nullptr, COINIT_MULTITHREADED), "COM init"); }
        ~ComApartment() { CoUninitialize(); }
    } apartment;
    std::puts("COM ready");
    ComPtr<IWICImagingFactory> wic;
    check(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(wic.GetAddressOf())), "WIC factory");
    std::puts("WIC factory ready");
    ComPtr<ID2D1Factory> d2d;
    check(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, d2d.GetAddressOf()), "D2D factory");
    std::puts("Direct2D factory ready");
    ComPtr<IDWriteFactory> dwrite;
    check(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
        reinterpret_cast<IUnknown**>(dwrite.GetAddressOf())), "DirectWrite factory");
    std::puts("DirectWrite factory ready");
    ComPtr<IDWriteRenderingParams> sys;
    check(dwrite->CreateRenderingParams(sys.GetAddressOf()), "System rendering params");
    std::printf("System geometry=%d level=%.3f gamma=%.3f contrast=%.3f\n",
        sys->GetPixelGeometry(), sys->GetClearTypeLevel(), sys->GetGamma(), sys->GetEnhancedContrast());

    struct Sample { const wchar_t* text; float size; };
    const Sample lines[] = {
        {L"인터페이스 글꼴",14.0f},
        {L"Windows에 설치된 글꼴을 사용합니다. 새 글꼴 설치 후 앱을 다시 시작하세요.",12.5f},
        {L"이 글꼴의 글자 크기 · 넓이 · 길이 · 높이 · ㅣ· ㅏ· 밝기",12.5f},
        {L"글꼴마다 별도로 저장됩니다. 아이콘이나 문서 크기는 바뀌지 않습니다.",12.5f},
        {L"Nexon  Program Files  파일명 한글  I l i  12345",13.0f},
    };
    std::filesystem::create_directories("out-directwrite");
    constexpr UINT logical_width = 700, logical_height = 145;
    for (const float scale : {1.0f, 1.25f, 1.5f}) {
        const UINT width = std::ceil(logical_width * scale);
        const UINT height = std::ceil(logical_height * scale);
        struct Mode {
            const char* label;
            D2D1_TEXT_ANTIALIAS_MODE aa;
            DWRITE_PIXEL_GEOMETRY geometry;
            bool dark;
        };
        for (const Mode mode : {
            Mode{"rgb", D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE, DWRITE_PIXEL_GEOMETRY_RGB, false},
            Mode{"bgr", D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE, DWRITE_PIXEL_GEOMETRY_BGR, false},
            Mode{"gray", D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE, DWRITE_PIXEL_GEOMETRY_FLAT, false},
            Mode{"dark-rgb", D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE, DWRITE_PIXEL_GEOMETRY_RGB, true},
            Mode{"dark-gray", D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE, DWRITE_PIXEL_GEOMETRY_FLAT, true},
        }) {
            std::printf("Comparing %s at DPI scale %.2f\n", mode.label, scale);
            ComPtr<IWICBitmap> bitmap;
            check(wic->CreateBitmap(width, height, GUID_WICPixelFormat32bppBGR, WICBitmapCacheOnLoad, bitmap.GetAddressOf()), "Opaque WIC bitmap");
            ComPtr<ID2D1RenderTarget> target;
            const auto props = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE,
                D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_IGNORE), 96*scale, 96*scale);
            check(d2d->CreateWicBitmapRenderTarget(bitmap.Get(), &props, target.GetAddressOf()), "Opaque WIC render target");
            ComPtr<IDWriteRenderingParams> params;
            check(dwrite->CreateCustomRenderingParams(sys->GetGamma(), sys->GetEnhancedContrast(), 1.0f,
                mode.geometry, DWRITE_RENDERING_MODE_NATURAL_SYMMETRIC, params.GetAddressOf()), "Display rendering params");
            target->SetTextRenderingParams(params.Get());
            target->SetTextAntialiasMode(mode.aa);
            ComPtr<ID2D1SolidColorBrush> ink;
            check(target->CreateSolidColorBrush(D2D1::ColorF(mode.dark ? 0xF6F6F6 : 0x000000), ink.GetAddressOf()), "Text brush");
            target->BeginDraw();
            target->Clear(D2D1::ColorF(mode.dark ? 0x222222 : 0xFFFFFF));
            for (int i=0;i<5;++i) {
                ComPtr<IDWriteTextFormat> format;
                check(dwrite->CreateTextFormat(L"Segoe UI Variable Text", nullptr, DWRITE_FONT_WEIGHT_NORMAL,
                    DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, lines[i].size, L"ko-KR",
                    format.GetAddressOf()), "Text format");
                ComPtr<IDWriteTextFormat3> font_axes;
                if (SUCCEEDED(format.As(&font_axes))) {
                    check(font_axes->SetAutomaticFontAxes(DWRITE_AUTOMATIC_FONT_AXES_OPTICAL_SIZE), "Set optical size");
                }
                check(format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP), "Prevent wrapping");
                ComPtr<IDWriteTextLayout> layout;
                const UINT len = static_cast<UINT>(std::wcslen(lines[i].text));
                check(dwrite->CreateTextLayout(lines[i].text, len, format.Get(), 684.0f, 24.0f,
                    layout.GetAddressOf()), "Text layout");
                // Windows falls back per script. Specify the same Korean face as MTT.
                for (UINT j=0;j<len;++j) {
                    const wchar_t ch=lines[i].text[j];
                    if ((ch>=0xAC00 && ch<=0xD7A3) || (ch>=0x3131 && ch<=0x318E)) {
                        check(layout->SetFontFamilyName(L"Malgun Gothic", DWRITE_TEXT_RANGE{j,1}), "Korean face");
                    }
                }
                target->DrawTextLayout(D2D1::Point2F(8.0f, 8.0f + 25.0f*i), layout.Get(), ink.Get());
            }
            check(target->EndDraw(), "End Direct2D draw");
            std::vector<BYTE> pixels(width*height*4);
            check(bitmap->CopyPixels(nullptr, width*4, static_cast<UINT>(pixels.size()), pixels.data()), "Get WIC pixels");
            unsigned different_channels = 0;
            for (size_t i=0;i<pixels.size();i+=4) {
                if (pixels[i]!=pixels[i+1] || pixels[i+1]!=pixels[i+2]) ++different_channels;
            }
            const bool color_expected = mode.aa == D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE;
            if (color_expected != (different_channels>0)) {
                std::fprintf(stderr, "Unexpected coverage for %s at %.2f\n", mode.label, scale);
                return 3;
            }
            std::printf("%.2f %s: %u RGB-edge pixels\n", scale, mode.label, different_channels);
            char name[80];
            std::snprintf(name,sizeof(name),"out-directwrite/%s-%.2f.bmp",mode.label,scale);
            bmp(name,width,height,pixels);
        }
    }
    return 0;
}
