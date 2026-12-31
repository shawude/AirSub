#include "desktop_bridge.h"

#include <dwmapi.h>
#include <shlobj.h>

#include <flutter/standard_method_codec.h>
#include <flutter/method_result_functions.h>

#include <utility>

#include "desktop_environment.h"
#include "file_exchange.h"
#include "media_window.h"
#include "key_protection.h"
#include "lan_interfaces.h"
#include "nearby_service.h"
#include "platform_value.h"
#include "portable_update.h"
#include "resource.h"
#include "standby_launcher.h"
#include "utils.h"

namespace {
using Value = flutter::EncodableValue;
constexpr UINT kTrayCallback = WM_APP + 0x422;
constexpr UINT kCheckForeground = WM_APP + 0x424;
constexpr UINT kFinishQuit = WM_APP + 0x429;
constexpr UINT kDragFile = WM_APP + 0x431;
constexpr UINT_PTR kQuitTimer = 0xA517;
constexpr UINT_PTR kShellTimer = 0xA518;
using Kind = ShellTask::Kind;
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

using platform_value::Field;
using platform_value::Wide;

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
  PublishNearbyService(0);
  SetSecureViewer(false);
  channel_.SetMethodCallHandler(nullptr);
  if (tray_visible_) {
    auto data = TrayData(window_);
    Shell_NotifyIconW(NIM_DELETE, &data);
  }
  KillTimer(window_, kShellTimer);
}

bool DesktopBridge::IsForeground() const {
  // The tray icon also exists while the window is shown. Its presence is
  // independent of visibility. Reject disabled owners of modal file dialogs.
  // A disconnected display can leave the focused window entirely outside
  // all monitors. Such a surface must not generate a read receipt.
  if (quitting_ || tray_menu_open_ || dialog_.task.busy() ||
      !IsWindowVisible(window_) ||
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
  if (dialog_.task.busy()) dialog_.task.ActivateDialog();
  ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window_);
}

void DesktopBridge::Quit() {
  if (quit_pending_ || quitting_) return;
  quit_pending_ = true;
  dialog_.task.CancelDialog();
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
    // File attributes can require a network round-trip. Dart validates dropped
    // paths asynchronously before adding them to a conversation.
    paths.emplace_back(Utf8FromUtf16(path.c_str()));
  }
  DragFinish(payload);
  if (!paths.empty()) {
    channel_.InvokeMethod("dropFiles", std::make_unique<Value>(std::move(paths)));
  }
}

void DesktopBridge::StartShell(Operation& op, ShellTask::Request request, Reply reply) {
  if (quit_pending_ || quitting_ || op.task.busy()) {
    if (request.kind == Kind::thumbnail) {
      reply->Success();
    } else {
      op.task.ActivateDialog();
      reply->Error("busy", "请先完成当前文件操作");
    }
    return;
  }
  if (!op.task.Start(window_, std::move(request))) {
    reply->Error("shell-start", "无法启动系统文件窗口");
    return;
  }
  op.reply = std::move(reply);
  // This also recovers completions when a saturated message queue drops a
  // wake-up. Never wait for a worker on Flutter's platform thread.
  SetTimer(window_, kShellTimer, 1000, nullptr);
  if (&op == &dialog_) PostMessageW(window_, kCheckForeground, 0, 0);
}

void DesktopBridge::FinishShell(Operation& op) {
  auto result = op.task.Take();
  if (!result || !op.reply) return;
  auto reply = std::move(op.reply);
  const HRESULT hr = result->status;
  const bool cancelled = hr == HRESULT_FROM_WIN32(ERROR_CANCELLED);
  const auto kind = result->kind;
  if (kind == Kind::update) {
    if (quit_pending_ || quitting_ || cancelled || !IsForeground()) {
      reply->Error("busy", "请回到同频并完成其他操作后重试");
    } else if (hr == HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED)) {
      reply->Error("update-manual", "找不到原版单文件程序或无法写入，请手动更新");
    } else if (hr == E_INVALIDARG) {
      reply->Error("update-invalid", "更新包的摘要、架构或版本不匹配");
    } else if (FAILED(hr) || !result->update) {
      reply->Error("update-failed", "更新准备失败，原程序已保留");
    } else {
      PrepareUpdate(std::move(reply), std::move(result->update));
    }
  } else if (kind == Kind::firewall) {
    reply->Success(Value(result->policy));
  } else if (kind == Kind::thumbnail) {
    reply->Success(Value(std::move(result->preview)));
  } else if (FAILED(hr) && !cancelled) {
    const Value code(static_cast<int64_t>(hr));
    if (kind == Kind::save) {
      reply->Error("save", "无法保存文件，请检查保存位置", code);
    } else if (kind == Kind::openFile || kind == Kind::openFolder ||
               kind == Kind::openWith || kind == Kind::revealFile ||
               kind == Kind::copyFile || kind == Kind::copyImage || kind == Kind::release) {
      reply->Error("open", "系统无法打开此项目", code);
    } else {
      reply->Error("picker", "无法打开或读取所选文件", code);
    }
  } else if (kind == Kind::files || kind == Kind::media || kind == Kind::avatar) {
    flutter::EncodableList paths;
    if (!cancelled) {
      paths.reserve(result->paths.size());
      for (const auto& path : result->paths) {
        paths.emplace_back(Utf8FromUtf16(path.c_str()));
      }
    }
    reply->Success(Value(std::move(paths)));
  } else {
    reply->Success(Value(!cancelled));
  }
  if (&op == &dialog_) PostMessageW(window_, kCheckForeground, 0, 0);
}

void DesktopBridge::PrepareUpdate(Reply reply, std::shared_ptr<PortableUpdate> update) {
  quit_pending_ = true;
  auto response = std::shared_ptr<flutter::MethodResult<Value>>(std::move(reply));
  const auto cancel = [this, response]() {
    quit_pending_ = false;
    response->Error("busy", "当前操作尚未完成，已取消本次安装");
  };
  // A timer-based normal quit must never commit an update. Only an explicit
  // successful reply from Dart authorizes the restart.
  channel_.InvokeMethod("prepareQuit",
      std::make_unique<Value>(flutter::EncodableMap{{Value("update"), Value(true)}}),
      std::make_unique<flutter::MethodResultFunctions<Value>>(
          [this, update, response, cancel](const Value* result) {
            const auto* ready = result ? std::get_if<bool>(result) : nullptr;
            if (!ready || !*ready) {
              cancel();
              return;
            }
            PortableUpdate::Schedule(update);
            response->Success(Value(true));
            PostMessageW(window_, kFinishQuit, 0, 0);
          },
          [cancel](const std::string&, const std::string&, const Value*) { cancel(); },
          cancel));
}

void DesktopBridge::DrainShell() {
  FinishShell(dialog_);
  FinishShell(thumbnail_);
  FinishShell(launch_);
  FinishShell(policy_);
  if (!dialog_.task.busy() && !thumbnail_.task.busy() && !launch_.task.busy() &&
      !policy_.task.busy()) {
    KillTimer(window_, kShellTimer);
  }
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
  } else if (method == "nearbyServices") {
    PublishNearbyService(Field<int32_t>(args, "port"));
    reply->Success(Value(flutter::EncodableList{}));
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
  } else if (method == "firewallStatus") {
    StartShell(policy_, {Kind::firewall}, std::move(reply));
  } else if (method == "videoThumbnail") {
    StartShell(thumbnail_, {Kind::thumbnail, text("path")}, std::move(reply));
  } else if (method == "dragFile") {
    pending_drag_ = text("path");
    reply->Success(Value(!pending_drag_.empty() &&
                         PostMessageW(window_, kDragFile, 0, 0) != FALSE));
  } else if (method == "copyAttachment") {
    StartShell(launch_, {Field<bool>(args, "image") ? Kind::copyImage : Kind::copyFile,
                         text("path")}, std::move(reply));
  } else if (method == "openWith" || method == "revealFile") {
    StartShell(launch_, {method == "openWith" ? Kind::openWith : Kind::revealFile,
                         text("path")}, std::move(reply));
  } else if (method == "openMediaWindow" && args) {
    if (!viewer_ || !viewer_->GetHandle()) {
      viewer_ = std::make_unique<MediaWindow>(window_, &channel_);
    }
    reply->Success(Value(viewer_->Open(*args)));
  } else if (method == "closeMediaWindow") {
    if (viewer_) viewer_->Close();
    reply->Success();
  } else if (method == "discardMedia" && args) {
    if (viewer_) viewer_->Discard(*args);
    reply->Success();
  } else if (method == "pickFiles") {
    const Kind kind = Field<bool>(args, "media") ? Kind::media :
                      Field<bool>(args, "images") ? Kind::avatar : Kind::files;
    StartShell(dialog_, {kind}, std::move(reply));
  } else if (method == "saveAs") {
    StartShell(dialog_, {Kind::save, text("path"), text("name")}, std::move(reply));
  } else if (method == "canInstallUpdate") {
    reply->Success(Value(PortableUpdate::Available()));
  } else if (method == "openUpdateUrl") {
    StartShell(launch_, {Kind::release, text("url")}, std::move(reply));
  } else if (method == "installUpdate") {
    // Verification has no modal file dialog. Using dialog_ would mark the
    // window as hidden while Dart rechecks foreground before shutdown.
    StartShell(launch_, {Kind::update, text("path"), text("sha256")}, std::move(reply));
  } else if (method == "openFile" || method == "openFolder") {
    StartShell(launch_, {method == "openFile" ? Kind::openFile : Kind::openFolder,
                         text("path")}, std::move(reply));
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
        tray_menu_open_ || dialog_.task.busy() || launch_.task.busy() ||
        !standby::Available()) {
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
    case kDragFile: {
      // Enter the nested OLE loop only after returning to the message pump.
      const auto path = std::exchange(pending_drag_, {});
      if (!path.empty()) FileExchange::Drag(window_, path);
      return 0;
    }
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
    case ShellTask::kFinished:
      DrainShell();
      return 0;
    case WM_TIMER:
      if (wparam == kShellTimer) {
        DrainShell();
        return 0;
      }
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
      if (!quitting_ && dialog_.task.busy() && !IsWindowEnabled(window_)) {
        dialog_.task.ActivateDialog();
        return 0;
      }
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
  }
  return std::nullopt;
}
