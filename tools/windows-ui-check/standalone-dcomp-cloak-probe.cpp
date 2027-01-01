// Diagnostic-only: synthetic pixels and disposable Windows runner. No product or user profile.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <windowsx.h>
#include <dwmapi.h>
#include <dcomp.h>
#include <d3d12.h>
#include <d3d12sdklayers.h>
#include <dxgi1_4.h>
#include <wrl/client.h>
#include <psapi.h>
#include <UIAutomation.h>
#include <mmsystem.h>
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>
#include <limits>
#include <iomanip>
using Microsoft::WRL::ComPtr;
using Clock = std::chrono::steady_clock;
using Time = Clock::time_point;
static constexpr int W=480,H=320;
struct Color { double r,g,b; };
using Pattern=std::array<Color,4>;
static const Color Bg{108,98,106};
static const Pattern Patterns[]={
  {{{220,50,50},{220,55,175},{245,165,70},{180,45,40}}},
  {{{30,180,230},{50,210,130},{60,80,220},{25,140,180}}},
  {{{230,200,30},{160,50,220},{210,80,140},{180,220,40}}},
  {{{30,220,80},{30,70,230},{190,240,60},{60,160,210}}}
};
static const wchar_t* TargetTitle=L"BD DComp Synthetic Probe";
static HWND Target=nullptr,Background=nullptr;
static unsigned TargetClicks=0,BackgroundClicks=0;
static std::ofstream results("result.csv"),samples("samples.csv"),presents("present.csv");
static double Ms(Time t){return std::chrono::duration<double,std::milli>(Clock::now()-t).count();}
static void Check(HRESULT hr,const char* what){if(FAILED(hr)){std::ostringstream s;s<<what<<" HRESULT 0x"<<std::hex<<static_cast<unsigned>(hr);throw std::runtime_error(s.str());}}
static void CheckBool(bool ok,const char* s){if(!ok)throw std::runtime_error(s);}
static void Pump(){MSG m;while(PeekMessageW(&m,nullptr,0,0,PM_REMOVE)){if(m.message==WM_QUIT)throw std::runtime_error("Unexpected WM_QUIT");TranslateMessage(&m);DispatchMessageW(&m);}}
static void Pause(int duration){auto t=Clock::now();while(Ms(t)<duration){Pump();Sleep(2);}}
static DWORD Cloaked(HWND w){DWORD x=0;Check(DwmGetWindowAttribute(w,DWMWA_CLOAKED,&x,sizeof(x)),"get DWM cloak");return x;}
static void Cloak(HWND w,bool v){BOOL x=v?TRUE:FALSE;Check(DwmSetWindowAttribute(w,DWMWA_CLOAK,&x,sizeof(x)),"set DWM cloak");}
static LRESULT CALLBACK WndProc(HWND h,UINT m,WPARAM w,LPARAM l){
  if(m==WM_PAINT){PAINTSTRUCT ps;HDC dc=BeginPaint(h,&ps);RECT r;GetClientRect(h,&r);
    HBRUSH b=CreateSolidBrush(h==Background?RGB((int)Bg.r,(int)Bg.g,(int)Bg.b):RGB(0,0,0));FillRect(dc,&r,b);DeleteObject(b);EndPaint(h,&ps);return 0;}
  if(m==WM_LBUTTONDOWN){if(h==Target)++TargetClicks;else if(h==Background)++BackgroundClicks;}
  return DefWindowProcW(h,m,w,l);
}
static RECT ScreenClient(HWND w){RECT r;CheckBool(GetClientRect(w,&r),"GetClientRect");POINT p{r.left,r.top};CheckBool(ClientToScreen(w,&p),"ClientToScreen");return {p.x,p.y,p.x+r.right-r.left,p.y+r.bottom-r.top};}
static bool SameRect(RECT a,RECT b){return a.left==b.left&&a.top==b.top&&a.right==b.right&&a.bottom==b.bottom;}
static int ShellNameMatches(HWND tray){
  if(!tray)return -1;
  ComPtr<IUIAutomation> ui;if(FAILED(CoCreateInstance(CLSID_CUIAutomation,nullptr,CLSCTX_INPROC_SERVER,IID_PPV_ARGS(&ui))))return -1;
  ComPtr<IUIAutomationElement> root;if(FAILED(ui->ElementFromHandle(tray,&root)))return -1;
  ComPtr<IUIAutomationCondition> cond;if(FAILED(ui->CreateTrueCondition(&cond)))return -1;
  ComPtr<IUIAutomationElementArray> all;if(FAILED(root->FindAll(TreeScope_Descendants,cond.Get(),&all)))return -1;
  int n=0,count=0;if(FAILED(all->get_Length(&n)))return -1;
  for(int i=0;i<n&&i<4000;++i){ComPtr<IUIAutomationElement> e;if(FAILED(all->GetElement(i,&e)))continue;BSTR name=nullptr;
    if(SUCCEEDED(e->get_CurrentName(&name))&&name){std::wstring s(name);if(s.find(TargetTitle)!=std::wstring::npos)++count;SysFreeString(name);}}
  return count;
}
static int TaskbarMatches(){return ShellNameMatches(FindWindowW(L"Shell_TrayWnd",nullptr));}
static BOOL CALLBACK FindSwitchUi(HWND h,LPARAM p){
 if(!IsWindowVisible(h))return TRUE;wchar_t cls[256]{};GetClassNameW(h,cls,256);
 std::wstring s=cls;
 if(s.find(L"MultitaskingViewFrame")!=std::wstring::npos||s.find(L"TaskSwitcherWnd")!=std::wstring::npos){*reinterpret_cast<HWND*>(p)=h;return FALSE;}
 return TRUE;
}
static void Key(INPUT& i,WORD k,bool up){i={};i.type=INPUT_KEYBOARD;i.ki.wVk=k;i.ki.dwFlags=up?KEYEVENTF_KEYUP:0;}
static int AltTabMatches(){
 // A fresh CI desktop only. Cancel the shell switcher before releasing Alt,
 // even when the host does not expose its UIA tree.
 if(GetAsyncKeyState(VK_MENU)&0x8000)return -1;
 INPUT open[3]{},cancel[3]{};
 Key(open[0],VK_MENU,false);Key(open[1],VK_TAB,false);Key(open[2],VK_TAB,true);
 Key(cancel[0],VK_ESCAPE,false);Key(cancel[1],VK_ESCAPE,true);Key(cancel[2],VK_MENU,true);
 if(SendInput(3,open,sizeof(INPUT))!=3){SendInput(3,cancel,sizeof(INPUT));return -1;}
 int n=-1;try{Pause(180);HWND switcher=nullptr;EnumWindows(FindSwitchUi,reinterpret_cast<LPARAM>(&switcher));n=ShellNameMatches(switcher);}
 catch(...){SendInput(3,cancel,sizeof(INPUT));throw;}
 SendInput(3,cancel,sizeof(INPUT));Pause(80);return n;
}
struct Grab{
 HDC screen=nullptr,mem=nullptr;HBITMAP bmp=nullptr;HGDIOBJ previous=nullptr;uint32_t* data=nullptr;RECT rect{};
 explicit Grab(RECT r):rect(r){CheckBool(r.right-r.left==W&&r.bottom-r.top==H,"Unexpected client size");screen=GetDC(nullptr);mem=CreateCompatibleDC(screen);BITMAPINFO bmi{};bmi.bmiHeader.biSize=sizeof(BITMAPINFOHEADER);bmi.bmiHeader.biWidth=W;bmi.bmiHeader.biHeight=-H;bmi.bmiHeader.biPlanes=1;bmi.bmiHeader.biBitCount=32;bmi.bmiHeader.biCompression=BI_RGB;bmp=CreateDIBSection(mem,&bmi,DIB_RGB_COLORS,reinterpret_cast<void**>(&data),nullptr,0);CheckBool(bmp&&data,"capture bitmap allocation");previous=SelectObject(mem,bmp);}
 ~Grab(){if(mem&&previous)SelectObject(mem,previous);if(bmp)DeleteObject(bmp);if(mem)DeleteDC(mem);if(screen)ReleaseDC(nullptr,screen);}
 bool Capture(){return BitBlt(mem,0,0,W,H,screen,rect.left,rect.top,SRCCOPY|CAPTUREBLT)!=0;}
 Color Pixel(int x,int y)const{auto p=data[y*W+x];return {double((p>>16)&255),double((p>>8)&255),double(p&255)};}
 Pattern Read()const{return {Pixel(W/4,H/4),Pixel(3*W/4,H/4),Pixel(W/4,3*H/4),Pixel(3*W/4,3*H/4)};}
 double BlackFraction()const{unsigned cnt=0;for(int y=8;y<H-8;y+=4)for(int x=8;x<W-8;x+=4){Color p=Pixel(x,y);cnt+=(p.r<25&&p.g<25&&p.b<25);}return (double)cnt/(((W-16+3)/4)*((H-16+3)/4));}
 void Save(const std::string& name)const{BITMAPFILEHEADER fh{};fh.bfType=0x4d42;fh.bfOffBits=sizeof(fh)+sizeof(BITMAPINFOHEADER);fh.bfSize=fh.bfOffBits+W*H*4;BITMAPINFOHEADER ih{};ih.biSize=sizeof(ih);ih.biWidth=W;ih.biHeight=-H;ih.biPlanes=1;ih.biBitCount=32;ih.biCompression=BI_RGB;ih.biSizeImage=W*H*4;std::ofstream f(name,std::ios::binary);f.write(reinterpret_cast<char*>(&fh),sizeof(fh));f.write(reinterpret_cast<char*>(&ih),sizeof(ih));f.write(reinterpret_cast<const char*>(data),W*H*4);}
};
struct Match{int index=-1;double alpha=0,err=0;};
static Match Classify(const Pattern& p){
 bool bg=true;for(auto a:p)bg=bg&&std::abs(a.r-Bg.r)<12&&std::abs(a.g-Bg.g)<12&&std::abs(a.b-Bg.b)<12;
 if(bg)return {-2,0,0};
 Match best{-1,0,1e9};
 for(int k=0;k<4;++k){double num=0,den=0;for(int j=0;j<4;++j){
   const auto q=Patterns[k][j],a=p[j];const double v[3]={q.r-Bg.r,q.g-Bg.g,q.b-Bg.b},u[3]={a.r-Bg.r,a.g-Bg.g,a.b-Bg.b};
   for(int i=0;i<3;++i){num+=v[i]*u[i];den+=v[i]*v[i];}}
   double alpha=std::clamp(num/den,0.0,1.0),err=0;
   for(int j=0;j<4;++j){const auto q=Patterns[k][j],a=p[j];double r=a.r-(Bg.r+alpha*(q.r-Bg.r)),g=a.g-(Bg.g+alpha*(q.g-Bg.g)),b=a.b-(Bg.b+alpha*(q.b-Bg.b));err+=r*r+g*g+b*b;}
   err=std::sqrt(err/12);if(alpha>=0.13&&err<best.err)best={k,alpha,err};}
 if(best.err>21)best.index=-1;
 return best;
}
struct Resources{double cpu=0,ws=0,priv=0,local=0,nonlocal=0;};
static double FtMs(FILETIME f){ULARGE_INTEGER u;u.LowPart=f.dwLowDateTime;u.HighPart=f.dwHighDateTime;return u.QuadPart/10000.0;}
struct Renderer{
 ComPtr<IDXGIFactory4> factory;ComPtr<IDXGIAdapter1> adapter;ComPtr<IDXGIAdapter3> adapter3;ComPtr<ID3D12Device> dev;
 ComPtr<ID3D12CommandQueue> render,present;ComPtr<ID3D12CommandAllocator> alloc;ComPtr<ID3D12GraphicsCommandList> list;
 ComPtr<ID3D12Fence> f1,f2;ComPtr<ID3D12DescriptorHeap> heap;ComPtr<IDXGISwapChain3> chain;
 std::array<ComPtr<ID3D12Resource>,2> buffers;UINT stride=0;uint64_t serial=0;HANDLE event=nullptr;
 ComPtr<IDCompositionDevice> comp;ComPtr<IDCompositionTarget> target;ComPtr<IDCompositionVisual> visual;ComPtr<IDCompositionVisual3> visual3;
 bool warp=false;int swapEffect=(int)DXGI_SWAP_EFFECT_FLIP_DISCARD;
 explicit Renderer(HWND hwnd){
  Check(CreateDXGIFactory2(0,IID_PPV_ARGS(&factory)),"factory");
  for(UINT i=0;;++i){ComPtr<IDXGIAdapter1>a;if(factory->EnumAdapters1(i,&a)==DXGI_ERROR_NOT_FOUND)break;DXGI_ADAPTER_DESC1 d{};a->GetDesc1(&d);if((d.Flags&DXGI_ADAPTER_FLAG_SOFTWARE)||std::wstring(d.Description).find(L"Microsoft Basic Render Driver")!=std::wstring::npos)continue;if(SUCCEEDED(D3D12CreateDevice(a.Get(),D3D_FEATURE_LEVEL_11_0,IID_PPV_ARGS(&dev)))){adapter=a;break;}}
  if(!dev){ComPtr<IDXGIAdapter>a;Check(factory->EnumWarpAdapter(IID_PPV_ARGS(&a)),"WARP adapter");Check(a.As(&adapter),"WARP adapter1");Check(D3D12CreateDevice(adapter.Get(),D3D_FEATURE_LEVEL_11_0,IID_PPV_ARGS(&dev)),"WARP device");warp=true;}
  adapter.As(&adapter3);DXGI_ADAPTER_DESC1 ad{};adapter->GetDesc1(&ad);std::wcout<<L"Adapter: "<<ad.Description<<L", WARP="<<warp<<std::endl;
  D3D12_COMMAND_QUEUE_DESC q{};q.Type=D3D12_COMMAND_LIST_TYPE_DIRECT;Check(dev->CreateCommandQueue(&q,IID_PPV_ARGS(&render)),"render queue");Check(dev->CreateCommandQueue(&q,IID_PPV_ARGS(&present)),"present queue");
  DXGI_SWAP_CHAIN_DESC1 desc{};desc.Width=W;desc.Height=H;desc.Format=DXGI_FORMAT_B8G8R8A8_UNORM;desc.SampleDesc={1,0};desc.BufferUsage=DXGI_USAGE_RENDER_TARGET_OUTPUT;desc.BufferCount=2;desc.Scaling=DXGI_SCALING_STRETCH;desc.SwapEffect=DXGI_SWAP_EFFECT_FLIP_DISCARD;desc.AlphaMode=DXGI_ALPHA_MODE_PREMULTIPLIED;
  ComPtr<IDXGISwapChain1> sc;HRESULT hr=factory->CreateSwapChainForComposition(present.Get(),&desc,nullptr,&sc);
  if(FAILED(hr)){std::cout<<"FLIP_DISCARD unavailable hr="<<std::hex<<(unsigned)hr<<std::dec<<"; using FLIP_SEQUENTIAL, not exact product mode\n";desc.SwapEffect=DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;swapEffect=(int)desc.SwapEffect;Check(factory->CreateSwapChainForComposition(present.Get(),&desc,nullptr,&sc),"composition swapchain");}
  Check(sc.As(&chain),"swapchain3");
  Check(DCompositionCreateDevice2(nullptr,IID_PPV_ARGS(&comp)),"DComp device");
  Check(comp->CreateTargetForHwnd(hwnd,FALSE,&target),"DComp target");Check(comp->CreateVisual(&visual),"DComp visual");Check(visual.As(&visual3),"DComp visual3");
  Check(visual->SetContent(chain.Get()),"set swapchain");Check(target->SetRoot(visual.Get()),"root visual");Check(comp->Commit(),"initial DComp commit");
  D3D12_DESCRIPTOR_HEAP_DESC hd{};hd.Type=D3D12_DESCRIPTOR_HEAP_TYPE_RTV;hd.NumDescriptors=2;Check(dev->CreateDescriptorHeap(&hd,IID_PPV_ARGS(&heap)),"RTV heap");stride=dev->GetDescriptorHandleIncrementSize(D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
  for(UINT i=0;i<2;++i){Check(chain->GetBuffer(i,IID_PPV_ARGS(&buffers[i])),"swapchain buffer");auto h=heap->GetCPUDescriptorHandleForHeapStart();h.ptr+=stride*i;dev->CreateRenderTargetView(buffers[i].Get(),nullptr,h);}
  Check(dev->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT,IID_PPV_ARGS(&alloc)),"allocator");Check(dev->CreateCommandList(0,D3D12_COMMAND_LIST_TYPE_DIRECT,alloc.Get(),nullptr,IID_PPV_ARGS(&list)),"command list");Check(list->Close(),"close initial command list");
  Check(dev->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&f1)),"render fence");Check(dev->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&f2)),"present fence");event=CreateEventW(nullptr,FALSE,FALSE,nullptr);CheckBool(event!=nullptr,"native event");
 }
 ~Renderer(){if(event)CloseHandle(event);}
 bool Wait(ID3D12Fence* f,uint64_t v,double max=950){
  if(f->GetCompletedValue()>=v)return f->GetCompletedValue()!=UINT64_MAX;
  Check(f->SetEventOnCompletion(v,event),"SetEventOnCompletion");auto t=Clock::now();while(Ms(t)<max){DWORD x=MsgWaitForMultipleObjects(1,&event,FALSE,10,QS_ALLINPUT);if(x==WAIT_OBJECT_0)return f->GetCompletedValue()>=v&&f->GetCompletedValue()!=UINT64_MAX;if(x==WAIT_OBJECT_0+1)Pump();}
  return false;
 }
 struct Frame{int index;double submitMs,presentMs,gpuMs;long hr;bool gpuOk;UINT count;long statHr;UINT displayed;};
 Frame Paint(int p){
  UINT i=chain->GetCurrentBackBufferIndex();Check(alloc->Reset(),"allocator reset");Check(list->Reset(alloc.Get(),nullptr),"list reset");
  D3D12_RESOURCE_BARRIER b{};b.Type=D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;b.Transition={buffers[i].Get(),D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES,D3D12_RESOURCE_STATE_PRESENT,D3D12_RESOURCE_STATE_RENDER_TARGET};
  list->ResourceBarrier(1,&b);auto h=heap->GetCPUDescriptorHandleForHeapStart();h.ptr+=stride*i;
  D3D12_RECT r[4]={{0,0,W/2,H/2},{W/2,0,W,H/2},{0,H/2,W/2,H},{W/2,H/2,W,H}};
  for(int k=0;k<4;++k){const Color c=Patterns[p][k];float rgba[4]={(float)c.r/255,(float)c.g/255,(float)c.b/255,1};list->ClearRenderTargetView(h,rgba,1,&r[k]);}
  std::swap(b.Transition.StateBefore,b.Transition.StateAfter);list->ResourceBarrier(1,&b);Check(list->Close(),"close list");
  auto t=Clock::now();ID3D12CommandList* ls[]={list.Get()};render->ExecuteCommandLists(1,ls);
  ++serial;Check(render->Signal(f1.Get(),serial),"render signal");
  // The standalone two-queue renderer orders its render queue explicitly
  // before the presentation queue; no implicit cross-queue race.
  Check(present->Wait(f1.Get(),serial),"present queue wait");
  double sub=Ms(t);
  auto pt=Clock::now();HRESULT hr=chain->Present(1,0);double pm=Ms(pt);
  if(FAILED(hr)){
    HRESULT removed=dev->GetDeviceRemovedReason();
    std::cerr<<"Present failed HRESULT 0x"<<std::hex<<(unsigned)hr<<" device reason 0x"<<(unsigned)removed<<std::dec<<std::endl;
    ComPtr<ID3D12InfoQueue> info;if(SUCCEEDED(dev.As(&info))){auto n=info->GetNumStoredMessagesAllowedByRetrievalFilter();for(UINT64 k=(n>20?n-20:0);k<n;++k){SIZE_T bytes=0;if(FAILED(info->GetMessage(k,nullptr,&bytes)))continue;std::vector<char> mem(bytes);auto m=reinterpret_cast<D3D12_MESSAGE*>(mem.data());if(SUCCEEDED(info->GetMessage(k,m,&bytes)))std::cerr<<"D3D12 diagnostic "<<m->pDescription<<"\n";}}
    Check(hr,"Present");
  }
  Check(present->Signal(f2.Get(),serial),"present signal");
  auto gt=Clock::now();bool ok=Wait(f1.Get(),serial)&&Wait(f2.Get(),serial);double gm=Ms(gt);
  UINT count=0;chain->GetLastPresentCount(&count);DXGI_FRAME_STATISTICS st{};HRESULT shr=chain->GetFrameStatistics(&st);
  if(!ok)throw std::runtime_error("GPU fence deadline");
  return {p,sub,pm,gm,(long)hr,ok,count,(long)shr,st.PresentCount};
 }
 void Identity(){Check(visual->SetTransform(static_cast<IDCompositionTransform*>(nullptr)),"identity transform");Check(visual3->SetOpacity(1.0f),"identity alpha");Check(comp->Commit(),"identity commit");}
 ComPtr<IDCompositionAnimation> Anim(float init){ComPtr<IDCompositionAnimation>a;Check(comp->CreateAnimation(&a),"animation");constexpr float d=.25f;float v=1-init;Check(a->AddCubic(0,init,3*v/d,-3*v/(d*d),v/(d*d*d)),"animation cubic");Check(a->End(.25,1),"animation end");return a;}
 void Motion(){ComPtr<IDCompositionScaleTransform>s;Check(comp->CreateScaleTransform(&s),"scale");auto alpha=Anim(.25f),scale=Anim(.9625f);Check(s->SetCenterX(W*.5f),"center x");Check(s->SetCenterY(H*.5f),"center y");Check(s->SetScaleX(scale.Get()),"scale x");Check(s->SetScaleY(scale.Get()),"scale y");Check(visual->SetTransform(s.Get()),"transform");Check(visual3->SetOpacity(alpha.Get()),"opacity");Check(comp->Commit(),"motion commit");}
 Resources Resource(){
  FILETIME c,e,k,u;CheckBool(GetProcessTimes(GetCurrentProcess(),&c,&e,&k,&u),"process times");PROCESS_MEMORY_COUNTERS_EX pm{};pm.cb=sizeof(pm);CheckBool(GetProcessMemoryInfo(GetCurrentProcess(),reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&pm),sizeof(pm)),"process memory");
  Resources a{FtMs(k)+FtMs(u),pm.WorkingSetSize/1048576.0,pm.PrivateUsage/1048576.0,-1,-1};
  if(adapter3){DXGI_QUERY_VIDEO_MEMORY_INFO v{};if(SUCCEEDED(adapter3->QueryVideoMemoryInfo(0,DXGI_MEMORY_SEGMENT_GROUP_LOCAL,&v)))a.local=v.CurrentUsage/1048576.0;if(SUCCEEDED(adapter3->QueryVideoMemoryInfo(0,DXGI_MEMORY_SEGMENT_GROUP_NON_LOCAL,&v)))a.nonlocal=v.CurrentUsage/1048576.0;}
  return a;
 }
};
struct FrameScan{double firstLatest=-1,firstStale=-1,firstBlack=-1,firstBg=-1,firstUnknown=-1,firstFull=-1,maxGap=0;int total=0,mixed=0;bool geometry=true;bool captureOk=true;};
static FrameScan Scan(const std::string& label,Grab& g,RECT expected,Time t,int duration,int latest,bool save){
 FrameScan s;double prev=-1;bool saved=false,stale=false;for(;;){Pump();double dt=Ms(t);if(dt>duration&&s.total>0)break;
  if(!g.Capture()){s.captureOk=false;break;}double sampled=Ms(t);auto m=Classify(g.Read());double black=g.BlackFraction();bool geo=SameRect(ScreenClient(Target),expected);s.geometry&=geo;
  if(prev>=0)s.maxGap=std::max(s.maxGap,sampled-prev);prev=sampled;++s.total;
  if(m.index==latest&&m.alpha<.97)++s.mixed;
  if(m.index==latest&&s.firstLatest<0){s.firstLatest=sampled;if(save){g.Save(label+"-first-latest.bmp");saved=true;}}
  if(m.index>=0&&m.index!=latest&&s.firstStale<0){s.firstStale=sampled;if(save){g.Save(label+"-first-stale.bmp");stale=true;}}
  if(black>.90&&s.firstBlack<0){s.firstBlack=sampled;if(save)g.Save(label+"-first-black.bmp");}
  if(m.index==-2&&s.firstBg<0)s.firstBg=sampled;
  if(m.index==-1&&s.firstUnknown<0)s.firstUnknown=sampled;
  if(m.index==latest&&m.alpha>=.95&&s.firstFull<0)s.firstFull=sampled;
  samples<<label<<","<<sampled<<","<<m.index<<","<<m.alpha<<","<<m.err<<","<<black<<","<<geo<<","<<IsWindowVisible(Target)<<","<<Cloaked(Target)<<","<<(GetForegroundWindow()==Target)<<"\n";
  Sleep(2);
 }
 if(save&&s.total)g.Save(label+"-final.bmp");return s;
}
static void FrameLog(const std::string& label,const Renderer::Frame& f){presents<<label<<","<<f.index<<","<<f.submitMs<<","<<f.presentMs<<","<<f.gpuMs<<","<<f.hr<<","<<f.gpuOk<<","<<f.count<<","<<f.statHr<<","<<f.displayed<<"\n";presents.flush();}
static void Run(Renderer& r,Grab& g,RECT expected,const std::string& name,bool cloak,bool motion,bool freshControl){
 r.Identity();Cloak(Target,false);ShowWindow(Target,SW_SHOW);SetWindowPos(Target,HWND_TOP,0,0,0,0,SWP_NOMOVE|SWP_NOSIZE|SWP_SHOWWINDOW);SetForegroundWindow(Target);Pump();
 FrameLog(name+"-initial",r.Paint(0));Check(DwmFlush(),"initial DwmFlush");auto baseline=Scan(name+"-baseline",g,expected,Clock::now(),250,0,true);
 CheckBool(baseline.captureOk&&baseline.firstLatest>=0&&baseline.firstFull>=0&&baseline.geometry,"visible old-pattern baseline failed");
 int taskbarBefore=TaskbarMatches(),altBefore=AltTabMatches();bool nativeForegroundBefore=GetForegroundWindow()==Target;
 auto hide=Clock::now();if(cloak)Cloak(Target,true);else ShowWindow(Target,SW_HIDE);double hideCall=Ms(hide);
 bool immediateForeground=GetForegroundWindow()==Target;auto hideScan=Scan(name+"-close",g,expected,hide,300,0,true);
 bool rootVisibleHidden=IsWindowVisible(Target)!=FALSE;DWORD hiddenCloak=Cloaked(Target);
 int taskbarHidden=TaskbarMatches(),altHidden=AltTabMatches();
 // Ensure our own background remains active for the synthetic actual click. Record natural foreground separately.
 if(GetForegroundWindow()!=Background)SetForegroundWindow(Background);Pause(30);
 POINT p{expected.left+W/2,expected.top+H/2};HWND hit=WindowFromPoint(p);
 bool safeClick=hit==Background||hit==Target;unsigned t0=TargetClicks,b0=BackgroundClicks;
 if(safeClick){SetCursorPos(p.x,p.y);INPUT ins[2]{};ins[0].type=ins[1].type=INPUT_MOUSE;ins[0].mi.dwFlags=MOUSEEVENTF_LEFTDOWN;ins[1].mi.dwFlags=MOUSEEVENTF_LEFTUP;CheckBool(SendInput(2,ins,sizeof(INPUT))==2,"synthetic click");Pause(50);}
 unsigned targetClicks=TargetClicks-t0,bgClicks=BackgroundClicks-b0;
 auto resStart=r.Resource();auto hiddenStart=Clock::now();bool hiddenLeak=false,focusLeak=false;
 int latest=0;unsigned hiddenOk=0,receipt=0;
 for(int tick=1;tick<=3;++tick){auto due=hiddenStart+std::chrono::milliseconds(tick*1000);while(Clock::now()<due){Pump();if(g.Capture()){auto mk=Classify(g.Read());hiddenLeak|=mk.index>=0;}else throw std::runtime_error("hidden capture failed");focusLeak|=GetForegroundWindow()==Target;Sleep(10);}
  auto f=r.Paint(tick);FrameLog(name+"-hidden",f);latest=tick;++hiddenOk;receipt+=f.hr==S_OK&&f.statHr==S_OK&&f.count!=0&&f.displayed==f.count;
 }
 // For the separate stable control only, repeat the normal fresh Present plus both fences and DwmFlush while cloaked.
 auto resEnd=r.Resource();double hiddenElapsed=Ms(hiddenStart);
 double freshGpu=-1,preDwm=-1;
 if(freshControl){Cloak(Target,true);ShowWindow(Target,SW_SHOWNOACTIVATE);Pump();auto f=r.Paint(3);FrameLog(name+"-fresh",f);freshGpu=f.gpuMs;auto dw=Clock::now();Check(DwmFlush(),"fresh DwmFlush");preDwm=Ms(dw);}
 CheckBool(g.Capture(),"before reveal desktop capture");auto before=Classify(g.Read());hiddenLeak|=before.index>=0;g.Save(name+"-before-reveal.bmp");
 auto reopen=Clock::now();if(motion)r.Motion();if(cloak||freshControl)Cloak(Target,false);if(!cloak&&!freshControl)ShowWindow(Target,SW_SHOWNA);
 // Match explicit user reopen, not an unsolicited activation; only our synthetic HWND.
 SetForegroundWindow(Target);double showCall=Ms(reopen);
 auto reveal=Scan(name+"-reopen",g,expected,reopen,500,latest,true);
 auto dw=Clock::now();Check(DwmFlush(),"after reveal DwmFlush");double postDwm=Ms(dw);
 bool restoreForeground=GetForegroundWindow()==Target;int taskbarAfter=TaskbarMatches(),altAfter=AltTabMatches();
 double cpuDelta=resEnd.cpu-resStart.cpu;
 results<<name<<","<<cloak<<","<<motion<<","<<freshControl<<","<<r.warp<<","<<r.swapEffect<<","<<nativeForegroundBefore<<","<<hideCall<<","<<hideScan.firstBg<<","<<hideScan.mixed<<","<<immediateForeground<<","<<rootVisibleHidden<<","<<hiddenCloak<<","<<taskbarBefore<<","<<taskbarHidden<<","<<taskbarAfter<<","<<altBefore<<","<<altHidden<<","<<altAfter<<","<<(hit==Target)<<","<<safeClick<<","<<targetClicks<<","<<bgClicks<<","<<hiddenLeak<<","<<focusLeak<<","<<hiddenOk<<","<<receipt<<","<<before.index<<","<<showCall<<","<<reveal.firstLatest<<","<<reveal.firstStale<<","<<reveal.firstBlack<<","<<reveal.firstBg<<","<<reveal.firstUnknown<<","<<reveal.firstFull<<","<<reveal.mixed<<","<<reveal.geometry<<","<<reveal.captureOk<<","<<reveal.total<<","<<reveal.maxGap<<","<<restoreForeground<<","<<freshGpu<<","<<preDwm<<","<<postDwm<<","<<hiddenElapsed<<","<<cpuDelta<<","<<resStart.ws<<","<<resEnd.ws<<","<<resStart.priv<<","<<resEnd.priv<<","<<resStart.local<<","<<resEnd.local<<","<<resStart.nonlocal<<","<<resEnd.nonlocal<<"\n";results.flush();samples.flush();
 std::cout<<name<<" hidden="<<hiddenOk<<" receipt="<<receipt<<" latest="<<reveal.firstLatest<<" stale="<<reveal.firstStale<<" black="<<reveal.firstBlack<<" full="<<reveal.firstFull<<" max_sample_gap="<<reveal.maxGap<<" taskbar "<<taskbarBefore<<"/"<<taskbarHidden<<"/"<<taskbarAfter<<" hiddenClick target/bg "<<targetClicks<<"/"<<bgClicks<<" foregroundLeak="<<focusLeak<<" geometry="<<reveal.geometry<<" GPU="<<freshGpu<<" DWM="<<preDwm<<std::endl;
 // The experimental alternative is not considered safe just because it showed something.
 if(!reveal.captureOk||!reveal.geometry)throw std::runtime_error("Native capture/final geometry invalid");
 r.Identity();Pause(100);
}
int main(){
 try{
  wchar_t buf[8]{};CheckBool(GetEnvironmentVariableW(L"GITHUB_ACTIONS",buf,8)>0&&std::wstring(buf)==L"true","Disposable Actions only");
  CoInitializeEx(nullptr,COINIT_APARTMENTTHREADED);SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);timeBeginPeriod(1);
  BOOL active=FALSE;Check(DwmIsCompositionEnabled(&active),"DWM status");CheckBool(active,"DWM unavailable");
  wchar_t db[8]{};if(GetEnvironmentVariableW(L"BD_DCOMP_DEBUG",db,8)>0&&std::wstring(db)==L"1"){ComPtr<ID3D12Debug> debug;if(SUCCEEDED(D3D12GetDebugInterface(IID_PPV_ARGS(&debug)))){debug->EnableDebugLayer();std::cout<<"Explicit SDK debug layer enabled\n";}else std::cout<<"SDK debug layer unavailable\n";}
  HINSTANCE mod=GetModuleHandleW(nullptr);WNDCLASSEXW wc{};wc.cbSize=sizeof(wc);wc.hInstance=mod;wc.lpfnWndProc=WndProc;wc.hCursor=LoadCursor(nullptr,IDC_ARROW);wc.lpszClassName=L"BDCompNativeProbe";CheckBool(RegisterClassExW(&wc)!=0,"RegisterClass");
  RECT work{};CheckBool(SystemParametersInfoW(SPI_GETWORKAREA,0,&work,0)!=0,"work area");CheckBool(work.right-work.left>W+100&&work.bottom-work.top>H+110,"desktop too small");
  int x=work.left+(work.right-work.left-W)/2,y=work.top+(work.bottom-work.top-H)/2;
  Background=CreateWindowExW(0,wc.lpszClassName,L"BD DComp Synthetic Backdrop",WS_OVERLAPPEDWINDOW,x-70,y-65,W+140,H+140,nullptr,nullptr,mod,nullptr);CheckBool(Background!=nullptr,"background window");ShowWindow(Background,SW_SHOW);UpdateWindow(Background);
  RECT adj{0,0,W,H};CheckBool(AdjustWindowRectExForDpi(&adj,WS_OVERLAPPEDWINDOW,FALSE,WS_EX_APPWINDOW|WS_EX_NOREDIRECTIONBITMAP,GetDpiForSystem())!=0,"window DPI rect");
  Target=CreateWindowExW(WS_EX_APPWINDOW|WS_EX_NOREDIRECTIONBITMAP,wc.lpszClassName,TargetTitle,WS_OVERLAPPEDWINDOW,x,y,adj.right-adj.left,adj.bottom-adj.top,nullptr,nullptr,mod,nullptr);CheckBool(Target!=nullptr,"target window");ShowWindow(Target,SW_SHOW);UpdateWindow(Target);Pump();
  RECT expected=ScreenClient(Target);Grab g(expected);Renderer r(Target);
  results<<"case,cloak,motion,freshControl,warp,swapEffect,foregroundBefore,hideCallMs,firstBgAfterCloseMs,closeMixedSamples,fgImmediatelyAfterHide,hiddenVisibleBit,hiddenCloak,taskbarBefore,taskbarHidden,taskbarAfter,altTabBefore,altTabHidden,altTabAfter,hiddenHitTarget,safeClick,targetClicked,backgroundClicked,hiddenPixelLeak,hiddenForegroundLeak,hiddenPresents,hiddenDisplayReceipts,preRevealClass,showCallMs,firstLatestMs,firstStaleMs,firstBlackMs,firstBackgroundMs,firstUnknownMs,firstFullMs,mixedSamples,geometryExact,captureOk,samples,maxGapMs,foregroundRestored,freshGpuMs,freshDwmMs,postDwmMs,hiddenElapsedMs,cpuDeltaMs,wsStartMiB,wsEndMiB,privateStartMiB,privateEndMiB,localGpuStartMiB,localGpuEndMiB,nonlocalGpuStartMiB,nonlocalGpuEndMiB\n";
  samples<<"case,ms,class,alpha,error,blackFraction,exactGeometry,nativeVisible,cloak,foreground\n";
  presents<<"case,generation,submitMs,presentMs,gpuFenceMs,presentHR,fencesOK,lastPresentCount,statisticsHR,displayedCount\n";
  // Counterbalanced actual display/no new render arms; animation is separate from the freshness question.
  Run(r,g,expected,"A-hide-no-motion",false,false,false);
  Run(r,g,expected,"B-cloak-no-motion",true,false,false);
  Run(r,g,expected,"B-cloak-motion",true,true,false);
  Run(r,g,expected,"A-hide-motion",false,true,false);
  Run(r,g,expected,"C-fresh-gate-motion",false,true,true);
  DestroyWindow(Target);Target=nullptr;DestroyWindow(Background);Background=nullptr;
  timeEndPeriod(1);CoUninitialize();return 0;
 }catch(const std::exception&e){std::cerr<<"Native probe error "<<e.what()<<std::endl;return 1;}
}
