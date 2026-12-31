#include "portable_update.h"

#include <bcrypt.h>
#include <objbase.h>

#include <cstdint>
#include <utility>
#include <vector>

namespace {
std::shared_ptr<PortableUpdate> pending;
constexpr HRESULT kManual = HRESULT_FROM_WIN32(ERROR_NOT_SUPPORTED);
#if defined(_M_ARM64)
constexpr WORD kMachine = IMAGE_FILE_MACHINE_ARM64;
constexpr auto kSuffix = L"-windows-arm64.exe";
#else
constexpr WORD kMachine = IMAGE_FILE_MACHINE_AMD64;
constexpr auto kSuffix = L"-windows-x64.exe";
#endif

std::wstring Environment(const wchar_t* name) {
  std::wstring value(32768, L'\0');
  const auto n = GetEnvironmentVariableW(name, value.data(),
                                         static_cast<DWORD>(value.size()));
  if (!n || n >= value.size()) return {};
  value.resize(n);
  return value;
}

bool IsDigest(const std::wstring& hash) {
  return hash.size() == 64 &&
         hash.find_first_not_of(L"0123456789abcdefABCDEF") == std::wstring::npos;
}

// The launcher, staging and backup paths never come from a remote manifest.
bool LocalFile(const std::wstring& path) {
  if (path.size() < 4 || path[1] != L':' || path[2] != L'\\' ||
      path.find(L':', 2) != std::wstring::npos ||
      path.find(L'\0') != std::wstring::npos) return false;
  wchar_t normalized[32768]{};
  const auto n = GetFullPathNameW(path.c_str(), ARRAYSIZE(normalized),
                                  normalized, nullptr);
  if (n == 0 || n >= ARRAYSIZE(normalized) || path != normalized ||
      GetDriveTypeW(path.substr(0, 3).c_str()) == DRIVE_REMOTE) return false;
  for (auto end = path.find(L'\\', 3); end != std::wstring::npos;
       end = path.find(L'\\', end + 1)) {
    const auto attr = GetFileAttributesW(path.substr(0, end).c_str());
    if (attr == INVALID_FILE_ATTRIBUTES || !(attr & FILE_ATTRIBUTE_DIRECTORY) ||
        (attr & FILE_ATTRIBUTE_REPARSE_POINT)) return false;
  }
  return true;
}

bool DownloadPath(const std::wstring& path) {
  wchar_t temp[32768]{};
  const auto n = GetTempPathW(ARRAYSIZE(temp), temp);
  if (!n || n >= ARRAYSIZE(temp) || !LocalFile(path)) return false;
  const auto root = std::wstring(temp) + L"airsub-updates\\airsub-";
  if (_wcsnicmp(root.c_str(), path.c_str(), root.size())) return false;
  const auto split = path.find(L'\\', root.size());
  if (split != root.size() + 32 ||
      path.find(L'\\', split + 1) != std::wstring::npos) return false;
  const auto subdir = path.substr(root.size(), split - root.size());
  return subdir.find_first_not_of(L"0123456789abcdef") == std::wstring::npos;
}

bool VerifyHash(HANDLE file, const std::wstring& expected) {
  if (file == INVALID_HANDLE_VALUE || !IsDigest(expected)) return false;
  BY_HANDLE_FILE_INFORMATION info{};
  if (!GetFileInformationByHandle(file, &info) || info.nNumberOfLinks != 1 ||
      (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY |
                                FILE_ATTRIBUTE_REPARSE_POINT))) return false;
  BCRYPT_ALG_HANDLE alg = nullptr;
  BCRYPT_HASH_HANDLE hash = nullptr;
  if (!BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM,
                                                  nullptr, 0))) return false;
  bool ok = BCRYPT_SUCCESS(BCryptCreateHash(alg, &hash, nullptr, 0, nullptr, 0, 0));
  BYTE bytes[65536];
  DWORD size = 0;
  while (ok) {
    ok = ReadFile(file, bytes, sizeof(bytes), &size, nullptr) != FALSE;
    if (!ok || size == 0) break;
    ok = BCRYPT_SUCCESS(BCryptHashData(hash, bytes, size, 0));
  }
  BYTE digest[32]{};
  if (ok) ok = BCRYPT_SUCCESS(BCryptFinishHash(hash, digest, sizeof(digest), 0));
  if (hash) BCryptDestroyHash(hash);
  BCryptCloseAlgorithmProvider(alg, 0);
  if (!ok) return false;
  constexpr auto hex = L"0123456789ABCDEF";
  std::wstring actual;
  for (auto byte : digest) {
    actual += hex[byte >> 4];
    actual += hex[byte & 15];
  }
  return !_wcsicmp(actual.c_str(), expected.c_str());
}

// Keep a share-read-only handle across version checks, copying and launch.
class Image {
 public:
  Image(const std::wstring& path, const std::wstring& digest)
      : file_(CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                          OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr)),
        valid_(VerifyHash(file_, digest)) {}
  ~Image() { if (file_ != INVALID_HANDLE_VALUE) CloseHandle(file_); }
  Image(const Image&) = delete;
  Image& operator=(const Image&) = delete;
  bool valid() const { return valid_; }

  bool Version(const std::wstring& path, uint64_t* result) const {
    if (!valid_) return false;
    LARGE_INTEGER offset{};
    DWORD read = 0;
    IMAGE_DOS_HEADER dos{};
    if (!SetFilePointerEx(file_, offset, nullptr, FILE_BEGIN) ||
        !ReadFile(file_, &dos, sizeof(dos), &read, nullptr) ||
        read != sizeof(dos) || dos.e_magic != IMAGE_DOS_SIGNATURE ||
        dos.e_lfanew < 0) return false;
    offset.QuadPart = dos.e_lfanew;
    IMAGE_NT_HEADERS64 pe{};
    if (!SetFilePointerEx(file_, offset, nullptr, FILE_BEGIN) ||
        !ReadFile(file_, &pe, sizeof(pe), &read, nullptr) ||
        read != sizeof(pe) || pe.Signature != IMAGE_NT_SIGNATURE ||
        pe.FileHeader.Machine != kMachine ||
        pe.OptionalHeader.Magic != IMAGE_NT_OPTIONAL_HDR64_MAGIC) return false;
    DWORD dummy = 0;
    const auto size = GetFileVersionInfoSizeW(path.c_str(), &dummy);
    if (!size || size > 1024 * 1024) return false;
    std::vector<BYTE> data(size);
    void* raw = nullptr;
    UINT length = 0;
    if (!GetFileVersionInfoW(path.c_str(), 0, size, data.data()) ||
        !VerQueryValueW(data.data(), L"\\", &raw, &length) ||
        length < sizeof(VS_FIXEDFILEINFO)) return false;
    const auto& info = *static_cast<VS_FIXEDFILEINFO*>(raw);
    if (info.dwSignature != VS_FFI_SIGNATURE || info.dwFileType != VFT_APP)
      return false;
    *result = (static_cast<uint64_t>(info.dwFileVersionMS) << 32) |
              info.dwFileVersionLS;
    if (!VerQueryValueW(data.data(), L"\\VarFileInfo\\Translation",
                        &raw, &length) || length < sizeof(DWORD)) return false;
    const auto pair = static_cast<const WORD*>(raw);
    wchar_t prefix[48]{};
    swprintf_s(prefix, L"\\StringFileInfo\\%04x%04x\\", pair[0], pair[1]);
    const auto matches = [&](const wchar_t* field, const wchar_t* expected) {
      const auto key = std::wstring(prefix) + field;
      return VerQueryValueW(data.data(), key.c_str(), &raw, &length) &&
             length > 0 && !wcscmp(static_cast<const wchar_t*>(raw), expected);
    };
    return matches(L"ProductName", L"AirSub") && matches(L"FileDescription", L"同频");
  }

 private:
  const HANDLE file_;
  const bool valid_;
};

bool Launch(const std::wstring& path, const std::wstring& hash, bool verify,
            bool* confirmed = nullptr) {
  Image image(path, hash);
  if (!image.valid()) return false;
  auto command = L"\"" + path + (verify ? L"\" --verify" : L"\"");
  const auto directory = path.substr(0, path.rfind(L'\\') + 1);
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process{};
  if (!CreateProcessW(path.c_str(), command.data(), nullptr, nullptr, FALSE,
                      CREATE_NO_WINDOW, nullptr, directory.c_str(), &startup,
                      &process)) return false;
  CloseHandle(process.hThread);
  const DWORD wait = WaitForSingleObject(process.hProcess, 60000);
  DWORD code = 1;
  const bool ok = wait == WAIT_OBJECT_0 &&
                  GetExitCodeProcess(process.hProcess, &code) && code == 0;
  CloseHandle(process.hProcess);
  if (confirmed) *confirmed = ok;
  // A slow interactive startup might still succeed. Never start a second
  // copy or replace a running executable merely because a timer expired.
  return ok || (!verify && wait == WAIT_TIMEOUT);
}
}  // namespace

bool PortableUpdate::Available() {
  const auto target = Environment(L"AIRSUB_PORTABLE_PATH");
  if (!IsDigest(Environment(L"AIRSUB_PORTABLE_SHA256")) || !LocalFile(target) ||
      _wcsicmp(target.c_str() + target.size() - 4, L".exe")) return false;
  const auto attr = GetFileAttributesW(target.c_str());
  return !(attr & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_READONLY |
                   FILE_ATTRIBUTE_DIRECTORY));
}

bool PortableUpdate::IsReleaseUrl(const std::wstring& url) {
  constexpr auto base = L"https://github.com/shawude/AirSub/releases/";
  if (url == std::wstring(base) + L"latest") return true;
  const auto prefix = std::wstring(base) + L"tag/";
  if (url.size() > 96 || url.compare(0, prefix.size(), prefix)) return false;
  auto pos = prefix.size();
  if (pos < url.size() && url[pos] == L'v') ++pos;
  for (int i = 0; i < 3; ++i) {
    const auto start = pos;
    while (pos < url.size() && url[pos] >= L'0' && url[pos] <= L'9') ++pos;
    if (start == pos || pos - start > 10) return false;
    if (i != 2 && (pos == url.size() || url[pos++] != L'.')) return false;
  }
  return pos == url.size();
}

HRESULT PortableUpdate::Prepare(const std::wstring& download,
                                const std::wstring& sha256,
                                std::shared_ptr<PortableUpdate>* result) {
  const auto target = Environment(L"AIRSUB_PORTABLE_PATH");
  const auto original = Environment(L"AIRSUB_PORTABLE_SHA256");
  if (!LocalFile(target) || _wcsicmp(target.c_str() + target.size() - 4, L".exe") ||
      !IsDigest(original)) return kManual;
  if (!DownloadPath(download) || !IsDigest(sha256)) return E_INVALIDARG;
  Image current(target, original), candidate(download, sha256);
  uint64_t old_version = 0, new_version = 0;
  if (!current.Version(target, &old_version)) return kManual;
  if (!candidate.Version(download, &new_version) || new_version <= old_version)
    return E_INVALIDARG;
  const auto name = L"AirSub-v" + std::to_wstring(new_version >> 48) + L"." +
                    std::to_wstring((new_version >> 32) & 65535) + L"." +
                    std::to_wstring((new_version >> 16) & 65535) + kSuffix;
  if (name != download.substr(download.rfind(L'\\') + 1)) return E_INVALIDARG;

  GUID id{};
  wchar_t suffix[40]{};
  if (FAILED(CoCreateGuid(&id)) || !StringFromGUID2(id, suffix, ARRAYSIZE(suffix)))
    return E_FAIL;
  const auto staged = target.substr(0, target.rfind(L'\\') + 1) +
                      L"AirSub-update-" + suffix + L".exe";
  auto plan = std::shared_ptr<PortableUpdate>(new PortableUpdate);
  if (!CopyFileW(download.c_str(), staged.c_str(), TRUE)) return kManual;
  plan->staged_ = staged;
  plan->target_ = target;
  plan->old_hash_ = original;
  plan->new_hash_ = sha256;
  if (!Launch(staged, sha256, true)) return E_INVALIDARG;
  *result = std::move(plan);
  return S_OK;
}

PortableUpdate::~PortableUpdate() {
  if (!staged_.empty() && Image(staged_, new_hash_).valid())
    DeleteFileW(staged_.c_str());
}

bool PortableUpdate::InstallAndRestart() {
  if (!LocalFile(target_) || !Image(target_, old_hash_).valid() ||
      !Image(staged_, new_hash_).valid()) return false;
  const auto backup = staged_ + L".bak";
  if (GetFileAttributesW(backup.c_str()) != INVALID_FILE_ATTRIBUTES ||
      GetLastError() != ERROR_FILE_NOT_FOUND) return false;
  // All three paths are siblings. Never copy over the launcher in place.
  if (ReplaceFileW(target_.c_str(), staged_.c_str(), backup.c_str(),
                   0, nullptr, nullptr)) {
    staged_.clear();
    bool confirmed = false;
    if (Launch(target_, new_hash_, false, &confirmed)) {
      if (confirmed && Image(backup, old_hash_).valid()) DeleteFileW(backup.c_str());
      return true;
    }
  }
  // ReplaceFile can leave only the backup after a failed rename. Restore
  // exactly our original, and never overwrite an unrelated replacement.
  if (Image(backup, old_hash_).valid()) {
    const auto flags = Image(target_, new_hash_).valid() ? MOVEFILE_REPLACE_EXISTING : 0u;
    MoveFileExW(backup.c_str(), target_.c_str(), flags | MOVEFILE_WRITE_THROUGH);
  }
  return false;
}

void PortableUpdate::Schedule(std::shared_ptr<PortableUpdate> update) {
  pending = std::move(update);
}

bool PortableUpdate::RestartAfterClose() {
  if (!pending) return true;
  auto update = std::move(pending);
  if (update->InstallAndRestart()) return true;
  MessageBoxW(nullptr,
              L"未能替换或启动新版本。请检查原程序所在目录，必要时从发布页手动更新。",
              L"同频", MB_ICONWARNING | MB_OK);
  return Launch(update->target_, update->old_hash_, false);
}
