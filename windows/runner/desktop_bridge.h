#ifndef RUNNER_DESKTOP_BRIDGE_H_
#define RUNNER_DESKTOP_BRIDGE_H_

#include <windows.h>
#include <shellapi.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "shell_task.h"
#include "window_chrome.h"
#include "system_notices.h"

class MediaWindow;

// Owned by FlutterWindow. All Dart replies are sent on the platform thread.
class DesktopBridge {
 public:
  DesktopBridge(HWND window, HWND view, flutter::BinaryMessenger* messenger);
  ~DesktopBridge();
  bool StartInTray();
  std::optional<LRESULT> HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  using Value = flutter::EncodableValue;
  using Reply = std::unique_ptr<flutter::MethodResult<Value>>;

  void Dispatch(const flutter::MethodCall<Value>& call, Reply reply);
  bool IsForeground() const;
  void ReportForeground(bool active);
  bool SetSecureViewer(bool enabled);
  bool AddTrayIcon();
  bool Notify(const std::wstring& title, const std::wstring& body,
              const std::string& peer, bool quiet, int count);
  void DismissNotice();
  bool HideToTray();
  void ShowWindowAgain();
  void ShowTrayMenu();
  void Quit();
  void DropFiles(HDROP payload);
  struct Operation {
    ShellTask task;
    Reply reply;
  };
  void StartShell(Operation& op, ShellTask::Request request, Reply reply);
  void FinishShell(Operation& op);
  void PrepareUpdate(Reply reply, std::shared_ptr<PortableUpdate> update);
  void DrainShell();

  HWND window_;
  flutter::MethodChannel<Value> channel_;
  WindowChrome chrome_;
  SystemNotices notices_;
  UINT taskbar_created_;
  std::optional<DWORD> saved_affinity_;
  bool foreground_ = false;
  bool hidden_ = false;
  bool tray_menu_open_ = false;
  bool tray_visible_ = false;
  std::optional<std::string> notification_peer_;
  bool quit_pending_ = false;
  bool quitting_ = false;
  Operation dialog_;
  Operation thumbnail_;
  Operation launch_;
  Operation policy_;
  std::unique_ptr<MediaWindow> viewer_;
  std::wstring pending_drag_;
};

#endif  // RUNNER_DESKTOP_BRIDGE_H_
