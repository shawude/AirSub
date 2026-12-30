#include "standby_window.h"

#include <shobjidl.h>
#include <shellapi.h>

#include <algorithm>
#include <atomic>
#include <deque>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "desktop_environment.h"
#include "key_protection.h"
#include "lan_interfaces.h"
#include "nearby_service.h"
#include "system_notices.h"

namespace {
using Signal = void (*)(int32_t);
constexpr UINT kTrayEvent = WM_APP + 0x433;
constexpr UINT kAlert = WM_APP + 0x434;
constexpr UINT kFinish = WM_APP + 0x435;

struct Request {
  int action;
  SystemNotices::Message notice;
};

// The UI thread owns all shell and WinRT objects. Dart posts work by value.
// The message queue never contains pointers to memory supplied by a caller.
struct Tray {
  HANDLE started = nullptr;
  HANDLE thread = nullptr;
  std::atomic<HWND> window{nullptr};
  Signal signal = nullptr;
  std::mutex gate;
  std::deque<Request> queue;
  UINT restart = 0;
  HICON icon = nullptr;
  std::unique_ptr<SystemNotices> notices;

  NOTIFYICONDATAW Data(HWND hwnd) const {
    NOTIFYICONDATAW data{};
    data.cbSize = sizeof(data);
    data.hWnd = hwnd;
    data.uID = 1;
    wcscpy_s(data.szTip, L"同频");
    return data;
  }

  bool AddIcon(HWND hwnd) {
    auto data = Data(hwnd);
    data.uFlags = NIF_MESSAGE | NIF_TIP | NIF_ICON | NIF_SHOWTIP;
    data.uCallbackMessage = kTrayEvent;
    data.hIcon = icon ? icon : LoadIconW(nullptr, IDI_APPLICATION);
    if (!Shell_NotifyIconW(NIM_ADD, &data)) return false;
    data.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &data);
    return true;
  }

  void Balloon(HWND hwnd, const SystemNotices::Message& notice) {
    auto data = Data(hwnd);
    data.uFlags = NIF_INFO;
    data.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
    if (notice.quiet) data.dwInfoFlags |= NIIF_NOSOUND;
    wcsncpy_s(data.szInfoTitle, notice.title.c_str(), _TRUNCATE);
    wcsncpy_s(data.szInfo, notice.body.c_str(), _TRUNCATE);
    Shell_NotifyIconW(NIM_MODIFY, &data);
  }

  void Flush(HWND hwnd) {
    std::deque<Request> pending;
    {
      std::scoped_lock guard(gate);
      pending.swap(queue);
    }
    for (const auto& item : pending) {
      if (item.action == 0) {
        if (!notices->Show(item.notice)) Balloon(hwnd, item.notice);
      } else {
        if (item.action == 1) {
          notices->Remove(item.notice.peer);
        } else {
          notices->Clear();
        }
        auto data = Data(hwnd);
        data.uFlags = NIF_INFO;
        Shell_NotifyIconW(NIM_MODIFY, &data);
      }
    }
  }

  void Menu(HWND hwnd) {
    auto menu = CreatePopupMenu();
    if (!menu) return;
    AppendMenuW(menu, MF_STRING, 1, L"打开同频");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, 2, L"退出");
    POINT point{};
    GetCursorPos(&point);
    SetForegroundWindow(hwnd);
    const int selected = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                                        point.x, point.y, 0, hwnd, nullptr);
    DestroyMenu(menu);
    if (selected == 1 || selected == 2) signal(selected);
  }

  LRESULT Handle(HWND hwnd, UINT message, WPARAM w, LPARAM l) {
    if (restart && restart == message) {
      if (!AddIcon(hwnd)) signal(1);
      return 0;
    }
    switch (message) {
      case kShowStandby:
        signal(1);
        return 0;
      case WM_CLOSE:
      case kExitStandby:
        signal(2);
        return 0;
      case kFinish:
        DestroyWindow(hwnd);
        return 0;
      case WM_DESTROY: {
        auto data = Data(hwnd);
        Shell_NotifyIconW(NIM_DELETE, &data);
        PostQuitMessage(0);
        return 0;
      }
      case kTrayEvent:
        switch (LOWORD(l)) {
          case NIN_BALLOONUSERCLICK:
          case NIN_SELECT:
          case NIN_KEYSELECT:
          case WM_LBUTTONUP:
            signal(1);
            break;
          case WM_CONTEXTMENU:
            Menu(hwnd);
            break;
        }
        return 0;
      case kAlert:
        Flush(hwnd);
        return 0;
      case SystemNotices::kActivated:
      case SystemNotices::kDismissed:
      case SystemNotices::kFailed: {
        auto item = notices->Take(w);
        if (item && message == SystemNotices::kActivated) signal(1);
        if (item && message == SystemNotices::kFailed) Balloon(hwnd, *item);
        return 0;
      }
    }
    return DefWindowProcW(hwnd, message, w, l);
  }
};

Tray tray;

LRESULT CALLBACK WindowProc(HWND hwnd, UINT message, WPARAM w, LPARAM l) {
  if (tray.notices) return tray.Handle(hwnd, message, w, l);
  return DefWindowProcW(hwnd, message, w, l);
}

DWORD WINAPI RunShell(void*) {
  const HRESULT init = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  SetCurrentProcessExplicitAppUserModelID(L"AirSub.TongPin");
  WNDCLASSW cls{};
  cls.lpfnWndProc = WindowProc;
  cls.hInstance = GetModuleHandleW(nullptr);
  cls.lpszClassName = kStandbyClass;
  HWND hwnd = nullptr;
  if (RegisterClassW(&cls) && !FindWindowW(kStandbyClass, nullptr) &&
      !FindWindowW(L"AirSubDesktopWindow", nullptr)) {
    hwnd = CreateWindowExW(WS_EX_TOOLWINDOW, kStandbyClass, L"同频", WS_POPUP,
                           0, 0, 0, 0, nullptr, nullptr, cls.hInstance, nullptr);
  }
  if (hwnd) {
    tray.notices = std::make_unique<SystemNotices>(hwnd);
    tray.restart = RegisterWindowMessageW(L"TaskbarCreated");
    std::wstring exe(32768, L'\0');
    const auto size = GetModuleFileNameW(nullptr, exe.data(), static_cast<DWORD>(exe.size()));
    if (size && size < exe.size()) {
      exe.resize(size);
      exe.resize(exe.rfind(L'\\') + 1);
      exe += L"airsub.exe";
      ExtractIconExW(exe.c_str(), 0, nullptr, &tray.icon, 1);
    }
    if (tray.AddIcon(hwnd)) tray.window.store(hwnd);
  }
  SetEvent(tray.started);
  if (tray.window.load()) {
    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
      TranslateMessage(&msg);
      DispatchMessageW(&msg);
    }
  }
  tray.window.store(nullptr);
  if (IsWindow(hwnd)) DestroyWindow(hwnd);
  tray.notices.reset();
  if (tray.icon) DestroyIcon(tray.icon);
  UnregisterClassW(kStandbyClass, cls.hInstance);
  if (SUCCEEDED(init)) CoUninitialize();
  return 0;
}

}  // namespace

#define TRAY_API extern "C" __declspec(dllexport)

TRAY_API int32_t TrayStart(Signal callback) {
  if (!callback || tray.thread) return 0;
  tray.started = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!tray.started) return 0;
  tray.signal = callback;
  tray.thread = CreateThread(nullptr, 0, RunShell, nullptr, 0, nullptr);
  if (tray.thread) WaitForSingleObject(tray.started, INFINITE);
  CloseHandle(tray.started);
  return tray.window.load() ? 1 : 0;
}

TRAY_API void TrayStop() {
  PublishNearbyService(0);
  if (!tray.thread) return;
  if (HWND hwnd = tray.window.load()) {
    PostMessageW(hwnd, WM_CANCELMODE, 0, 0);
    PostMessageW(hwnd, kFinish, 0, 0);
  }
  WaitForSingleObject(tray.thread, INFINITE);
  CloseHandle(tray.thread);
  tray.thread = nullptr;
}

TRAY_API void TrayPublishService(int32_t port) {
  PublishNearbyService(port);
}

TRAY_API void TrayNotice(int32_t action, const wchar_t* title, const wchar_t* body,
                         const char* peer, int32_t quiet, int32_t count) {
  HWND hwnd = tray.window.load();
  if (!hwnd) return;
  {
    std::scoped_lock guard(tray.gate);
    tray.queue.push_back({action, {title, body, peer, quiet != 0, count}});
  }
  PostMessageW(hwnd, kAlert, 0, 0);
}

TRAY_API int32_t TrayInfo(int32_t item, wchar_t* output, int32_t capacity) {
  std::wstring value;
  if (item == 0) value = DeviceName();
  if (item == 1) value = AppFolder(FOLDERID_LocalAppData);
  if (item == 2) value = AppFolder(FOLDERID_Downloads);
  if (item == 3) {
    for (const auto& route : LanInterfaces()) {
      value.append(route.ip.begin(), route.ip.end());
      value += L"/" + std::to_wstring(route.prefix) + L"\n";
    }
  }
  if (!output || capacity <= 0 || value.size() >= static_cast<size_t>(capacity)) return -1;
  std::copy(value.begin(), value.end(), output);
  return static_cast<int32_t>(value.size());
}

TRAY_API int32_t TrayDataKey(int32_t wrap, const uint8_t* input, int32_t length,
                            uint8_t* output, int32_t capacity) {
  if (!input || !output || length <= 0 || length > 16384 || capacity < 32) return 0;
  std::vector<uint8_t> raw(input, input + length), data;
  const bool ok = ProtectDataKey(raw, wrap != 0, &data);
  SecureZeroMemory(raw.data(), raw.size());
  const bool fits = ok && data.size() <= static_cast<size_t>(capacity);
  if (fits) std::copy(data.begin(), data.end(), output);
  if (!data.empty()) SecureZeroMemory(data.data(), data.size());
  return fits ? static_cast<int32_t>(data.size()) : 0;
}
