#ifndef RUNNER_SYSTEM_NOTICES_H_
#define RUNNER_SYSTEM_NOTICES_H_

#include <windows.h>

#include <memory>
#include <optional>
#include <string>

// All shell callbacks are marshalled to the owning window by an opaque
// number. Neither a device key nor a file path is used as a launch argument.
class SystemNotices {
 public:
  static constexpr UINT kActivated = WM_APP + 0x426;
  static constexpr UINT kFailed = WM_APP + 0x427;
  static constexpr UINT kDismissed = WM_APP + 0x428;
  struct Message {
    std::wstring title;
    std::wstring body;
    std::string peer;
    bool quiet;
    int count;
  };

  explicit SystemNotices(HWND window);
  ~SystemNotices();
  bool Show(const Message& notice);
  void Remove(const std::string& peer);
  void Clear();
  std::optional<Message> Take(UINT_PTR serial);

 private:
  struct State;
  std::unique_ptr<State> state_;
  HWND window_;
};

#endif  // RUNNER_SYSTEM_NOTICES_H_
