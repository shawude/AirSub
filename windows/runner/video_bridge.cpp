#include "video_bridge.h"

#include <d3d10_1.h>
#include <d3d11.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfmediaengine.h>
#include <wrl.h>

#include <flutter/standard_method_codec.h>
#include <flutter_plugin_registrar.h>
#include <flutter_texture_registrar.h>

#include <algorithm>
#include <cmath>
#include <string>
#include <utility>

using Microsoft::WRL::ComPtr;

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
constexpr UINT kVideoEvent = WM_APP + 0x42A;
constexpr UINT_PTR kFrameTimer = 0xA175;
constexpr DXGI_FORMAT kFormat = DXGI_FORMAT_B8G8R8A8_UNORM;

// No pointers to the player cross the native callback boundary. A late event
// from a previously discarded clip cannot affect the next one.
class MediaEvents final
    : public Microsoft::WRL::RuntimeClass<
          Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
          IMFMediaEngineNotify> {
 public:
  MediaEvents(HWND window, UINT_PTR generation)
      : window_(window), generation_(generation) {}

  HRESULT STDMETHODCALLTYPE EventNotify(DWORD event, DWORD_PTR arg,
                                         DWORD) override {
    switch (event) {
      case MF_MEDIA_ENGINE_EVENT_NOTIFYSTABLESTATE:
        SetEvent(reinterpret_cast<HANDLE>(arg));
        break;
      case MF_MEDIA_ENGINE_EVENT_LOADEDMETADATA:
      case MF_MEDIA_ENGINE_EVENT_FIRSTFRAMEREADY:
      case MF_MEDIA_ENGINE_EVENT_SEEKED:
      case MF_MEDIA_ENGINE_EVENT_ENDED:
      case MF_MEDIA_ENGINE_EVENT_ERROR:
      case MF_MEDIA_ENGINE_EVENT_STREAMRENDERINGERROR:
        PostMessageW(window_, kVideoEvent, generation_, event);
        break;
    }
    return S_OK;
  }

 private:
  HWND window_;
  UINT_PTR generation_;
};

// The texture registrar retains this allocation until its unregister callback.
// It contains neither a reference to the engine nor access to the input file.
struct VideoSurface {
  ComPtr<ID3D11Texture2D> texture;
  FlutterDesktopGpuSurfaceDescriptor descriptor{};

  static const FlutterDesktopGpuSurfaceDescriptor* Obtain(size_t, size_t,
                                                          void* data) {
    auto* surface = static_cast<VideoSurface*>(data);
    surface->texture->AddRef();
    return &surface->descriptor;
  }

  HRESULT Create(ID3D11Device* device, DWORD width, DWORD height) {
    D3D11_TEXTURE2D_DESC desc{};
    desc.Width = width;
    desc.Height = height;
    desc.MipLevels = desc.ArraySize = 1;
    desc.Format = kFormat;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
    desc.MiscFlags = D3D11_RESOURCE_MISC_SHARED;
    HRESULT hr = device->CreateTexture2D(&desc, nullptr, texture.GetAddressOf());
    if (FAILED(hr)) return hr;
    ComPtr<IDXGIResource> resource;
    if (FAILED(hr = texture.As(&resource))) return hr;
    if (FAILED(hr = resource->GetSharedHandle(&descriptor.handle))) return hr;
    descriptor.struct_size = sizeof(descriptor);
    descriptor.width = descriptor.visible_width = width;
    descriptor.height = descriptor.visible_height = height;
    descriptor.format = kFlutterDesktopPixelFormatBGRA8888;
    descriptor.release_context = texture.Get();
    descriptor.release_callback = [](void* context) {
      static_cast<ID3D11Texture2D*>(context)->Release();
    };
    return S_OK;
  }
};

std::wstring LocalPath(const std::string& input) {
  if (input.empty() || input.size() > 131072 ||
      input.find('\0') != std::string::npos) return {};
  const int n = static_cast<int>(input.size());
  const int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                      input.data(), n, nullptr, 0);
  if (!size) return {};
  std::wstring path(size, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, input.data(), n,
                      path.data(), size);
  std::replace(path.begin(), path.end(), L'/', L'\\');
  if (path.size() < 4 || path[1] != L':' || path[2] != L'\\' ||
      path.find(L':', 2) != std::wstring::npos) return {};
  const auto attr = GetFileAttributesW(path.c_str());
  return attr == INVALID_FILE_ATTRIBUTES || (attr & FILE_ATTRIBUTE_DIRECTORY)
             ? std::wstring() : path;
}
}  // namespace

// Native Media Engine handles timestamps, audio playback and decoding. Only
// the current video frame is transferred to a shared Direct3D surface.
class VideoBridge::Player {
 public:
  ~Player() {
    if (media) {
      media->Pause();
      media->Shutdown();
      media.Reset();
    }
    stream.Reset();
    manager.Reset();
    if (started) MFShutdown();
    if (module) FreeLibrary(module);
  }

  HRESULT Load(HWND window, UINT_PTR generation, IDXGIAdapter* adapter,
               const std::wstring& path) {
    module = LoadLibraryExW(L"mfplat.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!module) return HRESULT_FROM_WIN32(ERROR_MOD_NOT_FOUND);
    HRESULT hr = MFStartup(MF_VERSION);
    if (FAILED(hr)) return hr;
    started = true;
    hr = D3D11CreateDevice(
        adapter, adapter ? D3D_DRIVER_TYPE_UNKNOWN : D3D_DRIVER_TYPE_HARDWARE,
        nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT,
        nullptr, 0, D3D11_SDK_VERSION, device.GetAddressOf(), nullptr,
        context.GetAddressOf());
    if (FAILED(hr)) {
      hr = D3D11CreateDevice(
          adapter, adapter ? D3D_DRIVER_TYPE_UNKNOWN : D3D_DRIVER_TYPE_WARP,
          nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION,
          device.GetAddressOf(), nullptr, context.GetAddressOf());
    }
    if (FAILED(hr)) return hr;
    ComPtr<ID3D10Multithread> threads;
    if (FAILED(hr = device.As(&threads))) return hr;
    threads->SetMultithreadProtected(TRUE);
    UINT token = 0;
    if (FAILED(hr = MFCreateDXGIDeviceManager(&token, manager.GetAddressOf())) ||
        FAILED(hr = manager->ResetDevice(device.Get(), token))) return hr;

    ComPtr<IMFMediaEngineClassFactory> factory;
    hr = CoCreateInstance(CLSID_MFMediaEngineClassFactory, nullptr,
                          CLSCTX_INPROC_SERVER, IID_PPV_ARGS(factory.GetAddressOf()));
    if (FAILED(hr)) return hr;
    auto events = Microsoft::WRL::Make<MediaEvents>(window, generation);
    if (!events) return E_OUTOFMEMORY;
    ComPtr<IMFAttributes> attributes;
    if (FAILED(hr = MFCreateAttributes(attributes.GetAddressOf(), 3)) ||
        FAILED(hr = attributes->SetUnknown(MF_MEDIA_ENGINE_CALLBACK, events.Get())) ||
        FAILED(hr = attributes->SetUnknown(MF_MEDIA_ENGINE_DXGI_MANAGER, manager.Get())) ||
        FAILED(hr = attributes->SetUINT32(MF_MEDIA_ENGINE_VIDEO_OUTPUT_FORMAT, kFormat)) ||
        FAILED(hr = factory->CreateInstance(0, attributes.Get(), media.GetAddressOf()))) return hr;
    ComPtr<IMFMediaEngineEx> media_ex;
    if (FAILED(hr = media.As(&media_ex)) ||
        FAILED(hr = MFCreateFile(MF_ACCESSMODE_READ, MF_OPENMODE_FAIL_IF_NOT_EXIST,
                                 MF_FILEFLAGS_NONE, path.c_str(), stream.GetAddressOf()))) return hr;
    media->SetLoop(FALSE);
    media->SetAutoPlay(FALSE);
    media->SetPreload(MF_MEDIA_ENGINE_PRELOAD_AUTOMATIC);
    const BSTR name = SysAllocString(path.c_str());
    if (!name) return E_OUTOFMEMORY;
    hr = media_ex->SetSourceFromByteStream(stream.Get(), name);
    SysFreeString(name);
    return FAILED(hr) ? hr : media->Load();
  }

  HRESULT Prepare(VideoSurface* surface, bool expanded) {
    DWORD w = 0, h = 0;
    HRESULT hr = media->GetNativeVideoSize(&w, &h);
    if (FAILED(hr)) return hr;
    if (w == 0 || h == 0 || w > 16384 || h > 16384) return MF_E_INVALIDMEDIATYPE;
    // Do not allocate a 4K or 8K surface to display a chat-sized preview.
    const double scale = std::min(1.0, (expanded ? 2560.0 : 1280.0) / std::max(w, h));
    width = std::max(2L, static_cast<LONG>(w * scale) & ~1L);
    height = std::max(2L, static_cast<LONG>(h * scale) & ~1L);
    if (FAILED(hr = surface->Create(device.Get(), width, height))) return hr;
    target = surface->texture;
    ComPtr<ID3D11RenderTargetView> view;
    hr = device->CreateRenderTargetView(target.Get(), nullptr, view.GetAddressOf());
    if (FAILED(hr)) return hr;
    constexpr float clear[] = {0, 0, 0, 1};
    context->ClearRenderTargetView(view.Get(), clear);
    context->Flush();
    return S_OK;
  }

  HRESULT Frame(bool first) {
    if (!target) return S_FALSE;
    LONGLONG pts = 0;
    if (!first) {
      const HRESULT tick = media->OnVideoStreamTick(&pts);
      if (tick != S_OK) return tick;
    }
    const RECT dst = {0, 0, width, height};
    const MFARGB black = {0, 0, 0, 255};
    HRESULT hr = media->TransferVideoFrame(target.Get(), nullptr, &dst, &black);
    if (SUCCEEDED(hr)) context->Flush();
    return hr;
  }

  ComPtr<IMFMediaEngine> media;
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;
  ComPtr<ID3D11Texture2D> target;
  ComPtr<IMFDXGIDeviceManager> manager;
  ComPtr<IMFByteStream> stream;
  LONG width = 0, height = 0;
  HMODULE module = nullptr;
  bool started = false;
};

VideoBridge::VideoBridge(HWND window, flutter::FlutterEngine* engine)
    : window_(window),
      engine_(engine),
      channel_(engine->messenger(), "airsub/video",
               &flutter::StandardMethodCodec::GetInstance()),
      textures_(FlutterDesktopRegistrarGetTextureRegistrar(
          engine->GetRegistrarForPlugin("AirSubVideo"))) {
  channel_.SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call, Reply result) {
        Dispatch(call, std::move(result));
      });
}

VideoBridge::~VideoBridge() {
  channel_.SetMethodCallHandler(nullptr);
  Release();
}

void VideoBridge::Release() {
  ++generation_;
  KillTimer(window_, kFrameTimer);
  player_.reset();
  if (texture_id_ >= 0) {
    FlutterDesktopTextureRegistrarUnregisterExternalTexture(
        textures_, texture_id_, [](void* p) { delete static_cast<VideoSurface*>(p); },
        surface_);
    texture_id_ = -1;
    surface_ = nullptr;
  }
  if (pending_) {
    auto cancelled = std::move(pending_);
    cancelled->Error("cancelled", "视频已关闭");
  }
}

void VideoBridge::Notify(const char* event) {
  if (texture_id_ < 0) return;
  channel_.InvokeMethod(event, std::make_unique<Value>(
      Map{{Value("id"), Value(texture_id_)}}));
}

void VideoBridge::Fail(HRESULT hr) {
  auto opening = std::move(pending_);
  if (!opening) Notify("error");
  Release();
  if (opening) {
    opening->Error("video", "系统无法播放这个视频", Value(static_cast<int64_t>(hr)));
  }
}

void VideoBridge::Dispatch(const flutter::MethodCall<Value>& call, Reply result) {
  const auto& method = call.method_name();
  const auto* args = std::get_if<Map>(call.arguments());
  if (!args) {
    result->Error("arguments", "视频参数不完整");
    return;
  }
  if (method == "create") {
    const auto it = args->find(Value("path"));
    const auto* source = it == args->end() ? nullptr : std::get_if<std::string>(&it->second);
    const auto path = source ? LocalPath(*source) : std::wstring();
    if (path.empty() || !textures_) {
      result->Error("video", "视频文件不可用");
      return;
    }
    Release();
    const auto expanded = args->find(Value("expanded"));
    expanded_ = expanded != args->end() && expanded->second == Value(true);
    pending_ = std::move(result);
    player_ = std::make_unique<Player>();
    ComPtr<IDXGIAdapter> adapter;
    engine_->GetGraphicsAdapter(adapter.GetAddressOf());
    started_ = GetTickCount64();
    const HRESULT hr = player_->Load(window_, generation_, adapter.Get(), path);
    if (FAILED(hr)) {
      Fail(hr);
    } else if (!SetTimer(window_, kFrameTimer, 200, nullptr)) {
      Fail(E_FAIL);
    }
    return;
  }

  const auto id = args->find(Value("id"));
  if (id == args->end() || !player_ || texture_id_ < 0 ||
      id->second.TryGetLongValue() != texture_id_) {
    result->Success(Value(false));
    return;
  }
  HRESULT hr = S_OK;
  if (method == "dispose") {
    Release();
  } else if (method == "position") {
    result->Success(Value(player_->media->GetCurrentTime()));
    return;
  } else if (method == "seek" || method == "volume") {
    const auto value = args->find(Value("value"));
    const auto* seconds = value == args->end() ? nullptr : std::get_if<double>(&value->second);
    if (!seconds || !std::isfinite(*seconds) || *seconds < 0) {
      result->Success(Value(false));
      return;
    }
    hr = method == "volume" ? player_->media->SetVolume(std::min(1.0, *seconds))
                             : player_->media->SetCurrentTime(*seconds);
    result->Success(Value(SUCCEEDED(hr)));
    return;
  } else if (method == "pause") {
    KillTimer(window_, kFrameTimer);
    hr = player_->media->Pause();
  } else if (method == "play" || method == "replay") {
    if (method == "replay") hr = player_->media->SetCurrentTime(0);
    if (SUCCEEDED(hr)) hr = player_->media->Play();
    if (SUCCEEDED(hr) && !SetTimer(window_, kFrameTimer, 15, nullptr)) hr = E_FAIL;
  } else {
    result->NotImplemented();
    return;
  }
  if (FAILED(hr)) {
    Fail(hr);
    result->Error("video", "视频播放中断", Value(static_cast<int64_t>(hr)));
  } else {
    result->Success(Value(true));
  }
}

void VideoBridge::Present(bool first_frame) {
  if (texture_id_ < 0) return;
  const HRESULT hr = player_->Frame(first_frame);
  if (hr == S_OK) {
    FlutterDesktopTextureRegistrarMarkExternalTextureFrameAvailable(textures_, texture_id_);
  } else if (FAILED(hr) && !first_frame && !player_->media->IsSeeking()) {
    Fail(hr);
  }
}

bool VideoBridge::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
  if (message == WM_TIMER && wparam == kFrameTimer) {
    if (pending_) {
      if (GetTickCount64() - started_ > 10000) Fail(HRESULT_FROM_WIN32(ERROR_TIMEOUT));
    } else if (player_) {
      Present(false);
    }
    return true;
  }
  if (message != kVideoEvent) return false;
  if (!player_ || wparam != generation_) return true;
  switch (lparam) {
    case MF_MEDIA_ENGINE_EVENT_LOADEDMETADATA: {
      if (!pending_) break;
      auto surface = std::make_unique<VideoSurface>();
      const HRESULT hr = player_->Prepare(surface.get(), expanded_);
      if (FAILED(hr)) {
        Fail(hr);
        break;
      }
      FlutterDesktopTextureInfo info{};
      info.type = kFlutterDesktopGpuSurfaceTexture;
      auto& config = info.gpu_surface_config;
      config.struct_size = sizeof(config);
      config.type = kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle;
      config.callback = VideoSurface::Obtain;
      config.user_data = surface.get();
      texture_id_ = FlutterDesktopTextureRegistrarRegisterExternalTexture(textures_, &info);
      if (texture_id_ < 0) {
        Fail(E_FAIL);
        break;
      }
      surface_ = surface.release();
      KillTimer(window_, kFrameTimer);
      auto result = std::move(pending_);
      result->Success(Value(Map{
          {Value("id"), Value(texture_id_)},
          {Value("width"), Value(static_cast<int32_t>(player_->width))},
          {Value("height"), Value(static_cast<int32_t>(player_->height))},
          {Value("duration"), Value(player_->media->GetDuration())},
      }));
      Present(true);
      break;
    }
    case MF_MEDIA_ENGINE_EVENT_FIRSTFRAMEREADY:
    case MF_MEDIA_ENGINE_EVENT_SEEKED:
      Present(true);
      break;
    case MF_MEDIA_ENGINE_EVENT_ENDED:
      KillTimer(window_, kFrameTimer);
      Notify("completed");
      break;
    case MF_MEDIA_ENGINE_EVENT_ERROR:
    case MF_MEDIA_ENGINE_EVENT_STREAMRENDERINGERROR:
      Fail(MF_E_INVALIDMEDIATYPE);
      break;
  }
  return true;
}
