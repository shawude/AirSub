#include "desktop_bridge.h"

#include <dwmapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <flutter/standard_method_codec.h>

#include <utility>

#include "resource.h"
#include "utils.h"

namespace {
using Microsoft::WRL::ComPtr;
using Value = flutter::EncodableValue;
constexpr UINT kTrayCallback = WM_APP + 0x422;
constexpr UINT kCopyFinished = WM_APP + 0x423;
constexpr int kMenuShow = 1;
constexpr int kMenuQuit = 2;
constexpr DWORD kDarkTitleBar = 20;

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

std::wstring AppFolder(REFKNOWNFOLDERID id) {
  PWSTR raw = nullptr;
  if (FAILED(SHGetKnownFolderPath(id, KF_FLAG_CREATE, nullptr, &raw))) {
    return {};
  }
  std::wstring dir(raw);
  CoTaskMemFree(raw);
  dir += L"\\AirSub";
  if (!CreateDirectoryW(dir.c_str(), nullptr)) {
    const DWORD attributes = GetFileAttributesW(dir.c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES ||
        !(attributes & FILE_ATTRIBUTE_DIRECTORY)) {
      return {};
    }
  }
  return dir;
}

std::wstring ItemPath(IShellItem* item) {
  PWSTR raw = nullptr;
  if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &raw))) return {};
  std::wstring path(raw);
  CoTaskMemFree(raw);
  return path;
}

HRESULT PickFiles(HWND window, bool images, flutter::EncodableList* files) {
  ComPtr<IFileOpenDialog> dialog;
  HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(dialog.GetAddressOf()));
  if (FAILED(hr)) return hr;
  hr = dialog->SetOptions(FOS_ALLOWMULTISELECT | FOS_FORCEFILESYSTEM |
                          FOS_FILEMUSTEXIST | FOS_NOCHANGEDIR |
                          FOS_PATHMUSTEXIST | FOS_DONTADDTORECENT);
  if (FAILED(hr)) return hr;
  dialog->SetTitle(images ? L"选择图片" : L"选择文件");
  if (images) {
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
      taskbar_created_(RegisterWindowMessageW(L"TaskbarCreated")) {
  channel_.SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call, Reply reply) {
        Dispatch(call, std::move(reply));
      });
  DragAcceptFiles(window_, TRUE);
  AddTrayIcon();
}

DesktopBridge::~DesktopBridge() {
  channel_.SetMethodCallHandler(nullptr);
  if (tray_visible_) {
    auto data = TrayData(window_);
    Shell_NotifyIconW(NIM_DELETE, &data);
  }
  if (copy_worker_.joinable()) copy_worker_.join();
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

bool DesktopBridge::Notify(const std::wstring& title, const std::wstring& body) {
  if (!tray_visible_ && !AddTrayIcon()) return false;
  auto data = TrayData(window_);
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
  wcsncpy_s(data.szInfoTitle, title.c_str(), _TRUNCATE);
  wcsncpy_s(data.szInfo, body.c_str(), _TRUNCATE);
  return Shell_NotifyIconW(NIM_MODIFY, &data) != FALSE;
}

bool DesktopBridge::HideToTray() {
  // Don't leave an unreachable hidden window if the shell isn't running.
  if (!tray_visible_ && !AddTrayIcon()) return false;
  ShowWindow(window_, SW_HIDE);
  if (!explained_close_) {
    explained_close_ = Notify(L"同频已在后台运行",
                              L"单击托盘图标可恢复窗口，右键菜单可退出。");
  }
  return true;
}

void DesktopBridge::ShowWindowAgain() {
  ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window_);
}

void DesktopBridge::Quit() {
  quitting_ = true;
  PostMessageW(window_, WM_CLOSE, 0, 0);
}

void DesktopBridge::ShowTrayMenu() {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  AppendMenuW(menu, MF_STRING, kMenuShow, L"打开同频");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuQuit, L"退出");
  POINT cursor{};
  GetCursorPos(&cursor);
  SetForegroundWindow(window_);
  const int selection = TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY,
      cursor.x, cursor.y, 0, window_, nullptr);
  DestroyMenu(menu);
  PostMessageW(window_, WM_NULL, 0, 0);
  if (selection == kMenuShow) ShowWindowAgain();
  if (selection == kMenuQuit) Quit();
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
  if (method == "dataDir" || method == "downloads") {
    const auto dir = AppFolder(method == "downloads" ? FOLDERID_Downloads
                                                     : FOLDERID_LocalAppData);
    if (dir.empty()) {
      reply->Error("folder", "无法创建本机目录");
    } else {
      reply->Success(Value(Utf8FromUtf16(dir.c_str())));
    }
  } else if (method == "pickFiles") {
    flutter::EncodableList files;
    if (FAILED(PickFiles(window_, Field<bool>(args, "images"), &files))) {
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
    reply->Success(Value(Notify(text("title"), text("body"))));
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
    case WM_CLOSE:
      if (!quitting_ && HideToTray()) return 0;
      break;
    case WM_GETMINMAXINFO: {
      auto* limits = reinterpret_cast<MINMAXINFO*>(lparam);
      const auto dpi = static_cast<int>(GetDpiForWindow(window_));
      limits->ptMinTrackSize = {MulDiv(355, dpi, 96), MulDiv(418, dpi, 96)};
      return 0;
    }
    case kTrayCallback:
      switch (LOWORD(lparam)) {
        case NIN_SELECT:
        case NIN_KEYSELECT:
        case NIN_BALLOONUSERCLICK:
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
