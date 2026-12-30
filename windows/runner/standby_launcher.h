#ifndef RUNNER_STANDBY_LAUNCHER_H_
#define RUNNER_STANDBY_LAUNCHER_H_

#include <windows.h>

// Handover takes place only after the Dart controller has closed the local
// vault and listener, and the previous window has finished being destroyed.
namespace standby {
enum class Next { none, tray, restore };
inline bool allowed = true;
inline Next next = Next::none;
bool Available();
bool ActivateExisting(bool tray_only);
bool LaunchAfterClose();
}  // namespace standby

#endif  // RUNNER_STANDBY_LAUNCHER_H_
