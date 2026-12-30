#include "key_protection.h"

#include <windows.h>
#include <dpapi.h>

namespace {
constexpr size_t kStorageKeyBytes = 32;
constexpr size_t kMaximumBlob = 16384;
}  // namespace

bool ProtectDataKey(const std::vector<uint8_t>& input, bool wrap,
                    std::vector<uint8_t>* output) {
  if (!output || (wrap ? input.size() != kStorageKeyBytes
                       : input.size() <= kStorageKeyBytes ||
                             input.size() > kMaximumBlob)) {
    return false;
  }
  DATA_BLOB data{static_cast<DWORD>(input.size()),
                 const_cast<BYTE*>(input.data())};
  // This public application label binds the blob to this use. The Windows
  // user profile provides the actual protection, never machine-wide scope.
  BYTE label[] = "dev.airsub.storage.wrap.v1";
  DATA_BLOB context{static_cast<DWORD>(sizeof(label) - 1), label};
  DATA_BLOB result{};
  const auto flags = CRYPTPROTECT_UI_FORBIDDEN;
  const BOOL ok = wrap
      ? CryptProtectData(&data, L"AirSub local storage", &context, nullptr,
                         nullptr, flags, &result)
      : CryptUnprotectData(&data, nullptr, &context, nullptr, nullptr, flags,
                           &result);
  if (!ok) return false;
  const bool valid = result.pbData &&
      (wrap ? result.cbData > kStorageKeyBytes && result.cbData <= kMaximumBlob
            : result.cbData == kStorageKeyBytes);
  if (valid) {
    output->assign(result.pbData, result.pbData + result.cbData);
  }
  if (result.pbData) {
    SecureZeroMemory(result.pbData, result.cbData);
    LocalFree(result.pbData);
  }
  return valid;
}
