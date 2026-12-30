#ifndef RUNNER_STANDBY_WINDOW_H_
#define RUNNER_STANDBY_WINDOW_H_

#include <windows.h>

// Shared only by the two local executables. No paths, keys, or message text
// are passed through window messages or process command lines.
constexpr wchar_t kStandbyClass[] = L"AirSubStandbyWindow";
constexpr UINT kShowStandby = WM_APP + 0x431;
constexpr UINT kExitStandby = WM_APP + 0x432;

#endif  // RUNNER_STANDBY_WINDOW_H_
