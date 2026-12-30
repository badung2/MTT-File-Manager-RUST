// Probe only: native grayscale coverage of installed default font-face glyph IDs.
#define NOMINMAX
#include <windows.h>
#include <dwrite.h>
#include <d2d1.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <algorithm>
#include <cmath>
#include <string>
#include <vector>
using Microsoft::WRL::ComPtr;
struct NativeMask { int x,y,w,h; };
struct Engine {
    HRESULT co;
    ComPtr<IDWriteFactory> dw;
    ComPtr<ID2D1Factory> d2d;
    ComPtr<IWICImagingFactory> wic;
    ComPtr<IDWriteRenderingParams> params[4];
    ComPtr<IDWriteFontFace> faces[2];
    Engine():co(CoInitializeEx(nullptr, COINIT_MULTITHREADED)) {
        if(FAILED(co) && co!=RPC_E_CHANGED_MODE) return;
        if(FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED,__uuidof(IDWriteFactory),reinterpret_cast<IUnknown**>(dw.GetAddressOf())))) return;
        if(FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED,d2d.GetAddressOf()))) return;
        if(FAILED(CoCreateInstance(CLSID_WICImagingFactory,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(wic.GetAddressOf())))) return;
        ComPtr<IDWriteRenderingParams> base;
        if(FAILED(dw->CreateRenderingParams(base.GetAddressOf()))) return;
        DWRITE_RENDERING_MODE modes[]={DWRITE_RENDERING_MODE_NATURAL_SYMMETRIC,DWRITE_RENDERING_MODE_NATURAL,
            DWRITE_RENDERING_MODE_GDI_NATURAL,DWRITE_RENDERING_MODE_GDI_CLASSIC};
        for (int i=0;i<4;++i) {
            dw->CreateCustomRenderingParams(base->GetGamma(),base->GetEnhancedContrast(),0.0f,
                DWRITE_PIXEL_GEOMETRY_FLAT,modes[i],params[i].GetAddressOf());
        }
        wchar_t win[MAX_PATH+1]={};
        if(!GetWindowsDirectoryW(win,MAX_PATH)) return;
        const wchar_t* files[]={L"SegUIVar.ttf",L"malgun.ttf"};
        for(int i=0;i<2;i++){
            std::wstring path=std::wstring(win)+L"\\Fonts\\"+files[i];
            ComPtr<IDWriteFontFile> file;
            if(FAILED(dw->CreateFontFileReference(path.c_str(),nullptr,file.GetAddressOf()))) continue;
            BOOL supported=FALSE; DWRITE_FONT_FILE_TYPE type; DWRITE_FONT_FACE_TYPE faceType; UINT32 count=0;
            if(FAILED(file->Analyze(&supported,&type,&faceType,&count))||!supported||!count) continue;
            IDWriteFontFile* fileset[]={file.Get()};
            dw->CreateFontFace(faceType,1,fileset,0,DWRITE_FONT_SIMULATIONS_NONE,faces[i].GetAddressOf());
        }
    }
    ~Engine(){ for(auto& f:faces)f.Reset();for(auto& param:params)param.Reset();wic.Reset();d2d.Reset();dw.Reset();if(SUCCEEDED(co)) CoUninitialize(); }
};
extern "C" int probe_native_glyph(int font,unsigned glyph,float size,float frac,int mode,NativeMask* out,unsigned char* alpha,int capacity) noexcept {
    try {
        thread_local Engine e;
        if(font<0||font>1||!e.faces[font]||mode<0||mode>3||!e.params[mode]||!e.d2d||!e.wic||!(size>0&&size<=80)||glyph>65535||glyph>=e.faces[font]->GetGlyphCount())return 0;
        const int center=int(std::ceil(size*2))+8,n=center*2+8;
        ComPtr<IWICBitmap> bm;
        if(FAILED(e.wic->CreateBitmap(n,n,GUID_WICPixelFormat32bppPBGRA,WICBitmapCacheOnLoad,bm.GetAddressOf())))return 0;
        auto props=D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE,D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,D2D1_ALPHA_MODE_PREMULTIPLIED),96,96);
        ComPtr<ID2D1RenderTarget> rt;
        if(FAILED(e.d2d->CreateWicBitmapRenderTarget(bm.Get(),props,rt.GetAddressOf())))return 0;
        ComPtr<ID2D1SolidColorBrush> white;
        if(FAILED(rt->CreateSolidColorBrush(D2D1::ColorF(1,1,1,1),white.GetAddressOf())))return 0;
        UINT16 id=static_cast<UINT16>(glyph); FLOAT advance=0;
        DWRITE_GLYPH_OFFSET offset{}; DWRITE_GLYPH_RUN run{};
        run.fontFace=e.faces[font].Get();run.fontEmSize=size;run.glyphCount=1;run.glyphIndices=&id;run.glyphAdvances=&advance;run.glyphOffsets=&offset;
        rt->SetTextRenderingParams(e.params[mode].Get());rt->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
        rt->BeginDraw();rt->Clear(D2D1::ColorF(0,0,0,0));
        rt->DrawGlyphRun(D2D1::Point2F(center+frac,static_cast<float>(center)),&run,white.Get(),mode==2? DWRITE_MEASURING_MODE_GDI_NATURAL :
            mode==3? DWRITE_MEASURING_MODE_GDI_CLASSIC : DWRITE_MEASURING_MODE_NATURAL);
        if(FAILED(rt->EndDraw()))return 0;
        std::vector<unsigned char> rgba(static_cast<size_t>(n)*n*4);
        if(FAILED(bm->CopyPixels(nullptr,n*4,static_cast<UINT>(rgba.size()),rgba.data())))return 0;
        int l=n,t=n,r=0,b=0;
        for(int y=0;y<n;y++)for(int x=0;x<n;x++)if(rgba[(y*n+x)*4+3]){l=std::min(l,x);t=std::min(t,y);r=std::max(r,x+1);b=std::max(b,y+1);}
        if(l>=r||t>=b){*out={0,0,0,0};return 1;}
        if(l==0||t==0||r==n||b==n||(r-l)*(b-t)>capacity)return 0;
        *out={l-center,t-center,r-l,b-t};
        for(int y=t;y<b;y++)for(int x=l;x<r;x++)alpha[(y-t)*(r-l)+x-l]=rgba[(y*n+x)*4+3];
        return 1;
    }catch(...){return 0;}
}
