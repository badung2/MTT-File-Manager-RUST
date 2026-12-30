// SPDX-License-Identifier: Apache-2.0
// Native default system-face glyph coverage, cached by epaint. No installed
// font files are distributed with the application.
#define NOMINMAX
#include <windows.h>
#include <dwrite_1.h>
#include <d2d1.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

using Microsoft::WRL::ComPtr;
struct MttGlyphMask { int x,y,width,height; unsigned rgb; };

struct Apartment {
    HRESULT status = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    ~Apartment() { if (SUCCEEDED(status)) CoUninitialize(); }
};

struct Canvas {
    UINT size = 0;
    ComPtr<IWICBitmap> bitmap;
    ComPtr<ID2D1RenderTarget> target;
    ComPtr<ID2D1SolidColorBrush> ink;
    std::vector<std::uint8_t> pixels;

    void reset() {
        ink.Reset(); target.Reset(); bitmap.Reset(); size=0;
    }
    bool prepare(IWICImagingFactory* wic, ID2D1Factory* d2d, UINT n) {
        if (size == n && bitmap && target && ink) return true;
        reset();
        if (FAILED(wic->CreateBitmap(n,n,GUID_WICPixelFormat32bppBGR,WICBitmapCacheOnLoad,bitmap.GetAddressOf()))) return false;
        const auto props = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE,
            D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_IGNORE),96,96);
        if (FAILED(d2d->CreateWicBitmapRenderTarget(bitmap.Get(),props,target.GetAddressOf())) ||
            FAILED(target->CreateSolidColorBrush(D2D1::ColorF(0,0,0,1),ink.GetAddressOf()))) {
            reset(); return false;
        }
        pixels.resize(static_cast<size_t>(n)*n*4);
        size=n;
        return true;
    }
    bool paint(IDWriteRenderingParams* params, const DWRITE_GLYPH_RUN& run,
        int center, float frac, bool light, bool rgb) {
        const auto fg=D2D1::ColorF(light?1.f:0.f,light?1.f:0.f,light?1.f:0.f,1.f);
        const auto bg=D2D1::ColorF(light?0.f:1.f,light?0.f:1.f,light?0.f:1.f,1.f);
        ink->SetColor(fg);
        target->SetTextRenderingParams(params);
        target->SetTextAntialiasMode(rgb ? D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE : D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
        target->BeginDraw();
        target->Clear(bg);
        target->DrawGlyphRun(D2D1::Point2F(center+frac,static_cast<float>(center)),&run,ink.Get(),DWRITE_MEASURING_MODE_NATURAL);
        if (FAILED(target->EndDraw()) ||
            FAILED(bitmap->CopyPixels(nullptr,size*4,static_cast<UINT>(pixels.size()),pixels.data()))) {
            reset(); return false;
        }
        return true;
    }
    std::uint8_t coverage(size_t i, unsigned c, bool light) const {
        const auto pixel=pixels[i*4+(2-c)]; // Direct2D WIC memory is B,G,R,X.
        return light ? pixel : 255-pixel;
    }
};

// Identity is the same file name+collection index selected by SYSTEM_FONTS in
// Rust. We intentionally do not substitute a different DirectWrite font face.
static constexpr const wchar_t* files[]={
    L"SegUIVar.ttf",L"segoeui.ttf",L"seguisym.ttf",L"msyh.ttc",
    L"msjh.ttc",L"YuGothR.ttc",L"msgothic.ttc",L"malgun.ttf"
};

struct FaceSlot {
    ComPtr<IDWriteFontFace> face;
    bool attempted=false;
    unsigned index=0;
};

struct Engine {
    Apartment apartment; // destroyed last; COM objects are released first
    ComPtr<IDWriteFactory> dw;
    ComPtr<ID2D1Factory> d2d;
    ComPtr<IWICImagingFactory> wic;
    ComPtr<IDWriteRenderingParams> gray_params, rgb_params;
    std::array<FaceSlot,8> faces;
    Canvas gray, rgb;
    std::uint64_t profile=0;
    bool rgb_allowed=false;
    HMONITOR monitor=nullptr;

    Engine() {
        if (FAILED(apartment.status)&&apartment.status!=RPC_E_CHANGED_MODE)return;
        if (FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED,__uuidof(IDWriteFactory),
            reinterpret_cast<IUnknown**>(dw.GetAddressOf()))) ||
            FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED,d2d.GetAddressOf())) ||
            FAILED(CoCreateInstance(CLSID_WICImagingFactory,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(wic.GetAddressOf())))) {
            wic.Reset();d2d.Reset();dw.Reset();
        }
    }
    // Use the actual window monitor and its Windows text settings. No machine
    // ClearType registry values or system-wide settings are written.
    std::uint64_t refresh(HWND hwnd) {
        if(!dw)return 0;
        HMONITOR next=MonitorFromWindow(hwnd,MONITOR_DEFAULTTOPRIMARY);
        BOOL smoothing=FALSE;UINT type=0,orientation=0,contrast=0;
        const bool configured=SystemParametersInfoW(SPI_GETFONTSMOOTHING,0,&smoothing,0) &&
            SystemParametersInfoW(SPI_GETFONTSMOOTHINGTYPE,0,&type,0);
        SystemParametersInfoW(SPI_GETFONTSMOOTHINGORIENTATION,0,&orientation,0);
        SystemParametersInfoW(SPI_GETFONTSMOOTHINGCONTRAST,0,&contrast,0);
        ComPtr<IDWriteRenderingParams> source;
        if(FAILED(dw->CreateMonitorRenderingParams(next,source.GetAddressOf())) &&
            FAILED(dw->CreateRenderingParams(source.GetAddressOf())))return 0;
        // Include monitor and returned parameters in the atlas generation.
        std::uint64_t hash=1469598103934665603ULL;
        auto add=[&](std::uint64_t n){hash^=n;hash*=1099511628211ULL;};
        auto bits=[](float v){std::uint32_t n=0;std::memcpy(&n,&v,sizeof n);return n;};
        add(reinterpret_cast<std::uintptr_t>(next));add(smoothing!=FALSE);add(type);
        add(orientation);add(contrast);add(bits(source->GetGamma()));
        add(bits(source->GetEnhancedContrast()));add(bits(source->GetClearTypeLevel()));
        add(source->GetPixelGeometry());add(source->GetRenderingMode());
        ComPtr<IDWriteRenderingParams1> source1;
        float gray_contrast=source->GetEnhancedContrast();
        if(SUCCEEDED(source.As(&source1)))gray_contrast=source1->GetGrayscaleEnhancedContrast();
        add(bits(gray_contrast));
        if(hash==0)hash=1;
        if(gray_params&&profile==hash&&next==monitor)return profile;
        // Preserve Windows' own rendering mode selection, gamma and contrast.
        // The grayscale fallback excludes RGB geometry, regardless of target.
        ComPtr<IDWriteFactory1> dw1;
        ComPtr<IDWriteRenderingParams> gp;
        if(SUCCEEDED(dw.As(&dw1))) {
            ComPtr<IDWriteRenderingParams1> p;
            if(SUCCEEDED(dw1->CreateCustomRenderingParams(source->GetGamma(),source->GetEnhancedContrast(),
                gray_contrast,0.f,DWRITE_PIXEL_GEOMETRY_FLAT,source->GetRenderingMode(),p.GetAddressOf())))p.As(&gp);
        }
        if(!gp && FAILED(dw->CreateCustomRenderingParams(source->GetGamma(),gray_contrast,0.f,
            DWRITE_PIXEL_GEOMETRY_FLAT,source->GetRenderingMode(),gp.GetAddressOf())))return 0;
        gray_params=gp;
        rgb_params=source;
        rgb_allowed=configured&&smoothing&&type==FE_FONTSMOOTHINGCLEARTYPE&&
            source->GetPixelGeometry()!=DWRITE_PIXEL_GEOMETRY_FLAT&&source->GetClearTypeLevel()>0.f;
        profile=hash;monitor=next;
        return profile;
    }
    IDWriteFontFace* face(unsigned id,unsigned index) {
        if(id>=faces.size()||!dw)return nullptr;
        auto& slot=faces[id];
        if(slot.attempted&&slot.index==index)return slot.face.Get();
        slot.face.Reset();slot.attempted=true;slot.index=index;
        wchar_t dir[MAX_PATH+1]{};
        const UINT len=GetWindowsDirectoryW(dir,MAX_PATH);
        if(!len||len>=MAX_PATH)return nullptr;
        const auto path=std::wstring(dir)+L"\\Fonts\\"+files[id];
        ComPtr<IDWriteFontFile> f;
        if(FAILED(dw->CreateFontFileReference(path.c_str(),nullptr,f.GetAddressOf())))return nullptr;
        BOOL supported=FALSE;DWRITE_FONT_FILE_TYPE file_type;DWRITE_FONT_FACE_TYPE face_type;UINT32 count=0;
        if(FAILED(f->Analyze(&supported,&file_type,&face_type,&count))||!supported||index>=count)return nullptr;
        IDWriteFontFile* fonts[]={f.Get()};
        if(FAILED(dw->CreateFontFace(face_type,1,fonts,index,DWRITE_FONT_SIMULATIONS_NONE,slot.face.GetAddressOf())))return nullptr;
        return slot.face.Get();
    }
};

static Engine& engine() { thread_local Engine value; return value; }
extern "C" std::uint64_t mtt_native_glyph_profile(std::uintptr_t hwnd) noexcept {
    try {return engine().refresh(reinterpret_cast<HWND>(hwnd));}catch(...){return 0;}
}

// Caller-owned output buffers are capacity-checked before any write. Gray and
// RGB are independent coverage planes. RGB never replaces the grayscale alpha.
extern "C" int mtt_native_glyph_mask(unsigned font,unsigned index,unsigned glyph,float size,float frac,
    std::uintptr_t hwnd,std::uint64_t expected_profile,unsigned light_text,unsigned allow_rgb,
    MttGlyphMask* out,std::uint8_t* gray,std::uint8_t* rgb,int capacity) noexcept {
    try {
        if(!out||!gray||capacity<=0||!std::isfinite(size)||size<4.f||size>120.f||
            !std::isfinite(frac)||frac<0.f||frac>=1.f||glyph>65535)return 0;
        auto& e=engine();
        if((!e.gray_params||e.profile!=expected_profile)&&!e.refresh(reinterpret_cast<HWND>(hwnd)))return 0;
        auto* face=e.face(font,index);
        if(!face||glyph>=face->GetGlyphCount()||!e.d2d||!e.wic||!e.gray_params)return 0;
        const int center=static_cast<int>(std::ceil(size*2.f))+8,n=center*2+8;
        const bool light=light_text!=0;
        const auto id=static_cast<UINT16>(glyph);FLOAT advance=0;DWRITE_GLYPH_OFFSET offset{};
        DWRITE_GLYPH_RUN run{};
        run.fontFace=face;run.fontEmSize=size;run.glyphCount=1;run.glyphIndices=&id;
        run.glyphAdvances=&advance;run.glyphOffsets=&offset;
        if(!e.gray.prepare(e.wic.Get(),e.d2d.Get(),n)||!e.gray.paint(e.gray_params.Get(),run,center,frac,light,false))return 0;
        const bool use_rgb=rgb&&allow_rgb&&e.rgb_allowed&&e.rgb_params&&
            e.rgb.prepare(e.wic.Get(),e.d2d.Get(),n)&&e.rgb.paint(e.rgb_params.Get(),run,center,frac,light,true);
        int l=n,t=n,r=0,b=0;
        for(int y=0;y<n;++y)for(int x=0;x<n;++x) {
            const auto i=static_cast<size_t>(y)*n+x;
            if(e.gray.coverage(i,1,light)||(use_rgb&&(e.rgb.coverage(i,0,light)||
                e.rgb.coverage(i,1,light)||e.rgb.coverage(i,2,light)))) {
                l=std::min(l,x);t=std::min(t,y);r=std::max(r,x+1);b=std::max(b,y+1);
            }
        }
        if(l>=r||t>=b){*out={0,0,0,0,0};return 1;}
        if(l==0||t==0||r==n||b==n||static_cast<size_t>(r-l)*(b-t)>static_cast<size_t>(capacity))return 0;
        *out={l-center,t-center,r-l,b-t,use_rgb?1U:0U};
        for(int y=t;y<b;++y)for(int x=l;x<r;++x) {
            const auto i=static_cast<size_t>(y)*n+x,d=static_cast<size_t>(y-t)*(r-l)+x-l;
            gray[d]=e.gray.coverage(i,1,light);
            if(use_rgb)for(unsigned c=0;c<3;++c)rgb[d*3+c]=e.rgb.coverage(i,c,light);
        }
        return 1;
    }catch(...){return 0;}
}
