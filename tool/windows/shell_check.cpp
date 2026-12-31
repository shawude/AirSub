// Drive only dialogs created by this test process on its own invisible desktop.
// No keyboard focus, physical input, downloads or existing user files are used.
#include "../../windows/runner/shell_task.h"
#include "../../windows/runner/file_exchange.h"

#include <windows.h>
#include <shellapi.h>
#include <wrl/client.h>

#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>

namespace fs = std::filesystem;
using Kind = ShellTask::Kind;
namespace {
int ticks = 0;
int completions = 0;

void Require(bool ok, const char* message) {
  if (!ok) throw std::runtime_error(message);
}

LRESULT CALLBACK Owner(HWND window, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == WM_TIMER) ++ticks;
  if (msg == ShellTask::kFinished) ++completions;
  return DefWindowProcW(window, msg, wp, lp);
}

BOOL CALLBACK FindPopup(HWND candidate, LPARAM param) {
  auto* popup = reinterpret_cast<HWND*>(param);
  DWORD pid = 0;
  GetWindowThreadProcessId(candidate, &pid);
  wchar_t name[64]{};
  if (pid == GetCurrentProcessId() && IsWindowVisible(candidate) &&
      GetClassNameW(candidate, name, 64) && wcscmp(name, L"#32770") == 0) {
    *popup = candidate;
    return FALSE;
  }
  return TRUE;
}

BOOL CALLBACK FindNameField(HWND candidate, LPARAM param) {
  auto* edit = reinterpret_cast<HWND*>(param);
  const int id = GetDlgCtrlID(candidate);
  wchar_t name[60]{};
  if ((id == 1148 || id == 1152 || id == 1001) && IsWindowVisible(candidate) &&
      GetClassNameW(candidate, name, 60) &&
      (wcscmp(name, L"Edit") == 0 || wcscmp(name, L"ComboBox") == 0 ||
       wcscmp(name, L"ComboBoxEx32") == 0)) {
    *edit = candidate;
    return FALSE;
  }
  return TRUE;
}

ShellTask::Result Exercise(HWND owner, ShellTask::Request request,
                           const std::wstring& selection = {}) {
  ShellTask task;
  const auto started = GetTickCount64();
  const int previous = completions;
  Require(task.Start(owner, request), "start failed");
  Require(GetTickCount64() - started < 1000, "UI thread blocked in Start");
  Require(!task.Start(owner, request), "a second dialog was accepted");
  const bool modal = request.kind != Kind::thumbnail && request.kind != Kind::firewall;
  bool answered = false;
  int opened = -1;
  while (GetTickCount64() - started < 20000) {
    MSG message{};
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
      TranslateMessage(&message);
      DispatchMessageW(&message);
    }
    if (completions != previous) {
      auto value = task.Take();
      Require(value.has_value(), "empty completion");
      Require(!task.Take() && !task.busy(), "result not consumed exactly once");
      Require(!modal || answered, "dialog closed before response");
      Require(IsWindowEnabled(owner), "owner still disabled");
      return std::move(*value);
    }
    if (!answered && modal) {
      HWND popup = nullptr;
      EnumWindows(FindPopup, reinterpret_cast<LPARAM>(&popup));
      if (popup) {
        if (opened < 0) opened = ticks;
        if (ticks - opened >= 10) {
          Require(!IsWindowEnabled(owner), "owner should be modal");
          if (selection.empty()) {
            task.CancelDialog();
          } else {
            HWND edit = GetDlgItem(popup, 1148);  // Explorer file name picker.
            if (!edit) edit = GetDlgItem(popup, 1152);
            if (!edit) EnumChildWindows(popup, FindNameField, reinterpret_cast<LPARAM>(&edit));
            if (!edit) {
              Require(ticks - opened < 160, "no file name editor");
              MsgWaitForMultipleObjects(0, nullptr, FALSE, 20, QS_ALLINPUT);
              continue;
            }
            DWORD_PTR result{};
            Require(SendMessageTimeoutW(edit, WM_SETTEXT, 0,
                       reinterpret_cast<LPARAM>(selection.c_str()),
                       SMTO_ABORTIFHUNG, 2500, &result) != 0,
                    "file name editor did not respond");
            wchar_t accepted[2048]{};
            Require(SendMessageTimeoutW(edit, WM_GETTEXT, 2048,
                        reinterpret_cast<LPARAM>(accepted),
                        SMTO_ABORTIFHUNG, 2500, &result) != 0 &&
                    accepted == selection, "unexpected file name");
            PostMessageW(popup, WM_COMMAND, MAKEWPARAM(IDOK, BN_CLICKED), 0);
          }
          answered = true;
        }
      }
    }
    MsgWaitForMultipleObjects(0, nullptr, FALSE, 20, QS_ALLINPUT);
  }
  throw std::runtime_error(answered ? "dialog did not return" : "dialog not shown");
}

void CheckDragData(const fs::path& file) {
  Microsoft::WRL::ComPtr<IDataObject> data;
  Require(SUCCEEDED(FileExchange::DragData(file.wstring(), &data)) && data,
          "cannot create shell drag object");
  FORMATETC format{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  STGMEDIUM medium{};
  Require(SUCCEEDED(data->QueryGetData(&format)) &&
          SUCCEEDED(data->GetData(&format, &medium)), "missing CF_HDROP");
  const auto drop = static_cast<HDROP>(medium.hGlobal);
  wchar_t name[MAX_PATH]{};
  const bool ok = DragQueryFileW(drop, 0xffffffff, nullptr, 0) == 1 &&
                  DragQueryFileW(drop, 0, name, MAX_PATH) && file == fs::path(name);
  ReleaseStgMedium(&medium);
  Require(ok, "drag path mismatch");
}

int Check(const fs::path& directory) {
  wchar_t desktop[120]{};
  DWORD length{};
  Require(GetUserObjectInformationW(GetThreadDesktop(GetCurrentThreadId()),
              UOI_NAME, desktop, sizeof(desktop), &length) &&
              std::wstring(desktop).find(L"AirSubShellTest-") == 0,
          "test must run on a private desktop");
  WNDCLASSW cls{};
  cls.lpfnWndProc = Owner;
  cls.hInstance = GetModuleHandleW(nullptr);
  cls.lpszClassName = L"AirSubShellTestOwner";
  Require(RegisterClassW(&cls) != 0, "cannot register owner");
  HWND window = CreateWindowW(cls.lpszClassName, L"Test", WS_OVERLAPPEDWINDOW,
                              0, 0, 600, 400, nullptr, nullptr, cls.hInstance, nullptr);
  Require(window != nullptr, "cannot create owner");
  ShowWindow(window, SW_SHOW);
  SetTimer(window, 1, 20, nullptr);
  const fs::path file = directory / L"测试 file.png";
  const fs::path copy = directory / L"另存为.txt";
  std::ofstream(file) << "AirSub";
  for (const auto kind : {Kind::media, Kind::files, Kind::avatar}) {
    const auto cancelled = Exercise(window, {kind});
    Require(cancelled.status == HRESULT_FROM_WIN32(ERROR_CANCELLED) &&
            cancelled.paths.empty(), "cancel produced files");
    const auto selected = Exercise(window, {kind}, file.wstring());
    Require(SUCCEEDED(selected.status) && selected.paths.size() == 1 &&
            selected.paths.front() == file.wstring(), "wrong selection");
    std::cout << "Cancel and pick passed, mode " << static_cast<int>(kind) << std::endl;
  }
  const auto video = directory / L"video.mp4";
  std::ofstream(video) << "AirSub";
  Require(SUCCEEDED(OleInitialize(nullptr)), "OLE unavailable");
  CheckDragData(file);
  CheckDragData(video);
  OleUninitialize();
  std::cout << "Shell drag data passed for Unicode and video paths" << std::endl;
  const auto both = Exercise(window, {Kind::media},
      L"\"" + file.wstring() + L"\" \"" + video.wstring() + L"\"");
  Require(SUCCEEDED(both.status) && both.paths.size() == 2, "media multi-select failed");
  std::cout << "Multiple media returned" << std::endl;
  const ShellTask::Request save{Kind::save, file.wstring(), L"result.txt"};
  Require(Exercise(window, save).status == HRESULT_FROM_WIN32(ERROR_CANCELLED),
          "save cancellation failed");
  Require(SUCCEEDED(Exercise(window, save, copy.wstring()).status) &&
          fs::file_size(copy) == fs::file_size(file), "save failed");
  const auto marked = directory / L"标注副本";
  const ShellTask::Request markup{Kind::save, file.wstring(), L"标注副本.png",
                                 {137, 80, 78, 71, 13, 10, 26, 10}};
  Require(Exercise(window, markup).status == HRESULT_FROM_WIN32(ERROR_CANCELLED),
          "markup cancellation failed");
  Require(SUCCEEDED(Exercise(window, markup, marked.wstring()).status) &&
          fs::file_size(directory / L"标注副本.png") == markup.png.size() &&
          fs::file_size(file) == 6, "markup must save into a separate PNG");
  const auto report = directory / L"AirSub-log-20261230T123456Z.zip";
  const char empty_zip[22] = {'P', 'K', 5, 6};
  std::ofstream(report, std::ios::binary).write(empty_zip, sizeof(empty_zip));
  const ShellTask::Request zip{Kind::save, report.wstring(), report.filename().wstring()};
  const auto renamed = directory / L"日志副本";
  Require(SUCCEEDED(Exercise(window, zip, renamed.wstring()).status) &&
          fs::file_size(directory / L"日志副本.zip") == sizeof(empty_zip),
          "save lost the ZIP extension or changed the file size");
  Require(Exercise(window, {Kind::thumbnail, (directory / L"none.mp4").wstring()})
              .preview.empty(), "bad preview fallback");
  const auto status = Exercise(window, {Kind::firewall});
  Require(SUCCEEDED(status.status) && !status.policy.empty(), "missing firewall summary");
  std::cout << "Local firewall hint: " << status.policy << std::endl;
  KillTimer(window, 1);
  DestroyWindow(window);
  std::cout << "Save and preview passed, UI ticks " << ticks
            << ", completions " << completions << std::endl;
  return 0;
}
}  // namespace

int wmain(int argc, wchar_t** argv) {
  try {
    if (argc == 2) return Check(argv[1]);
    const std::wstring label = L"AirSubShellTest-" + std::to_wstring(GetCurrentProcessId());
    HDESK desktop = CreateDesktopW(label.c_str(), nullptr, nullptr, 0, GENERIC_ALL, nullptr);
    Require(desktop != nullptr, "private desktop unavailable");
    auto temp = fs::temp_directory_path() / label;
    Require(fs::create_directory(temp), "cannot create test directory");
    wchar_t program[MAX_PATH]{};
    Require(GetModuleFileNameW(nullptr, program, MAX_PATH) < MAX_PATH, "path too long");
    auto cmd = std::wstring(L"\"") + program + L"\" \"" + temp.wstring() + L"\"";
    STARTUPINFOW startup{};
    startup.cb = sizeof(startup);
    startup.lpDesktop = const_cast<LPWSTR>(label.c_str());
    startup.dwFlags = STARTF_USESHOWWINDOW;
    startup.wShowWindow = SW_HIDE;
    PROCESS_INFORMATION child{};
    Require(CreateProcessW(program, cmd.data(), nullptr, nullptr, FALSE, 0,
                           nullptr, nullptr, &startup, &child) != FALSE,
            "cannot run hidden dialog fixture");
    CloseHandle(child.hThread);
    if (WaitForSingleObject(child.hProcess, 95000) != WAIT_OBJECT_0) {
      TerminateProcess(child.hProcess, 2);
      WaitForSingleObject(child.hProcess, 3000);
    }
    DWORD code = 1;
    GetExitCodeProcess(child.hProcess, &code);
    CloseHandle(child.hProcess);
    CloseDesktop(desktop);
    fs::remove(temp / L"测试 file.png");
    fs::remove(temp / L"另存为.txt");
    fs::remove(temp / L"标注副本.png");
    fs::remove(temp / L"AirSub-log-20261230T123456Z.zip");
    fs::remove(temp / L"日志副本");
    fs::remove(temp / L"日志副本.zip");
    fs::remove(temp / L"video.mp4");
    fs::remove(temp);
    return static_cast<int>(code);
  } catch (const std::exception& error) {
    std::cerr << error.what() << std::endl;
    return 1;
  }
}
