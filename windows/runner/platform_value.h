#ifndef RUNNER_PLATFORM_VALUE_H_
#define RUNNER_PLATFORM_VALUE_H_

#include <windows.h>
#include <flutter/encodable_value.h>

#include <string>

namespace platform_value {
using Value = flutter::EncodableValue;

inline std::wstring Wide(const std::string& text) {
  const int n = static_cast<int>(text.size());
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                        text.data(), n, nullptr, 0);
  if (!count) return {};
  std::wstring value(count, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), n,
                      value.data(), count);
  return value;
}

template <class T>
T Field(const Value* arg, const char* key) {
  const auto* fields = std::get_if<flutter::EncodableMap>(arg);
  if (fields) {
    auto i = fields->find(Value(key));
    if (i != fields->end()) {
      if (const auto* value = std::get_if<T>(&i->second)) return *value;
    }
  }
  return T{};
}

}  // namespace platform_value

#endif  // RUNNER_PLATFORM_VALUE_H_
