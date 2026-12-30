// Local regression checks for Windows adapter ranking. No network traffic.
#include "../../windows/runner/lan_policy.h"
#include "../../windows/runner/lan_interfaces.h"

#include <iostream>
#include <stdexcept>

using airsub_lan::Access;
using airsub_lan::Candidate;
using airsub_lan::Kind;

void Require(bool condition, const char* reason) {
  if (!condition) throw std::runtime_error(reason);
}

int main() {
  const Candidate ethernet{Kind::kLan, 0xc0a80a02, 24, 1, 5, 5, Access::kLocal};
  const Candidate wifi{Kind::kLan, 0x0a000104, 24, 2, 55, 65, Access::kInternet};
  const Candidate bridge{Kind::kTapFallback, 0xc0a80119, 24, 3, 500, 1000, Access::kInternet};
  const Candidate hotspot{Kind::kLan, 0xc0a88901, 24, 4, 10, std::nullopt, Access::kLocal};
  Require(ethernet.Eligible() && wifi.Eligible() && bridge.Eligible(), "LAN candidates missing");
  Require(wifi.Rank() < ethernet.Rank(), "local-only Ethernet wins over online Wi-Fi");
  Require(bridge.Rank() < ethernet.Rank(), "online bridge must beat offline Ethernet");
  Require(wifi.Rank() < bridge.Rank(), "prefer online hardware over a bridge");
  Require(hotspot.Eligible(), "offline hotspot needs no gateway");

  auto other = ethernet;
  other.access = Access::kInternet;
  Require(other.Rank() < wifi.Rank(), "metric breaks ties for Internet routes");
  other.access = Access::kLimited;
  Require(wifi.Rank() < other.Rank(), "captive portal wins over Internet");
  other.access = Access::kUnknown;
  Require(other.Eligible(), "NCSI disabled should allow LAN use");
  other.kind = Kind::kSkip;
  Require(!other.Eligible(), "excluded virtual adapter entered the list");
  other = bridge;
  other.cost.reset();
  Require(!other.Eligible(), "unrouted TAP entered the list");
  other = bridge;
  other.ip = 0x08080808;
  Require(!other.Eligible(), "non-LAN TAP entered the list");
  for (uint32_t ip : {0x7f000001u, 0xa9fe0101u, 0xc0a80100u, 0xc0a801ffu}) {
    Require(!airsub_lan::IsLanAddress(ip, 24), "invalid local address");
  }

  // Query the same production path used by the UI and the native tray.
  // Keep real addresses out of test logs and public build logs.
  const auto local = LanInterfaces();
  std::cout << "LAN priority checks passed. Eligible IPv4 addresses: "
            << local.size() << std::endl;
  return 0;
}
