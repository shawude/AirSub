#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <shobjidl.h>

#include <algorithm>

#include "flutter_window.h"
#include "media_window.h"
#include "portable_update.h"
#include "standby_launcher.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  auto command_line_arguments = GetCommandLineArguments();
  // Keep one ANGLE renderer per process. Auxiliary windows receive content
  // only through their parent's private pipes. Never start a second chat.
  if (command_line_arguments.size() == 1 &&
      (command_line_arguments.front() == "--media-viewer" ||
       command_line_arguments.front() == "--photo-editor")) {
    const auto com = OleInitialize(nullptr);
    SetCurrentProcessExplicitAppUserModelID(L"AirSub.TongPin");
    const int result = MediaWindow(command_line_arguments.front() == "--photo-editor").Run();
    if (SUCCEEDED(com)) OleUninitialize();
    return result;
  }
  const bool tray_only = command_line_arguments.size() == 1 &&
                         command_line_arguments.front() == "--tray";
  const bool restoring = command_line_arguments.size() == 1 &&
                         command_line_arguments.front() == "--restore-safe";
  const bool standalone =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--standalone") != command_line_arguments.end();
  standby::allowed = !restoring && !standalone;
  if (!standalone && standby::ActivateExisting(tray_only)) return EXIT_SUCCESS;
  // Return to the tray instance without opening a second store or listener.
  if (!standalone) {
    if (HWND current = FindWindowW(L"AirSubDesktopWindow", nullptr)) {
      if (tray_only) return EXIT_SUCCESS;
      ShowWindow(current, IsIconic(current) ? SW_RESTORE : SW_SHOW);
      SetForegroundWindow(current);
      return EXIT_SUCCESS;
    }
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // OLE also initializes the UI thread's COM STA for shell drag-and-drop.
  const auto ole = ::OleInitialize(nullptr);
  SetCurrentProcessExplicitAppUserModelID(L"AirSub.TongPin");

  flutter::DartProject project(L"data");
  // On Windows the Impeller resource pools remain resident after the window
  // is hidden. Skia honors the foreground/tray cache budget set in Dart.
  // Keep the GPU compositor for textures, video playback and transitions.
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  if (tray_only || restoring) command_line_arguments.clear();
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, tray_only);
  Win32Window::Point origin(10, 10);
  constexpr LONG kInitialWidth = 1460, kInitialHeight = 900;
  Win32Window::Size size(kInitialWidth, kInitialHeight);
  if (!window.Create(L"airsub", origin, size)) {
    return EXIT_FAILURE;
  }
  const HWND hwnd = window.GetHandle();
  SetWindowTextW(hwnd, L"同频");
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);

  if (GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                      &monitor)) {
    const auto& work = monitor.rcWork;
    const LONG width = std::min<LONG>(kInitialWidth, work.right - work.left);
    const LONG height = std::min<LONG>(kInitialHeight, work.bottom - work.top);
    SetWindowPos(hwnd, nullptr, (work.left + work.right - width) / 2,
                 (work.top + work.bottom - height) / 2, width, height,
                 SWP_NOZORDER | SWP_NOACTIVATE);
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (SUCCEEDED(ole)) ::OleUninitialize();
  if (!PortableUpdate::RestartAfterClose()) return EXIT_FAILURE;
  return standby::LaunchAfterClose() ? EXIT_SUCCESS : EXIT_FAILURE;
}
