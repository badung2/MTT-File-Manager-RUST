// SPDX-License-Identifier: Apache-2.0
// Windows glyph runs are shaped once, then painted with per-run anti-aliasing.
#define NOMINMAX
#include <windows.h>
#include <d2d1.h>
#include <dwrite_3.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <memory>

using Microsoft::WRL::ComPtr;

struct TextBitmap {
    std::uint8_t* rgba;
    std::uint32_t width, height;
    float left_pad, baseline, advance;
};

static bool latin_only(const DWRITE_GLYPH_RUN_DESCRIPTION* run) {
    if (!run || !run->string) return false;
    bool latin = false;
    for (UINT i = 0; i < run->stringLength; ++i) {
        const auto c = run->string[i];
        if ((c >= L'a' && c <= L'z') || (c >= L'A' && c <= L'Z') ||
            (c >= L'0' && c <= L'9') ||
            (c >= 0x00C0 && c <= 0x024F && c != 0x00D7 && c != 0x00F7)) {
            latin = true;
        } else if (!((c >= 0x20 && c <= 0x7E) || c == 0x00A0 ||
                     (c >= 0x2000 && c <= 0x206F) || (c >= 0x0300 && c <= 0x036F))) {
            return false;
        }
    }
    return latin;
}

static bool hangul(wchar_t c) {
    return (c >= 0x1100 && c <= 0x11FF) || (c >= 0x3130 && c <= 0x318F) ||
           (c >= 0xA960 && c <= 0xA97F) || (c >= 0xAC00 && c <= 0xD7FF) ||
           (c >= 0xFFA0 && c <= 0xFFDC);
}

class Painter final : public IDWriteTextRenderer {
    LONG refs_ = 1;
    ID2D1RenderTarget* target_;
    ID2D1Brush* ink_;
    bool allow_rgb_;

public:
    Painter(ID2D1RenderTarget* target, ID2D1Brush* ink, bool allow_rgb)
        : target_(target), ink_(ink), allow_rgb_(allow_rgb) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void** out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (id != __uuidof(IUnknown) && id != __uuidof(IDWritePixelSnapping) &&
            id != __uuidof(IDWriteTextRenderer)) return E_NOINTERFACE;
        *out = static_cast<IDWriteTextRenderer*>(this);
        AddRef();
        return S_OK;
    }

    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&refs_); }

    ULONG STDMETHODCALLTYPE Release() override {
        const auto remaining = InterlockedDecrement(&refs_);
        if (!remaining) delete this;
        return remaining;
    }

    HRESULT STDMETHODCALLTYPE IsPixelSnappingDisabled(void*, BOOL* disabled) override {
        *disabled = FALSE;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE GetCurrentTransform(void*, DWRITE_MATRIX* transform) override {
        D2D1_MATRIX_3X2_F matrix;
        target_->GetTransform(&matrix);
        *transform = {matrix._11, matrix._12, matrix._21, matrix._22, matrix._31, matrix._32};
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE GetPixelsPerDip(void*, FLOAT* value) override {
        FLOAT x, y;
        target_->GetDpi(&x, &y);
        *value = x / 96.0f;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE DrawGlyphRun(void*, FLOAT x, FLOAT y, DWRITE_MEASURING_MODE measure,
        const DWRITE_GLYPH_RUN* run, const DWRITE_GLYPH_RUN_DESCRIPTION* desc, IUnknown*) override {
        target_->SetTextAntialiasMode(allow_rgb_ && latin_only(desc)
            ? D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE : D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
        target_->DrawGlyphRun(D2D1::Point2F(x, y), run, ink_, measure);
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE DrawUnderline(void*, FLOAT, FLOAT, const DWRITE_UNDERLINE*, IUnknown*) override {
        return E_NOTIMPL;
    }

    HRESULT STDMETHODCALLTYPE DrawStrikethrough(void*, FLOAT, FLOAT, const DWRITE_STRIKETHROUGH*, IUnknown*) override {
        return E_NOTIMPL;
    }

    HRESULT STDMETHODCALLTYPE DrawInlineObject(void*, FLOAT, FLOAT, IDWriteInlineObject*, BOOL, BOOL, IUnknown*) override {
        return E_NOTIMPL;
    }
};

static HMONITOR text_monitor() {
    return MonitorFromWindow(GetActiveWindow(), MONITOR_DEFAULTTOPRIMARY);
}

struct Apartment {
    HRESULT status = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    ~Apartment() { if (SUCCEEDED(status)) CoUninitialize(); }
};

struct Factories {
    // Released after the COM objects.
    Apartment apartment;
    ComPtr<IWICImagingFactory> wic;
    ComPtr<ID2D1Factory> d2d;
    ComPtr<IDWriteFactory> dwrite;
    ComPtr<IDWriteRenderingParams> rendering;
    HMONITOR monitor = nullptr;
    std::uint64_t profile = 0;
    const wchar_t* latin_face = L"Segoe UI";
    bool malgun = false;

    Factories() {
        if ((FAILED(apartment.status) && apartment.status != RPC_E_CHANGED_MODE) ||
            FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(wic.GetAddressOf()))) ||
            FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, d2d.GetAddressOf())) ||
            FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                reinterpret_cast<IUnknown**>(dwrite.GetAddressOf())))) {
            wic.Reset(); d2d.Reset(); dwrite.Reset();
            return;
        }
        ComPtr<IDWriteFontCollection> fonts;
        if (SUCCEEDED(dwrite->GetSystemFontCollection(fonts.GetAddressOf(), FALSE))) {
            BOOL found = FALSE;
            UINT index = 0;
            if (SUCCEEDED(fonts->FindFamilyName(L"Segoe UI Variable Text", &index, &found)) && found)
                latin_face = L"Segoe UI Variable Text";
            found = FALSE;
            malgun = SUCCEEDED(fonts->FindFamilyName(L"Malgun Gothic", &index, &found)) && found;
        }
    }

    bool refresh() {
        if (!dwrite) return false;
        auto next_monitor = text_monitor();
        BOOL smooth = FALSE;
        UINT type = 0, orientation = 0, contrast = 0;
        SystemParametersInfoW(SPI_GETFONTSMOOTHING, 0, &smooth, 0);
        SystemParametersInfoW(SPI_GETFONTSMOOTHINGTYPE, 0, &type, 0);
        SystemParametersInfoW(SPI_GETFONTSMOOTHINGORIENTATION, 0, &orientation, 0);
        SystemParametersInfoW(SPI_GETFONTSMOOTHINGCONTRAST, 0, &contrast, 0);
        auto next = static_cast<std::uint64_t>(reinterpret_cast<std::uintptr_t>(next_monitor));
        next = (next << 1) ^ (static_cast<std::uint64_t>(smooth != FALSE) << 35) ^
            (static_cast<std::uint64_t>(type) << 36) ^ (static_cast<std::uint64_t>(orientation) << 43) ^
            (static_cast<std::uint64_t>(contrast) << 46);
        if (rendering && next == profile && next_monitor == monitor) return true;
        ComPtr<IDWriteRenderingParams> source;
        if (FAILED(dwrite->CreateMonitorRenderingParams(next_monitor, source.GetAddressOf())) &&
            FAILED(dwrite->CreateRenderingParams(source.GetAddressOf()))) return false;
        const auto geom = source->GetPixelGeometry();
        auto level = smooth && type == FE_FONTSMOOTHINGCLEARTYPE && geom != DWRITE_PIXEL_GEOMETRY_FLAT
            ? source->GetClearTypeLevel() : 0.0f;
        rendering.Reset();
        if (FAILED(dwrite->CreateCustomRenderingParams(source->GetGamma(), source->GetEnhancedContrast(),
            level, geom, DWRITE_RENDERING_MODE_NATURAL_SYMMETRIC, rendering.GetAddressOf()))) return false;
        monitor = next_monitor;
        profile = next;
        return true;
    }
};

static Factories& engine() {
    thread_local Factories factories;
    return factories;
}

extern "C" std::uint64_t mtt_native_text_profile() noexcept {
    auto& factories = engine();
    return factories.refresh() ? factories.profile : 0;
}

extern "C" TextBitmap mtt_native_text_render(const wchar_t* text, UINT len, float points,
    float pixels_per_point, float max_width, UINT fg, UINT bg, UINT opaque) noexcept {
    if (!len || len > 1024 || !(points >= 6.0f && points <= 72.0f) ||
        !(pixels_per_point >= 0.5f && pixels_per_point <= 5.0f) ||
        !(max_width >= 4.0f && max_width <= 2048.0f)) return {};
    try {
        auto& f = engine();
        if (!f.rendering) return {};
        ComPtr<IDWriteTextFormat> format;
        if (FAILED(f.dwrite->CreateTextFormat(f.latin_face, nullptr, DWRITE_FONT_WEIGHT_NORMAL,
            DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, points, L"ko-KR",
            format.GetAddressOf())) || FAILED(format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP))) return {};
        ComPtr<IDWriteTextFormat3> axes;
        if (SUCCEEDED(format.As(&axes))) axes->SetAutomaticFontAxes(DWRITE_AUTOMATIC_FONT_AXES_OPTICAL_SIZE);

        ComPtr<IDWriteTextLayout> layout;
        if (FAILED(f.dwrite->CreateTextLayout(text, len, format.Get(), max_width, points*3.0f,
            layout.GetAddressOf()))) return {};
        if (f.malgun) {
            for (UINT i = 0; i < len;) {
                if (!hangul(text[i])) { ++i; continue; }
                const UINT start = i++;
                while (i < len && hangul(text[i])) ++i;
                if (FAILED(layout->SetFontFamilyName(L"Malgun Gothic", {start, i - start}))) return {};
            }
        }
        DWRITE_TEXT_METRICS metrics{};
        DWRITE_LINE_METRICS line{};
        UINT line_count = 0;
        if (FAILED(layout->GetMetrics(&metrics)) || metrics.lineCount != 1 ||
            metrics.widthIncludingTrailingWhitespace > max_width ||
            FAILED(layout->GetLineMetrics(&line, 1, &line_count)) || line_count != 1) return {};

        // Physical padding keeps thin edge pixels inside the native bitmap.
        const float pad = 3.0f / pixels_per_point;
        const auto w = static_cast<UINT>(std::ceil(metrics.widthIncludingTrailingWhitespace * pixels_per_point)) + 6;
        const auto h = static_cast<UINT>(std::ceil(metrics.height * pixels_per_point)) + 6;
        if (w > 2048 || h > 256) return {};
        ComPtr<IWICBitmap> bitmap;
        if (FAILED(f.wic->CreateBitmap(w, h, opaque ? GUID_WICPixelFormat32bppBGR : GUID_WICPixelFormat32bppPBGRA,
            WICBitmapCacheOnLoad, bitmap.GetAddressOf()))) return {};
        const auto target_props = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE,
            D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, opaque
                ? D2D1_ALPHA_MODE_IGNORE : D2D1_ALPHA_MODE_PREMULTIPLIED),
            96.0f * pixels_per_point, 96.0f * pixels_per_point);

        ComPtr<ID2D1RenderTarget> target;
        if (FAILED(f.d2d->CreateWicBitmapRenderTarget(bitmap.Get(), &target_props, target.GetAddressOf()))) return {};
        target->SetTextRenderingParams(f.rendering.Get());
        ComPtr<ID2D1SolidColorBrush> ink;
        if (FAILED(target->CreateSolidColorBrush(D2D1::ColorF(fg), ink.GetAddressOf()))) return {};
        ComPtr<Painter> painter;
        painter.Attach(new Painter(target.Get(), ink.Get(), opaque != 0 && f.rendering->GetClearTypeLevel() > 0));
        target->BeginDraw();
        target->Clear(D2D1::ColorF(bg, opaque ? 1.0f : 0.0f));
        const auto drawn = layout->Draw(nullptr, painter.Get(), pad, pad);
        if (FAILED(target->EndDraw()) || FAILED(drawn)) return {};

        const UINT bytes = w * h * 4;
        auto data = std::make_unique<std::uint8_t[]>(bytes);
        if (FAILED(bitmap->CopyPixels(nullptr, w*4, bytes, data.get()))) return {};
        for (UINT i = 0; i < bytes; i+=4) {
            std::swap(data[i], data[i+2]);
            if (opaque) {
                // ClearType needs an opaque raster target internally, but
                // its unchanged background must not overwrite the UI layer.
                const UINT rgb = (static_cast<UINT>(data[i]) << 16)
                    | (static_cast<UINT>(data[i+1]) << 8) | data[i+2];
                if (rgb == bg) {
                    data[i] = data[i+1] = data[i+2] = data[i+3] = 0;
                } else {
                    data[i+3] = 255;
                }
            }
        }
        return {data.release(), w, h, pad, line.baseline + pad, metrics.widthIncludingTrailingWhitespace};
    } catch (...) {
        return {};
    }
}

extern "C" void mtt_native_text_free(std::uint8_t* rgba) noexcept { delete[] rgba; }
