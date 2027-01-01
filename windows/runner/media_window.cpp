#include "media_window.h"

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <utility>

#include "platform_value.h"
#include "video_bridge.h"
#include "window_chrome.h"

namespace {
using platform_value::Field;
using platform_value::Wide;
using Kind = ShellTask::Kind;
constexpr UINT_PTR kShellTimer = 0xA519;
constexpr UINT kCloseEditor = WM_APP + 0x433;

// If the viewer is snapped to one side, use the other half of the work area.
// Never resize or move the user's viewer to make space for the editor.
RECT InitialRect(HWND chat, HWND viewer, const RECT& work) {
  const auto dpi = GetDpiForWindow(viewer ? viewer : chat);
  const LONG w = std::min<LONG>(MulDiv(960, dpi, 96), work.right - work.left);
  const LONG h = std::min<LONG>(MulDiv(760, dpi, 96), work.bottom - work.top);
  LONG x = (work.left + work.right - w) / 2;
  LONG y = (work.top + work.bottom - h) / 2;
  RECT other{};
  if (viewer && GetWindowRect(viewer, &other)) {
    const LONG sw = other.right - other.left;
    const LONG left = other.left - work.left;
    const LONG right = work.right - other.right;
    const LONG minimum = MulDiv(440, dpi, 96);
    if (std::max(left, right) >= std::max(minimum, sw * 3 / 4)) {
      LONG width = std::min(std::max(left, right), sw);
      x = left >= right ? other.left - width : other.right;
      return {x, std::max(work.top, other.top), x + width, std::min(work.bottom, other.bottom)};
    }
    const LONG offset = MulDiv(36, dpi, 96);
    x = std::clamp(other.left + offset, work.left, work.right - w);
    y = std::clamp(other.top + offset, work.top, work.bottom - h);
  }
  return {x, y, x + w, y + h};
}
}  // namespace

MediaWindow::MediaWindow(bool editor)
    : chat_(FindWindowW(L"AirSubDesktopWindow", nullptr)), editor_(editor) {}

MediaWindow::~MediaWindow() { Close(); }

int MediaWindow::Run() {
  if (GetFileType(GetStdHandle(STD_INPUT_HANDLE)) != FILE_TYPE_PIPE ||
      GetFileType(GetStdHandle(STD_OUTPUT_HANDLE)) != FILE_TYPE_PIPE) {
    return EXIT_FAILURE;
  }
  if (editor_) {
    const HWND other = FindWindowW(L"AirSubMediaWindow", nullptr);
    if (other && IsWindowVisible(other) && !IsIconic(other)) compare_ = other;
  }
  SetQuitOnClose(true);
  if (!Create(editor_ ? L"同频 · 编辑图片" : L"同频 · 图片与视频",
              Point(0, 0), Size(960, 760), editor_ ? Role::editor : Role::viewer)) {
    return EXIT_FAILURE;
  }
  MSG message{};
  while (GetMessageW(&message, nullptr, 0, 0) > 0) {
    TranslateMessage(&message);
    DispatchMessageW(&message);
  }
  return EXIT_SUCCESS;
}

void MediaWindow::Close() {
  if (GetHandle()) DestroyWindow(GetHandle());
}

bool MediaWindow::OnCreate() {
  const auto hwnd = GetHandle();
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  const HWND anchor = compare_ ? compare_ : chat_;
  if (GetMonitorInfoW(MonitorFromWindow(anchor, MONITOR_DEFAULTTONEAREST), &info)) {
    const auto bounds = InitialRect(chat_, compare_, info.rcWork);
    SetWindowPos(hwnd, nullptr, bounds.left, bounds.top, bounds.right - bounds.left,
                 bounds.bottom - bounds.top, SWP_NOACTIVATE | SWP_NOZORDER);
  }
  const BOOL dark = TRUE;
  DwmSetWindowAttribute(hwnd, 20, &dark, sizeof(dark));
  flutter::DartProject project(L"data");
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);
  project.set_dart_entrypoint("mediaViewerMain");
  const auto rect = GetClientArea();
  view_ = std::make_unique<flutter::FlutterViewController>(rect.right, rect.bottom, project);
  if (!view_->engine() || !view_->view()) return false;
  const auto child = view_->view()->GetNativeWindow();
  SetChildContent(child);
  if (!editor_) video_ = std::make_unique<VideoBridge>(hwnd, view_->engine());
  channel_ = std::make_unique<Channel>(view_->engine()->messenger(), "airsub/platform",
                                     &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, Reply reply) {
    Dispatch(call, std::move(reply));
  });
  chrome_ = std::make_unique<WindowChrome>(hwnd, child, [this](bool max, bool over, bool down) {
    channel_->InvokeMethod("frameState", std::make_unique<Value>(flutter::EncodableMap{
        {Value("maximized"), Value(max)}, {Value("hovered"), Value(over)},
        {Value("pressed"), Value(down)}}));
  });
  view_->engine()->SetNextFrameCallback([hwnd]() {
    if (IsWindow(hwnd)) {
      ShowWindow(hwnd, SW_SHOWNORMAL);
      SetForegroundWindow(hwnd);
    }
  });
  view_->ForceRedraw();
  return true;
}

void MediaWindow::OnDestroy() {
  if (!view_) return;
  shell_.CancelDialog();
  if (reply_) {
    reply_->Success(Value(false));
    reply_.reset();
  }
  chrome_.reset();
  video_.reset();
  if (channel_) channel_->SetMethodCallHandler(nullptr);
  channel_.reset();
  view_.reset();
}

void MediaWindow::Dispatch(const flutter::MethodCall<Value>& call, Reply reply) {
  const auto& method = call.method_name();
  const auto* args = call.arguments();
  const auto hwnd = GetHandle();
  if (method == "customFrame") {
    ready_ = true;
    const bool ok = chrome_->SetCustom(true, Field<int32_t>(args, "height"),
                                      Field<int32_t>(args, "buttonWidth"));
    if (!ok) {
      reply->Error("frame", "无法设置标题栏");
    } else {
      reply->Success(Value(IsZoomed(hwnd) != FALSE));
    }
  } else if (method == "toolbarWidth") {
    chrome_->SetToolbarWidth(Field<int32_t>(args, "width"), Field<int32_t>(args, "trailing"));
    reply->Success();
  } else if (method == "windowAction") {
    const auto action = Field<std::string>(args, "action");
    if (action == "finishEditor" || action == "dismissMedia") {
      PostMessageW(hwnd, kCloseEditor, 0, 0);
    } else if (action == "activate") {
      if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
      SetForegroundWindow(hwnd);
    } else if (action == "close") {
      PostMessageW(hwnd, WM_CLOSE, 0, 0);
    } else if (action == "minimize") {
      PostMessageW(hwnd, WM_SYSCOMMAND, SC_MINIMIZE, 0);
    } else if (action == "maximize") {
      PostMessageW(hwnd, WM_SYSCOMMAND, IsZoomed(hwnd) ? SC_RESTORE : SC_MAXIMIZE, 0);
    }
    reply->Success();
  } else if (method == "pinViewer") {
    reply->Success(Value(SetWindowPos(hwnd, Field<bool>(args, "pinned") ?
        HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE) != FALSE));
  } else if ((editor_ && method == "copyEdited") ||
             method == "saveAs" || method == "openWith" || method == "revealFile" ||
             method == "copyAttachment" || method == "videoThumbnail") {
    if (shell_.busy()) {
      if (method == "videoThumbnail") {
        reply->Success();
      } else {
        shell_.ActivateDialog();
        reply->Error("busy", "请先完成当前操作");
      }
      return;
    }
    const auto kind = method == "copyEdited" ? Kind::copyPng :
                      method == "saveAs" ? Kind::save :
                      method == "openWith" ? Kind::openWith :
                      method == "revealFile" ? Kind::revealFile :
                      method == "videoThumbnail" ? Kind::thumbnail :
                      Field<bool>(args, "image") ? Kind::copyImage : Kind::copyFile;
    ShellTask::Request request{kind, Wide(Field<std::string>(args, "path")),
                                    Wide(Field<std::string>(args, "name"))};
    if (kind == Kind::thumbnail) {
      request.thumbnail_edge = Field<int32_t>(args, "edge");
    }
    if (kind == Kind::save || kind == Kind::copyPng) {
      request.png = Field<std::vector<uint8_t>>(args, "png");
      if (editor_ && request.png.empty()) {
        reply->Error("image", "编辑结果为空");
        return;
      }
    }
    if (!shell_.Start(hwnd, std::move(request))) {
      reply->Error("shell-start", "无法启动文件操作");
      return;
    }
    reply_ = std::move(reply);
    SetTimer(hwnd, kShellTimer, 1000, nullptr);
  } else {
    reply->NotImplemented();
  }
}

void MediaWindow::FinishShell() {
  auto result = shell_.Take();
  if (!result || !reply_) return;
  KillTimer(GetHandle(), kShellTimer);
  auto reply = std::move(reply_);
  if (result->kind == Kind::thumbnail) {
    reply->Success(Value(std::move(result->preview)));
  } else if (result->status == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
    reply->Success(Value(false));
  } else if (FAILED(result->status)) {
    reply->Error("file", "无法完成文件操作");
  } else {
    reply->Success(Value(true));
  }
}

LRESULT MediaWindow::MessageHandler(HWND hwnd, UINT message, WPARAM wparam,
                                   LPARAM lparam) noexcept {
  if (message == kCloseEditor) {
    Close();
    return 0;
  }
  if (message == WM_CLOSE) {
    if (shell_.busy() && !IsWindowEnabled(hwnd)) {
      shell_.ActivateDialog();
    } else if (editor_ && channel_ && ready_) {
      channel_->InvokeMethod("editorCloseRequested", nullptr);
    } else {
      Close();
    }
    return 0;
  }
  if (message == WM_GETMINMAXINFO) {
    const auto dpi = GetDpiForWindow(hwnd);
    reinterpret_cast<MINMAXINFO*>(lparam)->ptMinTrackSize = {
        MulDiv(440, dpi, 96), MulDiv(310, dpi, 96)};
    return 0;
  }
  if (message == ShellTask::kFinished || (message == WM_TIMER && wparam == kShellTimer)) {
    FinishShell();
    return 0;
  }
  if (chrome_) {
    if (auto result = chrome_->Handle(message, wparam, lparam)) return *result;
  }
  if (video_ && video_->HandleMessage(message, wparam, lparam)) return 0;
  if (view_ && message != WM_DESTROY) {
    auto result = view_->HandleTopLevelWindowProc(hwnd, message, wparam, lparam);
    if (result) return *result;
  }
  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
