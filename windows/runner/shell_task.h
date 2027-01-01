#ifndef RUNNER_SHELL_TASK_H_
#define RUNNER_SHELL_TASK_H_

#include <windows.h>

#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <vector>

class PortableUpdate;

// A single outstanding Shell operation. The window owns this handle, never
// the worker, and consumes results on its own message pump.
class ShellTask {
 public:
  static constexpr UINT kFinished = WM_APP + 0x423;
  enum class Kind { files, media, avatar, save, thumbnail, openFile, openFolder,
                    copyFile, copyImage, copyPng, openWith, revealFile,
                    firewall, update, release };
  struct Request {
    Kind kind;
    std::wstring path{};
    std::wstring name{};
    std::vector<uint8_t> png{};
    int thumbnail_edge = 0;
  };
  struct Result {
    Kind kind;
    HRESULT status = E_FAIL;
    std::vector<std::wstring> paths{};
    std::vector<uint8_t> preview{};
    std::string policy{};
    std::shared_ptr<PortableUpdate> update{};
  };

  ShellTask() = default;
  ~ShellTask();
  ShellTask(const ShellTask&) = delete;
  ShellTask& operator=(const ShellTask&) = delete;

  bool Start(HWND owner, Request request);
  bool busy() const { return state_ != nullptr; }
  std::optional<Result> Take();
  void ActivateDialog() const;
  void CancelDialog() const;

 private:
  struct State;
  std::shared_ptr<State> state_;
};

#endif  // RUNNER_SHELL_TASK_H_
