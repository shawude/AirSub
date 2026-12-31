#ifndef RUNNER_MEDIA_WINDOW_H_
#define RUNNER_MEDIA_WINDOW_H_

#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include "shell_task.h"
#include "win32_window.h"

class VideoBridge;
class WindowChrome;

// A non-modal top-level window with its own view and video texture. Its Dart
// entry point never starts a network listener, tray service, or message store.
class MediaWindow final : public Win32Window {
 public:
  using Value = flutter::EncodableValue;
  using Channel = flutter::MethodChannel<Value>;
  MediaWindow(HWND chat, Channel* parent);
  ~MediaWindow() override;
  bool Open(const Value& items);
  void Discard(const Value& item);
  void Close();

 protected:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND hwnd, UINT message, WPARAM wparam,
                         LPARAM lparam) noexcept override;

 private:
  using Reply = std::unique_ptr<flutter::MethodResult<Value>>;
  void Dispatch(const flutter::MethodCall<Value>& call, Reply reply);
  void FinishShell();
  const HWND chat_;
  Channel* parent_;
  std::unique_ptr<Value> initial_;
  std::unique_ptr<flutter::FlutterViewController> view_;
  std::unique_ptr<Channel> channel_;
  std::unique_ptr<WindowChrome> chrome_;
  std::unique_ptr<VideoBridge> video_;
  ShellTask shell_;
  Reply reply_;
  int32_t session_ = 0;
};

#endif  // RUNNER_MEDIA_WINDOW_H_
