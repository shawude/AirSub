#ifndef RUNNER_VIDEO_BRIDGE_H_
#define RUNNER_VIDEO_BRIDGE_H_

#include <flutter/flutter_engine.h>
#include <flutter/method_channel.h>
#include <flutter/encodable_value.h>
#include <windows.h>

#include <memory>

// One inline player per desktop window. All channel operations run on its
// platform thread, including notifications from the Media Foundation queue.
class VideoBridge {
 public:
  VideoBridge(HWND window, flutter::FlutterEngine* engine);
  ~VideoBridge();
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  using Value = flutter::EncodableValue;
  using Reply = std::unique_ptr<flutter::MethodResult<Value>>;
  class Player;
  void Dispatch(const flutter::MethodCall<Value>& call, Reply result);
  void Release();
  void Fail(HRESULT hr);
  void Notify(const char* event);
  void Present(bool first_frame);

  HWND window_;
  flutter::FlutterEngine* engine_;
  flutter::MethodChannel<Value> channel_;
  FlutterDesktopTextureRegistrarRef textures_;
  std::unique_ptr<Player> player_;
  Reply pending_;
  int64_t texture_id_ = -1;
  bool expanded_ = false;
  void* surface_ = nullptr;  // Released only after Flutter unregisters the texture.
  UINT_PTR generation_ = 0;
  ULONGLONG started_ = 0;
};
#endif
