#include "desktop_bridge.h"

#include <dwmapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <flutter/standard_method_codec.h>
#include <flutter/method_result_functions.h>

#include <cstring>
#include <utility>

#include "desktop_environment.h"
#include "key_protection.h"
#include "lan_interfaces.h"
#include "resource.h"
#include "standby_launcher.h"
#include "utils.h"

namespace {
using Microsoft::WRL::ComPtr;
using Value = flutter::EncodableValue;
constexpr UINT kTrayCallback = WM_APP + 0x422;
constexpr UINT kCopyFinished = WM_APP + 0x423;
constexpr UINT kCheckForeground = WM_APP + 0x424;
constexpr UINT kThumbnailReady = WM_APP + 0x425;
constexpr UINT kFinishQuit = WM_APP + 0x429;
constexpr UINT_PTR kQuitTimer = 0xA517;
constexpr int kMenuShow = 1;
constexpr int kMenuQuit = 2;
constexpr DWORD kDarkTitleBar = 20;

bool CanExcludeFromCapture() {
  // Older versions silently interpret WDA_EXCLUDEFROMCAPTURE as WDA_MONITOR.
  OSVERSIONINFOEXW version{};
  version.dwOSVersionInfoSize = sizeof(version);
  version.dwBuildNumber = 19041;  // Windows 10, version 2004.
  const auto condition = VerSetConditionMask(0, VER_BUILDNUMBER, VER_GREATER_EQUAL);
  BOOL enabled = FALSE;
  return VerifyVersionInfoW(&version, VER_BUILDNUMBER, condition) &&
         SUCCEEDED(DwmIsCompositionEnabled(&enabled)) && enabled;
}

std::wstring Wide(const std::string& text) {
  const int n = static_cast<int>(text.size());
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                        text.data(), n, nullptr, 0);
  if (!count) return {};
  std::wstring value(count, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), n,
                      value.data(), count);
  return value;
}

template <class T>
T Field(const Value* arg, const char* key) {
  const auto* fields = std::get_if<flutter::EncodableMap>(arg);
  if (fields) {
    auto i = fields->find(Value(key));
    if (i != fields->end()) {
      if (const auto* value = std::get_if<T>(&i->second)) return *value;
    }
  }
  return T{};
}

std::wstring ItemPath(IShellItem* item) {
  PWSTR raw = nullptr;
  if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &raw))) return {};
  std::wstring path(raw);
  CoTaskMemFree(raw);
  return path;
}

HRESULT PickFiles(HWND window, bool images, bool media,
                  flutter::EncodableList* files) {
  ComPtr<IFileOpenDialog> dialog;
  HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(dialog.GetAddressOf()));
  if (FAILED(hr)) return hr;
  hr = dialog->SetOptions(FOS_ALLOWMULTISELECT | FOS_FORCEFILESYSTEM |
                          FOS_FILEMUSTEXIST | FOS_NOCHANGEDIR |
                          FOS_PATHMUSTEXIST | FOS_DONTADDTORECENT);
  if (FAILED(hr)) return hr;
  dialog->SetTitle(media ? L"选择图片或视频"
                         : images ? L"选择图片" : L"选择文件");
  if (media) {
    const COMDLG_FILTERSPEC filters[] = {
        {L"图片和视频", L"*.png;*.jpg;*.jpeg;*.webp;*.gif;*.bmp;*.mp4;*.mov;*.m4v;*.webm;*.mkv"},
        {L"图片", L"*.png;*.jpg;*.jpeg;*.webp;*.gif;*.bmp"},
        {L"视频", L"*.mp4;*.mov;*.m4v;*.webm;*.mkv"}};
    hr = dialog->SetFileTypes(3, filters);
    if (FAILED(hr)) return hr;
  } else if (images) {
    const COMDLG_FILTERSPEC filter[] = {
        {L"图片", L"*.png;*.jpg;*.jpeg;*.webp;*.gif;*.bmp;*.avif;*.heic"}};
    hr = dialog->SetFileTypes(1, filter);
    if (FAILED(hr)) return hr;
  }
  hr = dialog->Show(window);
  if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return S_OK;
  if (FAILED(hr)) return hr;
  ComPtr<IShellItemArray> items;
  hr = dialog->GetResults(items.GetAddressOf());
  if (FAILED(hr)) return hr;
  DWORD count = 0;
  hr = items->GetCount(&count);
  if (FAILED(hr)) return hr;
  for (DWORD i = 0; i < count; ++i) {
    ComPtr<IShellItem> item;
    hr = items->GetItemAt(i, item.GetAddressOf());
    if (FAILED(hr)) return hr;
    const auto path = ItemPath(item.Get());
    if (!path.empty()) files->emplace_back(Utf8FromUtf16(path.c_str()));
  }
  return S_OK;
}

// Use the OS thumbnail provider on a worker, without starting a player or
// returning a file-type icon as a video frame. Flutter decodes the small BMP.
std::vector<uint8_t> VideoThumbnail(const std::wstring& path) {
  ComPtr<IShellItemImageFactory> factory;
  if (FAILED(SHCreateItemFromParsingName(path.c_str(), nullptr,
                                        IID_PPV_ARGS(factory.GetAddressOf())))) {
    return {};
  }
  HBITMAP bitmap = nullptr;
  if (FAILED(factory->GetImage({320, 320}, SIIGBF_THUMBNAILONLY, &bitmap)) ||
      bitmap == nullptr) {
    return {};
  }
  BITMAP shape{};
  std::vector<uint8_t> bytes;
  if (GetObjectW(bitmap, sizeof(shape), &shape) &&
      shape.bmWidth > 0 && shape.bmHeight > 0 &&
      shape.bmWidth <= 1024 && shape.bmHeight <= 1024) {
    BITMAPINFO info{};
    auto& header = info.bmiHeader;
    header.biSize = sizeof(header);
    header.biWidth = shape.bmWidth;
    header.biHeight = -shape.bmHeight;
    header.biPlanes = 1;
    header.biBitCount = 32;
    header.biCompression = BI_RGB;
    BITMAPFILEHEADER file{};
    file.bfType = 0x4d42;
    file.bfOffBits = sizeof(file) + sizeof(header);
    file.bfSize = file.bfOffBits + shape.bmWidth * shape.bmHeight * 4;
    bytes.resize(file.bfSize);
    std::memcpy(bytes.data(), &file, sizeof(file));
    std::memcpy(bytes.data() + sizeof(file), &header, sizeof(header));
    const HDC dc = CreateCompatibleDC(nullptr);
    if (!dc || GetDIBits(dc, bitmap, 0, static_cast<UINT>(shape.bmHeight),
                         bytes.data() + file.bfOffBits, &info, DIB_RGB_COLORS)
                   != shape.bmHeight) {
      bytes.clear();
    }
    if (dc) DeleteDC(dc);
    for (size_t pos = file.bfOffBits + 3; pos < bytes.size(); pos += 4) {
      bytes[pos] = 255;
    }
  }
  DeleteObject(bitmap);
  return bytes;
}

NOTIFYICONDATAW TrayData(HWND window) {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window;
  data.uID = 1;
  return data;
}
}  // namespace

DesktopBridge::DesktopBridge(HWND window, HWND view, flutter::BinaryMessenger* messenger)
    : window_(window),
      channel_(messenger, "airsub/platform",
               &flutter::StandardMethodCodec::GetInstance()),
      chrome_(window, view, [this](bool zoomed, bool hovered, bool down) {
        flutter::EncodableMap state = {
            {Value("maximized"), Value(zoomed)},
            {Value("hovered"), Value(hovered)},
            {Value("pressed"), Value(down)}};
        channel_.InvokeMethod("frameState", std::make_unique<Value>(state));
      }),
      notices_(window),
      taskbar_created_(RegisterWindowMessageW(L"TaskbarCreated")) {
  channel_.SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call, Reply reply) {
        Dispatch(call, std::move(reply));
      });
  DragAcceptFiles(window_, TRUE);
  AddTrayIcon();
}

DesktopBridge::~DesktopBridge() {
  SetSecureViewer(false);
  channel_.SetMethodCallHandler(nullptr);
  if (tray_visible_) {
    auto data = TrayData(window_);
    Shell_NotifyIconW(NIM_DELETE, &data);
  }
  if (copy_worker_.joinable()) copy_worker_.join();
  if (thumbnail_worker_.joinable()) thumbnail_worker_.join();
}

bool DesktopBridge::IsForeground() const {
  // The tray icon also exists while the window is shown. Its presence is
  // independent of visibility. Reject disabled owners of modal file dialogs.
  // A disconnected display can leave the focused window entirely outside
  // all monitors. Such a surface must not generate a read receipt.
  if (quitting_ || tray_menu_open_ || !IsWindowVisible(window_) ||
      IsIconic(window_) || !IsWindowEnabled(window_) ||
      !MonitorFromWindow(window_, MONITOR_DEFAULTTONULL)) {
    return false;
  }
  const HWND active = GetForegroundWindow();
  // GA_ROOT follows child windows only, not owned top-level dialogs.
  if (!active || GetAncestor(active, GA_ROOT) != window_) return false;
  DWORD cloaked = 0;
  return FAILED(DwmGetWindowAttribute(window_, DWMWA_CLOAKED, &cloaked,
                                      sizeof(cloaked))) || !cloaked;
}

void DesktopBridge::ReportForeground(bool active) {
  if (foreground_ == active) return;
  foreground_ = active;
  channel_.InvokeMethod("foregroundChanged", std::make_unique<Value>(active));
}

bool DesktopBridge::SetSecureViewer(bool enabled) {
  if (!enabled) {
    if (!saved_affinity_) return true;
    if (!SetWindowDisplayAffinity(window_, *saved_affinity_)) return false;
    saved_affinity_.reset();
    return true;
  }
  if (saved_affinity_) return true;
  if (!CanExcludeFromCapture()) return false;
  DWORD previous = WDA_NONE;
  // GetWindowDisplayAffinity can fail on a non-layered window. This runner
  // creates an ordinary overlapped window with no initial display affinity.
  if (!GetWindowDisplayAffinity(window_, &previous) &&
      (GetWindowLongPtrW(window_, GWL_EXSTYLE) & WS_EX_LAYERED)) {
    return false;
  }
  if (!SetWindowDisplayAffinity(window_, WDA_EXCLUDEFROMCAPTURE)) return false;
  saved_affinity_ = previous;
  return true;
}

bool DesktopBridge::AddTrayIcon() {
  auto data = TrayData(window_);
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
  data.uCallbackMessage = kTrayCallback;
  data.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  if (!data.hIcon) data.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
  wcscpy_s(data.szTip, L"同频");
  tray_visible_ = Shell_NotifyIconW(NIM_ADD, &data) != FALSE;
  if (tray_visible_) {
    data.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &data);
  }
  return tray_visible_;
}

bool DesktopBridge::Notify(const std::wstring& title, const std::wstring& body,
                           const std::string& peer, bool quiet, int count) {
  if (!tray_visible_ && !AddTrayIcon()) return false;
  auto data = TrayData(window_);
  data.uFlags = NIF_INFO | NIF_TIP | NIF_SHOWTIP;
  data.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
  if (quiet) data.dwInfoFlags |= NIIF_NOSOUND;
  const auto tip = count > 0 ? L"同频 · " + std::to_wstring(count) + L" 条新消息"
                             : std::wstring(L"同频");
  wcsncpy_s(data.szTip, tip.c_str(), _TRUNCATE);
  wcsncpy_s(data.szInfoTitle, title.c_str(), _TRUNCATE);
  wcsncpy_s(data.szInfo, body.c_str(), _TRUNCATE);
  if (!Shell_NotifyIconW(NIM_MODIFY, &data)) return false;
  notification_peer_ = peer;
  return true;
}

void DesktopBridge::DismissNotice() {
  if (!notification_peer_) return;
  notification_peer_.reset();
  if (!tray_visible_) return;
  auto data = TrayData(window_);
  data.uFlags = NIF_INFO | NIF_TIP | NIF_SHOWTIP;
  wcscpy_s(data.szTip, L"同频");
  Shell_NotifyIconW(NIM_MODIFY, &data);
}

bool DesktopBridge::StartInTray() {
  if (!tray_visible_ && !AddTrayIcon()) return false;
  hidden_ = true;
  foreground_ = false;
  channel_.InvokeMethod("foregroundChanged", std::make_unique<Value>(false));
  channel_.InvokeMethod("windowHidden", std::make_unique<Value>(true));
  return true;
}

bool DesktopBridge::HideToTray() {
  // Don't leave an unreachable hidden window if the shell isn't running.
  if (!tray_visible_ && !AddTrayIcon()) return false;
  ShowWindow(window_, SW_HIDE);
  return true;
}

void DesktopBridge::ShowWindowAgain() {
  ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window_);
}

void DesktopBridge::Quit() {
  if (quit_pending_ || quitting_) return;
  quit_pending_ = true;
  // Give Dart a chance to persist drafts, release viewers and close the DB.
  // Never strand the tray icon if the engine cannot answer during shutdown.
  const auto done = [owner = window_]() {
    PostMessageW(owner, kFinishQuit, 0, 0);
  };
  if (!SetTimer(window_, kQuitTimer, 8000, nullptr)) {
    done();
    return;
  }
  channel_.InvokeMethod("prepareQuit", nullptr,
      std::make_unique<flutter::MethodResultFunctions<Value>>(
          [done](const Value*) { done(); },
          [done](const std::string&, const std::string&, const Value*) { done(); },
          done));
}

void DesktopBridge::ShowTrayMenu() {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  AppendMenuW(menu, MF_STRING, kMenuShow, L"打开同频");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuQuit, L"退出");
  POINT cursor{};
  GetCursorPos(&cursor);
  tray_menu_open_ = true;
  ReportForeground(false);
  SetForegroundWindow(window_);
  const int selection = TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY,
      cursor.x, cursor.y, 0, window_, nullptr);
  DestroyMenu(menu);
  tray_menu_open_ = false;
  PostMessageW(window_, WM_NULL, 0, 0);
  if (selection == kMenuShow) ShowWindowAgain();
  if (selection == kMenuQuit) Quit();
  PostMessageW(window_, kCheckForeground, 0, 0);
}

void DesktopBridge::DropFiles(HDROP payload) {
  const UINT count = DragQueryFileW(payload, 0xFFFFFFFF, nullptr, 0);
  flutter::EncodableList paths;
  for (UINT i = 0; i < count; ++i) {
    const UINT length = DragQueryFileW(payload, i, nullptr, 0);
    std::wstring path(static_cast<size_t>(length) + 1, L'\0');
    if (!DragQueryFileW(payload, i, path.data(), length + 1)) continue;
    const DWORD attr = GetFileAttributesW(path.c_str());
    if (attr != INVALID_FILE_ATTRIBUTES && !(attr & FILE_ATTRIBUTE_DIRECTORY)) {
      paths.emplace_back(Utf8FromUtf16(path.c_str()));
    }
  }
  DragFinish(payload);
  if (!paths.empty()) {
    channel_.InvokeMethod("dropFiles", std::make_unique<Value>(std::move(paths)));
  }
}

void DesktopBridge::SaveAs(const std::wstring& source, const std::wstring& name,
                           Reply reply) {
  if (copy_reply_) {
    reply->Error("busy", "另一个文件正在保存中");
    return;
  }
  ComPtr<IFileSaveDialog> dialog;
  const DWORD flags = FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST |
                      FOS_OVERWRITEPROMPT | FOS_NOCHANGEDIR;
  if (FAILED(CoCreateInstance(CLSID_FileSaveDialog, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(dialog.GetAddressOf()))) ||
      FAILED(dialog->SetOptions(flags))) {
    reply->Error("dialog", "无法打开另存为窗口");
    return;
  }
  dialog->SetTitle(L"另存为");
  const auto separator = name.find_last_of(L"/\\:");
  const auto filename = separator == std::wstring::npos
                            ? name : name.substr(separator + 1);
  dialog->SetFileName(filename.c_str());
  const HRESULT hr = dialog->Show(window_);
  if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
    reply->Success(Value(false));
    return;
  }
  ComPtr<IShellItem> item;
  if (FAILED(hr) || FAILED(dialog->GetResult(item.GetAddressOf()))) {
    reply->Error("save", "无法选择保存位置");
    return;
  }
  const auto destination = ItemPath(item.Get());
  if (destination.empty()) {
    reply->Error("save", "目标必须是本地文件");
    return;
  }
  if (_wcsicmp(source.c_str(), destination.c_str()) == 0) {
    reply->Success(Value(true));
    return;
  }
  // Do not block the platform event loop on a large copy.
  copy_reply_ = std::move(reply);
  copy_worker_ = std::thread([owner = window_, source, destination] {
    const DWORD error = CopyFileW(source.c_str(), destination.c_str(), FALSE)
                            ? ERROR_SUCCESS
                            : GetLastError();
    PostMessageW(owner, kCopyFinished, error, 0);
  });
}

void DesktopBridge::Dispatch(const flutter::MethodCall<Value>& call, Reply reply) {
  const auto& method = call.method_name();
  const auto* args = call.arguments();
  const auto text = [args](const char* key) {
    return Wide(Field<std::string>(args, key));
  };
  if (method == "deviceName") {
    reply->Success(Value(Utf8FromUtf16(DeviceName().c_str())));
  } else if (method == "protectDataKey" || method == "unprotectDataKey") {
    const auto* input = std::get_if<std::vector<uint8_t>>(args);
    const bool wrap = method == "protectDataKey";
    Value result(std::vector<uint8_t>{});
    auto& data = std::get<std::vector<uint8_t>>(result);
    if (!input || !ProtectDataKey(*input, wrap, &data)) {
      reply->Error("data-key", "当前 Windows 用户无法访问同频的数据密钥");
      return;
    }
    reply->Success(result);
    if (!wrap) SecureZeroMemory(data.data(), data.size());
  } else if (method == "lanInterfaces") {
    flutter::EncodableList rows;
    for (const auto& route : LanInterfaces()) {
      rows.emplace_back(flutter::EncodableMap{
          {Value("ip"), Value(route.ip)},
          {Value("prefix"), Value(static_cast<int32_t>(route.prefix))},
          {Value("preferred"), Value(rows.empty())},
      });
    }
    reply->Success(Value(std::move(rows)));
  } else if (method == "isForeground") {
    reply->Success(Value(IsForeground()));
  } else if (method == "secureViewer") {
    reply->Success(Value(SetSecureViewer(Field<bool>(args, "enabled"))));
  } else if (method == "dataDir" || method == "downloads") {
    const auto dir = AppFolder(method == "downloads" ? FOLDERID_Downloads
                                                     : FOLDERID_LocalAppData);
    if (dir.empty()) {
      reply->Error("folder", "无法创建本机目录");
    } else {
      reply->Success(Value(Utf8FromUtf16(dir.c_str())));
    }
  } else if (method == "videoThumbnail") {
    // The Dart tray schedules just one thumbnail at a time.
    if (thumbnail_reply_) {
      reply->Success();
      return;
    }
    thumbnail_reply_ = std::move(reply);
    thumbnail_worker_ = std::thread([this, path = text("path")] {
      if (SUCCEEDED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) {
        thumbnail_ = VideoThumbnail(path);
        CoUninitialize();
      }
      PostMessageW(window_, kThumbnailReady, 0, 0);
    });
  } else if (method == "pickFiles") {
    flutter::EncodableList files;
    if (FAILED(PickFiles(window_, Field<bool>(args, "images"),
                         Field<bool>(args, "media"), &files))) {
      reply->Error("picker", "无法读取所选文件");
    } else {
      reply->Success(Value(std::move(files)));
    }
  } else if (method == "saveAs") {
    SaveAs(text("path"), text("name"), std::move(reply));
  } else if (method == "openFile" || method == "openFolder") {
    const auto path = text("path");
    const DWORD attr = GetFileAttributesW(path.c_str());
    if (attr == INVALID_FILE_ATTRIBUTES ||
        ((attr & FILE_ATTRIBUTE_DIRECTORY) != 0) != (method == "openFolder")) {
      reply->Error("missing", "找不到本机文件或文件夹");
      return;
    }
    const auto opened = ShellExecuteW(window_, L"open", path.c_str(), nullptr,
                                      nullptr, SW_SHOWNORMAL);
    if (reinterpret_cast<INT_PTR>(opened) <= 32) {
      reply->Error("open", "系统无法打开此项目");
    } else {
      reply->Success(Value(true));
    }
  } else if (method == "notify") {
    const SystemNotices::Message notice{text("title"), text("body"),
                                      Field<std::string>(args, "peer"),
                                      Field<bool>(args, "quiet"),
                                      Field<int32_t>(args, "count")};
    const bool published = notices_.Show(notice) ||
        Notify(notice.title, notice.body, notice.peer, notice.quiet, notice.count);
    reply->Success(Value(published));
  } else if (method == "dismissNotification" ||
             method == "dismissAllNotifications") {
    if (method == "dismissAllNotifications") {
      notices_.Clear();
    } else {
      notices_.Remove(Field<std::string>(args, "peer"));
    }
    if (method == "dismissAllNotifications" ||
        notification_peer_ == Field<std::string>(args, "peer")) {
      DismissNotice();
    }
    reply->Success();
  } else if (method == "requestStandby") {
    // Minimized taskbar windows remain live. Only a true tray hide can enter
    // standby, and only after both the host and Dart recheck eligibility.
    if (!hidden_ || IsWindowVisible(window_) || quit_pending_ || quitting_ ||
        tray_menu_open_ || !standby::Available()) {
      reply->Success(Value(false));
      return;
    }
    quit_pending_ = true;
    reply->Success(Value(true));
    const auto cancel = [this]() { quit_pending_ = false; };
    channel_.InvokeMethod("prepareStandby", nullptr,
        std::make_unique<flutter::MethodResultFunctions<Value>>(
            [this, cancel](const Value* result) {
              const auto* ready = result ? std::get_if<bool>(result) : nullptr;
              if (!ready || !*ready) {
                cancel();
                return;
              }
              standby::next = IsWindowVisible(window_) ? standby::Next::restore
                                                       : standby::Next::tray;
              PostMessageW(window_, kFinishQuit, 0, 0);
            },
            [cancel](const std::string&, const std::string&, const Value*) { cancel(); },
            cancel));
  } else if (method == "minimizeToTray") {
    reply->Success(Value(HideToTray()));
  } else if (method == "customFrame") {
    if (!chrome_.SetCustom(Field<bool>(args, "enabled"),
                           Field<int32_t>(args, "height"),
                           Field<int32_t>(args, "buttonWidth"))) {
      reply->Error("frame", "无法切换窗口标题栏");
      return;
    }
    reply->Success(Value(IsZoomed(window_) != FALSE));
  } else if (method == "windowAction") {
    const auto action = Field<std::string>(args, "action");
    if (action == "close") {
      PostMessageW(window_, WM_CLOSE, 0, 0);
    } else if (action == "minimize") {
      PostMessageW(window_, WM_SYSCOMMAND, SC_MINIMIZE, 0);
    } else if (action == "maximize") {
      PostMessageW(window_, WM_SYSCOMMAND,
                   IsZoomed(window_) ? SC_RESTORE : SC_MAXIMIZE, 0);
    } else {
      reply->NotImplemented();
      return;
    }
    reply->Success(Value(true));
  } else if (method == "setTheme") {
    const BOOL dark = Field<bool>(args, "dark") ? TRUE : FALSE;
    const auto hr = DwmSetWindowAttribute(window_, kDarkTitleBar, &dark,
                                          sizeof(dark));
    reply->Success(Value(SUCCEEDED(hr)));
  } else if (method == "quit") {
    reply->Success(Value(true));
    Quit();
  } else {
    reply->NotImplemented();
  }
}

std::optional<LRESULT> DesktopBridge::HandleMessage(UINT message, WPARAM wparam,
                                                    LPARAM lparam) {
  auto result = chrome_.Handle(message, wparam, lparam);
  if (result) return result;
  if (taskbar_created_ != 0 && message == taskbar_created_) {
    tray_visible_ = false;
    if (!AddTrayIcon() && !IsWindowVisible(window_)) ShowWindowAgain();
    return 0;
  }
  switch (message) {
    case kCheckForeground:
      ReportForeground(IsForeground());
      return 0;
    case WM_ACTIVATE:
    case WM_SHOWWINDOW:
    case WM_ENABLE:
    case WM_SIZE:
      if (message == WM_SHOWWINDOW || message == WM_SIZE) {
        const bool hidden = message == WM_SHOWWINDOW
                                ? (!wparam || IsIconic(window_))
                                : (wparam == SIZE_MINIMIZED || !IsWindowVisible(window_));
        if (hidden != hidden_) {
          hidden_ = hidden;
          channel_.InvokeMethod("windowHidden", std::make_unique<Value>(hidden));
        }
      }
      // WM_SHOWWINDOW and WM_ACTIVATE can precede the final visibility and
      // focus state. Drop foreground immediately, recheck gains next turn.
      if ((message == WM_ACTIVATE && LOWORD(wparam) == WA_INACTIVE) ||
          (message == WM_SIZE && wparam == SIZE_MINIMIZED) ||
          ((message == WM_SHOWWINDOW || message == WM_ENABLE) && !wparam)) {
        ReportForeground(false);
      } else if (!foreground_) {
        PostMessageW(window_, kCheckForeground, 0, 0);
      }
      break;
    case WM_TIMER:
      if (wparam != kQuitTimer) break;
      [[fallthrough]];
    case kFinishQuit:
      if (quit_pending_) {
        KillTimer(window_, kQuitTimer);
        quit_pending_ = false;
        quitting_ = true;
        PostMessageW(window_, WM_CLOSE, 0, 0);
      }
      return 0;
    case WM_CLOSE:
      if (quit_pending_) return 0;
      if (!quitting_ && HideToTray()) return 0;
      break;
    case WM_GETMINMAXINFO: {
      auto* limits = reinterpret_cast<MINMAXINFO*>(lparam);
      const auto dpi = static_cast<int>(GetDpiForWindow(window_));
      limits->ptMinTrackSize = {MulDiv(355, dpi, 96), MulDiv(418, dpi, 96)};
      return 0;
    }
    case SystemNotices::kActivated:
    case SystemNotices::kDismissed:
    case SystemNotices::kFailed: {
      auto item = notices_.Take(wparam);
      if (!item) return 0;
      if (message == SystemNotices::kFailed) {
        Notify(item->title, item->body, item->peer, item->quiet, item->count);
      } else if (message == SystemNotices::kActivated) {
        ShowWindowAgain();
        channel_.InvokeMethod("openNotification",
                              std::make_unique<Value>(item->peer));
      }
      return 0;
    }
    case kTrayCallback:
      switch (LOWORD(lparam)) {
        case NIN_BALLOONUSERCLICK: {
          const auto peer = notification_peer_;
          DismissNotice();
          ShowWindowAgain();
          if (peer) {
            channel_.InvokeMethod("openNotification",
                                  std::make_unique<Value>(*peer));
          }
          break;
        }
        case NIN_SELECT:
        case NIN_KEYSELECT:
        case WM_LBUTTONUP:
          ShowWindowAgain();
          break;
        case WM_CONTEXTMENU:
          ShowTrayMenu();
          break;
      }
      return 0;
    case WM_DROPFILES:
      DropFiles(reinterpret_cast<HDROP>(wparam));
      return 0;
    case kThumbnailReady:
      if (thumbnail_reply_) {
        thumbnail_worker_.join();
        auto reply = std::move(thumbnail_reply_);
        reply->Success(Value(std::move(thumbnail_)));
      }
      return 0;
    case kCopyFinished:
      if (copy_reply_) {
        copy_worker_.join();
        auto reply = std::move(copy_reply_);
        if (wparam == ERROR_SUCCESS) {
          reply->Success(Value(true));
        } else {
          reply->Error("copy", "无法保存文件", Value(static_cast<int64_t>(wparam)));
        }
      }
      return 0;
  }
  return std::nullopt;
}
