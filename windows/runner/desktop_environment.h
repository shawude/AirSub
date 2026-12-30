#ifndef RUNNER_DESKTOP_ENVIRONMENT_H_
#define RUNNER_DESKTOP_ENVIRONMENT_H_

#include <windows.h>
#include <shlobj.h>

#include <string>

std::wstring DeviceName();
std::wstring AppFolder(REFKNOWNFOLDERID id);

#endif  // RUNNER_DESKTOP_ENVIRONMENT_H_
