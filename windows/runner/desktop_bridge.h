#ifndef RUNNER_DESKTOP_BRIDGE_H_
#define RUNNER_DESKTOP_BRIDGE_H_

#include <windows.h>
#include <shellapi.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "window_chrome.h"
#include "system_notices.h"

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
  void SaveAs(const std::wstring& source, const std::wstring& name, Reply reply);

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
  std::thread copy_worker_;
  Reply copy_reply_;
  std::thread thumbnail_worker_;
  Reply thumbnail_reply_;
  std::vector<uint8_t> thumbnail_;
};

#endif  // RUNNER_DESKTOP_BRIDGE_H_
