#include "desktop_environment.h"

std::wstring DeviceName() {
  // The DNS hostname is not subject to the legacy 15-character NetBIOS limit.
  DWORD size = 0;
  GetComputerNameExW(ComputerNamePhysicalDnsHostname, nullptr, &size);
  if (size) {
    std::wstring name(size, L'\0');
    if (GetComputerNameExW(ComputerNamePhysicalDnsHostname, name.data(), &size) &&
        size) {
      name.resize(size);
      return name;
    }
  }
  wchar_t fallback[MAX_COMPUTERNAME_LENGTH + 1]{};
  size = MAX_COMPUTERNAME_LENGTH + 1;
  return GetComputerNameW(fallback, &size) ? fallback : L"";
}

std::wstring AppFolder(REFKNOWNFOLDERID id) {
  PWSTR raw = nullptr;
  if (FAILED(SHGetKnownFolderPath(id, KF_FLAG_CREATE, nullptr, &raw))) {
    return {};
  }
  std::wstring dir(raw);
  CoTaskMemFree(raw);
  dir += L"\\AirSub";
  if (!CreateDirectoryW(dir.c_str(), nullptr)) {
    const DWORD attributes = GetFileAttributesW(dir.c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES ||
        !(attributes & FILE_ATTRIBUTE_DIRECTORY)) {
      return {};
    }
  }
  return dir;
}
