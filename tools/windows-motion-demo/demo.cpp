// Standalone animation comparison. No BD Explorer settings, processes or files.
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <windowsx.h>
#include <d3d11.h>
#include <dxgi.h>
#include <dcomp.h>
#include <dwmapi.h>
#include <d2d1.h>
#include <d2d1helper.h>
#include <dwrite.h>
#include <wrl/client.h>
#include <algorithm>
#include <string>
#include <cwchar>

using Microsoft::WRL::ComPtr;
constexpr wchar_t kController[] = L"BDMotionDemoController";
constexpr wchar_t kPreview[] = L"BDMotionDemoPreview";
constexpr int kA = 1001, kB = 1002, kC = 1003;
constexpr float kOpacity = .25f, kScale = .9625f;

struct State {
    HWND controller{}, preview{};
    UINT width{}, height{};
    ComPtr<IDCompositionDevice> composition;
    ComPtr<IDCompositionTarget> target;
    ComPtr<IDCompositionSurface> surface;
    ComPtr<IDCompositionVisual> visual;
    ComPtr<IDCompositionVisual3> visual3;
    HFONT font{};
} g;

static void check(HRESULT hr) { if (FAILED(hr)) throw hr; }
static bool motion_enabled() {
    BOOL client = FALSE;
    ANIMATIONINFO ai{sizeof(ai), 0};
    return SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &client, 0)
        && SystemParametersInfoW(SPI_GETANIMATION, sizeof(ai), &ai, 0)
        && client && ai.iMinAnimate;
}

static void reset_visual() {
    if (!g.composition || !g.visual || !g.visual3) return;
    g.visual->SetTransform(static_cast<IDCompositionTransform*>(nullptr));
    g.visual3->SetOpacity(1.f);
    g.composition->Commit();
}

static ComPtr<IDCompositionAnimation> curve(float initial, double seconds) {
    ComPtr<IDCompositionAnimation> animation;
    check(g.composition->CreateAnimation(&animation));
    const float d = static_cast<float>(seconds), r = 1.f - initial;
    check(animation->AddCubic(0., initial, 3.f*r/d, -3.f*r/(d*d), r/(d*d*d)));
    check(animation->End(seconds, 1.f));
    return animation;
}

static void animate(bool scale, double seconds) {
    auto opacity = curve(kOpacity, seconds);
    ComPtr<IDCompositionScaleTransform> transform;
    if (scale) {
        check(g.composition->CreateScaleTransform(&transform));
        auto growth = curve(kScale, seconds);
        check(transform->SetCenterX(g.width / 2.f));
        check(transform->SetCenterY(g.height / 2.f));
        check(transform->SetScaleX(growth.Get()));
        check(transform->SetScaleY(growth.Get()));
    }
    check(g.visual->SetTransform(transform.Get()));
    check(g.visual3->SetOpacity(opacity.Get()));
    check(g.composition->Commit());
}

static void paint_mock(IDXGISurface* dxgi, POINT offset) {
    ComPtr<ID2D1Factory> factory;
    check(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, factory.GetAddressOf()));
    ComPtr<ID2D1RenderTarget> rt;
    check(factory->CreateDxgiSurfaceRenderTarget(dxgi,
        D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_DEFAULT,
            D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED), 96.f, 96.f), &rt));
    ComPtr<IDWriteFactory> write;
    check(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
        reinterpret_cast<IUnknown**>(write.GetAddressOf())));
    ComPtr<IDWriteTextFormat> normal, heading, smallText;
    auto text_format = [&](float size, DWRITE_FONT_WEIGHT weight, IDWriteTextFormat** result) {
        check(write->CreateTextFormat(L"Segoe UI", nullptr, weight, DWRITE_FONT_STYLE_NORMAL,
            DWRITE_FONT_STRETCH_NORMAL, size, L"en-US", result));
    };
    text_format(15.f, DWRITE_FONT_WEIGHT_NORMAL, normal.GetAddressOf());
    text_format(17.f, DWRITE_FONT_WEIGHT_SEMI_BOLD, heading.GetAddressOf());
    text_format(13.f, DWRITE_FONT_WEIGHT_NORMAL, smallText.GetAddressOf());
    ComPtr<ID2D1SolidColorBrush> brush;
    check(rt->CreateSolidColorBrush(D2D1::ColorF(0xffffff), &brush));
    const float W = static_cast<float>(g.width), H = static_cast<float>(g.height);
    auto rect = [&](float x,float y,float r,float b,UINT color) {
        brush->SetColor(D2D1::ColorF(color)); rt->FillRectangle(D2D1::RectF(x,y,r,b),brush.Get());
    };
    auto label = [&](const wchar_t* value,float x,float y,float r,float b,IDWriteTextFormat* format, UINT color) {
        brush->SetColor(D2D1::ColorF(color));
        rt->DrawText(value, static_cast<UINT32>(wcslen(value)), format, D2D1::RectF(x,y,r,b), brush.Get(),
                     D2D1_DRAW_TEXT_OPTIONS_CLIP);
    };
    rt->BeginDraw();
    rt->SetTransform(D2D1::Matrix3x2F::Translation(static_cast<float>(offset.x),static_cast<float>(offset.y)));
    rt->PushAxisAlignedClip(D2D1::RectF(0,0,W,H),D2D1_ANTIALIAS_MODE_ALIASED);
    // Draw all pixels opaque; margins during a visual transform are native
    // composition transparency, not black or uninitialized fixture pixels.
    rect(0,0,W,H,0x282a2e);
    rect(0,0,W,45,0x202124);
    rect(12,7,255,45,0x323437);
    rect(25,17,39,28,0xe3b24e);
    label(L"BD Explorer  |  Motion preview",48,11,320,42,heading.Get(),0xf0f1f3);
    label(L"×",W-33,7,W,37,heading.Get(),0xf2f2f2);
    rect(0,45,W,97,0x2e3034);
    rect(167,55,W-248,87,0x383b40);
    label(L"‹    ›    ↑",18,57,160,88,heading.Get(),0xe0e1e3);
    label(L"This PC  ›  Documents",181,60,W-252,91,normal.Get(),0xf2f2f3);
    rect(W-237,55,W-12,87,0x383b40);
    label(L"Search Documents",W-225,60,W-13,90,smallText.Get(),0xb7b9bd);
    rect(0,97,W,139,0x292b2f);
    label(L"+ New     Cut     Copy     Paste     Rename     Delete    ···",20,108,W-18,137,normal.Get(),0xe3e5e7);
    rect(0,139,204,H-28,0x26282b);
    rect(203,139,204,H-28,0x3a3c40);
    const wchar_t* side[] = {L"Home",L"Desktop",L"Downloads",L"Documents",L"Pictures",L"This PC",L"  Windows (C:)"};
    for (int i=0;i<7;i++) {
        float y=151.f+i*33.f;
        if(i==3) rect(6,y-1,195,y+29,0x28415c);
        rect(17,y+6,30,y+18,i<5 ? 0xe5b64d : 0x79a9e2);
        label(side[i],38,y+2,200,y+29,normal.Get(),0xe0e1e3);
    }
    rect(204,139,W,170,0x2e3034);
    label(L"Name",226,145,W*.60f,168,smallText.Get(),0xd6d7d8);
    label(L"Type",W*.61f,145,W*.80f,168,smallText.Get(),0xd6d7d8);
    label(L"Size",W*.82f,145,W-10,168,smallText.Get(),0xd6d7d8);
    const wchar_t* names[]={L"Archive",L"Desktop",L"Projects",L"Reports",L"Opening demo.txt",L"Reference.pdf",L"Screenshot.png",L"Notes.md"};
    const wchar_t* types[]={L"File folder",L"File folder",L"File folder",L"File folder",L"Text document",L"PDF document",L"PNG image",L"Markdown"};
    const wchar_t* sizes[]={L"",L"",L"",L"",L"2 KB",L"48 KB",L"184 KB",L"1 KB"};
    for(int i=0;i<8;i++){
        float y=176.f+i*32.f;if(y+30>H-28)break;
        if(i==2)rect(212,y-2,W-9,y+28,0x283c5a);
        rect(225,y+5,242,y+20,i<4?0xe5b64d:0xd1d9e4);
        if(i<4)rect(225,y+2,232,y+7,0xf1c96b);
        label(names[i],253,y+1,W*.59f,y+29,normal.Get(),0xf2f2f2);
        label(types[i],W*.61f,y+2,W*.81f,y+28,smallText.Get(),0xbec1c5);
        label(sizes[i],W*.82f,y+2,W-12,y+28,smallText.Get(),0xbec1c5);
    }
    rect(0,H-28,W,H,0x202124);
    label(L"8 items     |     This is an animation-only mock. Close X to compare again.",13,H-23,W-8,H,smallText.Get(),0xbfc1c7);
    rt->PopAxisAlignedClip();
    check(rt->EndDraw());
}

static void init_composition() {
    ComPtr<ID3D11Device> device;
    const UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    HRESULT hr = D3D11CreateDevice(nullptr,D3D_DRIVER_TYPE_HARDWARE,nullptr,flags,nullptr,0,
        D3D11_SDK_VERSION,&device,nullptr,nullptr);
    if(FAILED(hr)) check(D3D11CreateDevice(nullptr,D3D_DRIVER_TYPE_WARP,nullptr,flags,nullptr,0,
        D3D11_SDK_VERSION,&device,nullptr,nullptr));
    ComPtr<IDXGIDevice> dxgi;
    check(device.As(&dxgi));
    check(DCompositionCreateDevice2(dxgi.Get(),IID_PPV_ARGS(&g.composition)));
    check(g.composition->CreateTargetForHwnd(g.preview,FALSE,&g.target));
    check(g.composition->CreateVisual(&g.visual));
    check(g.visual.As(&g.visual3));
    check(g.composition->CreateSurface(g.width,g.height,DXGI_FORMAT_B8G8R8A8_UNORM,
        DXGI_ALPHA_MODE_PREMULTIPLIED,&g.surface));
    ComPtr<IDXGISurface> drawing;
    POINT offset{};
    check(g.surface->BeginDraw(nullptr,IID_PPV_ARGS(&drawing),&offset));
    try { paint_mock(drawing.Get(),offset); }
    catch (...) { drawing.Reset();g.surface->EndDraw();throw; }
    drawing.Reset();
    check(g.surface->EndDraw());
    check(g.visual->SetContent(g.surface.Get()));
    check(g.target->SetRoot(g.visual.Get()));
    check(g.composition->Commit());
    // Pre-render the static fixture once. No show-path wait or repaint loop.
    check(g.composition->WaitForCommitCompletion());
}

static void show_preview(int mode) {
    if (IsWindowVisible(g.preview)) { SetForegroundWindow(g.preview); return; }
    const BOOL yes=TRUE,no=FALSE;
    const bool cloaked=SUCCEEDED(DwmSetWindowAttribute(g.preview,DWMWA_CLOAK,&yes,sizeof(yes)));
    if (cloaked) { ShowWindow(g.preview,SW_SHOW); SetForegroundWindow(g.preview); }
    try {
        reset_visual();
        if(motion_enabled()) animate(mode!=kA,mode==kA?.12:(mode==kB?.18:.25));
    } catch (...) {
        reset_visual();
        if(cloaked) DwmSetWindowAttribute(g.preview,DWMWA_CLOAK,&no,sizeof(no));
        ShowWindow(g.preview,SW_SHOW);
        MessageBoxW(g.preview,L"Native DirectComposition animation was unavailable.",L"BD Explorer demo",MB_OK | MB_ICONWARNING);
        return;
    }
    if(cloaked && FAILED(DwmSetWindowAttribute(g.preview,DWMWA_CLOAK,&no,sizeof(no)))) {
        reset_visual();
        ShowWindow(g.preview,SW_HIDE);
        if(FAILED(DwmSetWindowAttribute(g.preview,DWMWA_CLOAK,&no,sizeof(no)))) {
            MessageBoxW(g.controller,L"Could not reveal the preview window.",L"BD Explorer demo",MB_OK|MB_ICONERROR);
            return;
        }
        ShowWindow(g.preview,SW_SHOW);
    } else if(!cloaked) ShowWindow(g.preview,SW_SHOW);
    SetForegroundWindow(g.preview);
}
static void close_preview() {
    // Match the product: ordinary Windows native hide comes first.
    ShowWindow(g.preview,SW_HIDE);
    reset_visual();
}

static LRESULT CALLBACK PreviewProc(HWND hwnd,UINT message,WPARAM wp,LPARAM lp) {
    switch(message) {
        case WM_NCCALCSIZE: return 0;  // borderless root like the product
        case WM_NCHITTEST: return HTCLIENT;  // fixed geometry; the mock draws its own X
        case WM_CLOSE: close_preview();return 0;
        case WM_KEYDOWN: if(wp==VK_ESCAPE){close_preview();return 0;}break;
        case WM_LBUTTONUP:
            if(GET_X_LPARAM(lp)>=static_cast<int>(g.width)-46 && GET_Y_LPARAM(lp)>=0 && GET_Y_LPARAM(lp)<45) {
                close_preview();return 0;
            }break;
        case WM_ERASEBKGND: return 1;
        case WM_PAINT: { PAINTSTRUCT ps{};BeginPaint(hwnd,&ps);EndPaint(hwnd,&ps);return 0; }
    }
    return DefWindowProcW(hwnd,message,wp,lp);
}
static LRESULT CALLBACK ControllerProc(HWND hwnd,UINT message,WPARAM wp,LPARAM lp) {
    if(message==WM_COMMAND && HIWORD(wp)==BN_CLICKED && LOWORD(wp)>=kA && LOWORD(wp)<=kC) {
        show_preview(LOWORD(wp)); return 0;
    }
    if(message==WM_CLOSE){DestroyWindow(hwnd);return 0;}
    if(message==WM_DESTROY){if(g.preview)DestroyWindow(g.preview);g.preview=nullptr;PostQuitMessage(0);return 0;}
    return DefWindowProcW(hwnd,message,wp,lp);
}
static HWND control(HWND parent,const wchar_t* cls,const wchar_t* title,DWORD style,int x,int y,int w,int h,int id=0){
    HWND child=CreateWindowExW(0,cls,title,WS_CHILD|WS_VISIBLE|style,x,y,w,h,parent,reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)),GetModuleHandleW(nullptr),nullptr);
    if(!child)throw HRESULT_FROM_WIN32(GetLastError());
    SendMessageW(child,WM_SETFONT,reinterpret_cast<WPARAM>(g.font),TRUE);
    return child;
}
static void register_class(const wchar_t* name,WNDPROC proc,HBRUSH background=nullptr){
    WNDCLASSW wc{};wc.hInstance=GetModuleHandleW(nullptr);wc.lpfnWndProc=proc;wc.lpszClassName=name;
    wc.hCursor=LoadCursorW(nullptr,IDC_ARROW);wc.hbrBackground=background;wc.hIcon=LoadIconW(nullptr,IDI_APPLICATION);
    if(!RegisterClassW(&wc))throw HRESULT_FROM_WIN32(GetLastError());
}
int WINAPI wWinMain(HINSTANCE instance,HINSTANCE,LPWSTR,int) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const HRESULT co=CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED);
    int code=0;
    try{
        register_class(kController,ControllerProc,reinterpret_cast<HBRUSH>(COLOR_WINDOW+1));
        register_class(kPreview,PreviewProc);
        RECT work{};SystemParametersInfoW(SPI_GETWORKAREA,0,&work,0);
        g.width=static_cast<UINT>(std::max(540L,std::min(1050L,(work.right-work.left)-70)));
        g.height=static_cast<UINT>(std::max(420L,std::min(630L,(work.bottom-work.top)-80)));
        g.preview=CreateWindowExW(WS_EX_APPWINDOW|WS_EX_NOREDIRECTIONBITMAP,kPreview,L"BD Explorer - Motion fixture",WS_OVERLAPPEDWINDOW,
            work.left+(work.right-work.left-static_cast<int>(g.width))/2,
            work.top+(work.bottom-work.top-static_cast<int>(g.height))/2,g.width,g.height,
            nullptr,nullptr,instance,nullptr);
        if(!g.preview)throw HRESULT_FROM_WIN32(GetLastError());
        init_composition();
        RECT panel{0,0,430,238};AdjustWindowRectEx(&panel,WS_OVERLAPPED|WS_CAPTION|WS_SYSMENU|WS_MINIMIZEBOX,FALSE,0);
        g.controller=CreateWindowW(kController,L"BD Explorer | Animation preview",WS_OVERLAPPED|WS_CAPTION|WS_SYSMENU|WS_MINIMIZEBOX,
            work.left+20,work.top+20,panel.right-panel.left,panel.bottom-panel.top,nullptr,nullptr,instance,nullptr);
        if(!g.controller)throw HRESULT_FROM_WIN32(GetLastError());
        g.font=static_cast<HFONT>(GetStockObject(DEFAULT_GUI_FONT));
        control(g.controller,L"STATIC",L"Animation-only demo  |  Close the preview with X or Esc to replay.",SS_LEFT,14,12,402,36);
        control(g.controller,L"BUTTON",L"A. Current - fade only, 120 ms",BS_PUSHBUTTON|WS_TABSTOP,14,52,402,35,kA);
        control(g.controller,L"BUTTON",L"B. Proposed - centered scale + fade, 180 ms",BS_PUSHBUTTON|WS_TABSTOP,14,93,402,35,kB);
        control(g.controller,L"BUTTON",L"C. Slower - centered scale + fade, 250 ms",BS_PUSHBUTTON|WS_TABSTOP,14,134,402,35,kC);
        control(g.controller,L"STATIC",motion_enabled()?L"Windows animations: ON.  X uses the real native close.":L"Windows animations: OFF.  Demo honors reduced motion.",
            SS_LEFT,14,183,402,25);
        control(g.controller,L"STATIC",L"Preview comparison only; not a production launch-speed test.",SS_LEFT,14,207,402,20);
        ShowWindow(g.controller,SW_SHOWNORMAL);UpdateWindow(g.controller);
        MSG msg{};while(GetMessageW(&msg,nullptr,0,0)>0){TranslateMessage(&msg);DispatchMessageW(&msg);}
    }catch(HRESULT hr){
        wchar_t text[128];swprintf_s(text,L"Could not initialize the standalone motion preview (HRESULT 0x%08X).",static_cast<unsigned>(hr));
        MessageBoxW(nullptr,text,L"BD Explorer animation preview",MB_OK|MB_ICONERROR);code=1;
    }
    if(g.preview)DestroyWindow(g.preview);
    g.visual3.Reset();g.visual.Reset();g.surface.Reset();g.target.Reset();g.composition.Reset();
    if(SUCCEEDED(co))CoUninitialize();
    return code;
}
