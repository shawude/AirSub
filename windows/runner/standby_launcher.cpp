#include "standby_launcher.h"

#include <string>

#include "standby_window.h"

namespace standby {
namespace {
std::wstring Folder() {
  std::wstring value(32768, L'\0');
  const auto length = GetModuleFileNameW(nullptr, value.data(), static_cast<DWORD>(value.size()));
  if (!length || length >= value.size()) return {};
  value.resize(length);
  const auto pos = value.rfind(L'\\');
  return pos == std::wstring::npos ? std::wstring() : value.substr(0, pos + 1);
}

bool Start(bool background) {
  const auto folder = Folder();
  if (folder.empty()) return false;
  const std::wstring exe = folder + (background ? L"airsub_tray.exe" : L"airsub.exe");
  std::wstring command = L"\"" + exe + (background ? L"\" --standby" : L"\" --restore-safe");
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process{};
  if (!CreateProcessW(exe.c_str(), command.data(), nullptr, nullptr, FALSE,
                      CREATE_NO_WINDOW, nullptr, folder.c_str(), &startup, &process)) {
    return false;
  }
  CloseHandle(process.hThread);
  // Fail back to an interactive client if the companion cannot start at all.
  bool started = true;
  if (background && WaitForSingleObject(process.hProcess, 1800) == WAIT_OBJECT_0) {
    DWORD code = 0;
    started = GetExitCodeProcess(process.hProcess, &code) && code == 0;
  }
  CloseHandle(process.hProcess);
  return started;
}
}  // namespace

bool Available() {
  const auto folder = Folder();
  return allowed && !folder.empty() &&
         GetFileAttributesW((folder + L"airsub_tray.exe").c_str()) != INVALID_FILE_ATTRIBUTES &&
         GetFileAttributesW((folder + L"airsub_tray.dll").c_str()) != INVALID_FILE_ATTRIBUTES;
}

bool ActivateExisting(bool tray_only) {
  const HWND window = FindWindowW(kStandbyClass, nullptr);
  if (!window) return false;
  if (!tray_only) {
    DWORD process = 0;
    GetWindowThreadProcessId(window, &process);
    if (process) AllowSetForegroundWindow(process);
    PostMessageW(window, kShowStandby, 0, 0);
  }
  return true;
}

bool LaunchAfterClose() {
  if (next == Next::none) return true;
  if (next == Next::tray && Start(true)) return true;
  return Start(false);
}
}  // namespace standby
