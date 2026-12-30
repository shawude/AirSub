#ifndef RUNNER_LAN_POLICY_H_
#define RUNNER_LAN_POLICY_H_

#include <cstdint>
#include <optional>
#include <tuple>

namespace airsub_lan {
enum class Kind { kSkip, kLan, kTapFallback };
enum class Access { kUnknown, kLocal, kInternet, kLimited, kDisconnected };

inline bool IsPrivate(uint32_t ip) {
  return (ip >> 24) == 10 || (ip >> 20) == 0xac1 ||
         (ip >> 16) == 0xc0a8 || (ip >> 22) == 0x191;
}

inline bool IsLanAddress(uint32_t ip, uint8_t prefix) {
  if (prefix == 0 || prefix > 30 || (ip >> 24) == 0 ||
      (ip >> 24) == 127 || (ip >> 16) == 0xa9fe || (ip >> 24) >= 224) {
    return false;
  }
  const uint32_t hosts = UINT32_MAX >> prefix;
  return (ip & hosts) != 0 && (ip & hosts) != hosts;
}

struct Candidate {
  Kind kind;
  uint32_t ip;
  uint8_t prefix;
  uint32_t index;
  uint32_t metric;
  std::optional<uint64_t> cost;
  Access access;

  bool Eligible() const {
    if (kind == Kind::kSkip || !IsLanAddress(ip, prefix)) return false;
    return kind != Kind::kTapFallback || (cost && IsPrivate(ip));
  }

  // Prefer Windows-confirmed Internet access, not merely a default route.
  // When probes are blocked or the LAN is offline, keep local-only routes.
  auto Rank() const {
    const int tier = access == Access::kInternet ? 0 :
                     access == Access::kDisconnected ? 3 :
                     access == Access::kLimited ? 2 : 1;
    return std::make_tuple(tier, !cost, kind == Kind::kTapFallback,
                           !IsPrivate(ip), cost.value_or(metric), index, ip);
  }
};
}  // namespace airsub_lan
#endif  // RUNNER_LAN_POLICY_H_
