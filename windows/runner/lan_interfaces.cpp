#include "lan_interfaces.h"
#include "lan_policy.h"

#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>

#include <algorithm>
#include <cstdint>
#include <cwctype>
#include <memory>
#include <optional>
#include <set>
#include <string>
#include <vector>

namespace {
template <typename Table>
using TablePtr = std::unique_ptr<Table, decltype(&FreeMibTable)>;

using airsub_lan::Access;
using airsub_lan::Candidate;
using airsub_lan::IsLanAddress;
using airsub_lan::Kind;

// Ask NCSI for this interface's current status. No application traffic is
// sent to an external host. The API is optional before Windows 10 2004.
Access Connectivity(NET_IFINDEX index) {
  using Query = DWORD(WINAPI*)(NET_IFINDEX, NL_NETWORK_CONNECTIVITY_HINT*);
  static const auto query = reinterpret_cast<Query>(GetProcAddress(
      GetModuleHandleW(L"iphlpapi.dll"), "GetNetworkConnectivityHintForInterface"));
  NL_NETWORK_CONNECTIVITY_HINT hint{};
  if (!query || query(index, &hint) != NO_ERROR) return Access::kUnknown;
  switch (hint.ConnectivityLevel) {
    case NetworkConnectivityLevelHintInternetAccess:
      return Access::kInternet;
    case NetworkConnectivityLevelHintLocalAccess:
      return Access::kLocal;
    case NetworkConnectivityLevelHintConstrainedInternetAccess:
      return Access::kLimited;
    case NetworkConnectivityLevelHintNone:
      return Access::kDisconnected;
    default:
      return Access::kUnknown;
  }
}

Kind Classify(const MIB_IF_ROW2& link) {
  const auto& flags = link.InterfaceAndOperStatusFlags;
  if (link.OperStatus != IfOperStatusUp ||
      link.AdminStatus != NET_IF_ADMIN_STATUS_UP ||
      link.MediaConnectState == MediaConnectStateDisconnected ||
      flags.NotMediaConnected || flags.FilterInterface || flags.Paused ||
      link.Type == IF_TYPE_TUNNEL || link.Type == IF_TYPE_SOFTWARE_LOOPBACK ||
      link.Type == IF_TYPE_PPP) {
    return Kind::kSkip;
  }

  std::wstring name = std::wstring(link.Description) + L" " + link.Alias;
  std::transform(name.begin(), name.end(), name.begin(), [](wchar_t c) {
    return static_cast<wchar_t>(std::towlower(c));
  });
  const auto has = [&name](const wchar_t* text) {
    return name.find(text) != std::wstring::npos;
  };
  // VM switches can have excellent interface metrics despite providing no
  // path to the handset. Never promote them just because a prefix is private.
  if (has(L"vethernet") || has(L"hyper-v") || has(L"wsl") ||
      has(L"vmware") || has(L"virtualbox") || has(L"vbox") ||
      has(L"wintun") || has(L"wireguard") || has(L"tailscale") ||
      has(L"zerotier") || has(L"vpn") || has(L"tunnel")) {
    return Kind::kSkip;
  }
  // A Windows mobile hotspot is usually a software Wi-Fi Direct adapter.
  // It has an on-link network even if the PC has no internet gateway.
  if (link.Type == IF_TYPE_IEEE80211 || has(L"wi-fi direct") ||
      has(L"hosted network") || has(L"托管网络")) {
    return Kind::kLan;
  }
  if (flags.HardwareInterface && link.Type == IF_TYPE_ETHERNET_CSMACD) {
    return Kind::kLan;
  }
  // Some hosts are connected only via a bridged TAP Ethernet driver.
  // Consider it only if a LAN gateway is actually routed via this subnet.
  if (link.MediaType == NdisMedium802_3 && has(L"tap-windows")) {
    return Kind::kTapFallback;
  }
  return Kind::kSkip;
}

// RouteMetric is an offset. Windows adds InterfaceMetric to obtain the cost.
// For multi-address adapters, count a gateway only for its actual subnet.
std::optional<uint64_t> DefaultCost(const MIB_IPFORWARD_TABLE2* routes,
                                    const MIB_IPINTERFACE_ROW& nic,
                                    uint32_t ip, uint8_t prefix) {
  if (!routes || nic.DisableDefaultRoutes) return std::nullopt;
  std::optional<uint64_t> best;
  const uint32_t mask = ~(UINT32_MAX >> prefix);
  for (ULONG i = 0; i < routes->NumEntries; ++i) {
    const auto& route = routes->Table[i];
    if (route.InterfaceIndex != nic.InterfaceIndex ||
        route.DestinationPrefix.PrefixLength != 0 ||
        route.NextHop.si_family != AF_INET || route.Loopback ||
        !route.ValidLifetime) {
      continue;
    }
    const auto gateway = ntohl(route.NextHop.Ipv4.sin_addr.s_addr);
    if (!IsLanAddress(gateway, prefix) || gateway == ip ||
        (ip & mask) != (gateway & mask)) {
      continue;
    }
    const uint64_t cost = static_cast<uint64_t>(route.Metric) + nic.Metric;
    if (!best || cost < *best) best = cost;
  }
  return best;
}

std::vector<LanAddress> Encode(std::vector<Candidate> candidates) {
  std::sort(candidates.begin(), candidates.end(),
            [](const Candidate& a, const Candidate& b) {
              return a.Rank() < b.Rank();
            });
  std::vector<LanAddress> output;
  std::set<uint32_t> seen;
  for (const auto& candidate : candidates) {
    if (!candidate.Eligible()) continue;
    // A working bridge may now precede a local-only hardware adapter.
    if (candidate.kind == Kind::kTapFallback && !output.empty()) continue;
    if (!seen.insert(candidate.ip).second) continue;
    IN_ADDR source{};
    source.s_addr = htonl(candidate.ip);
    char ip[INET_ADDRSTRLEN]{};
    if (!InetNtopA(AF_INET, &source, ip, sizeof(ip))) continue;
    output.push_back({ip, candidate.prefix});
  }
  return output;
}
}  // namespace

std::vector<LanAddress> LanInterfaces() {
  // Read the local IP Helper tables only. This sends no probes and changes
  // neither system routes nor network configuration.
  PMIB_UNICASTIPADDRESS_TABLE unicast = nullptr;
  if (GetUnicastIpAddressTable(AF_INET, &unicast) != NO_ERROR) return {};
  TablePtr<MIB_UNICASTIPADDRESS_TABLE> addresses(unicast, FreeMibTable);
  PMIB_IPFORWARD_TABLE2 forwarding = nullptr;
  if (GetIpForwardTable2(AF_INET, &forwarding) != NO_ERROR) forwarding = nullptr;
  TablePtr<MIB_IPFORWARD_TABLE2> routes(forwarding, FreeMibTable);

  std::vector<Candidate> candidates;
  for (ULONG i = 0; i < addresses->NumEntries; ++i) {
    const auto& local = addresses->Table[i];
    if (local.SkipAsSource || local.DadState != IpDadStatePreferred ||
        !local.ValidLifetime) {
      continue;
    }
    const auto ip = ntohl(local.Address.Ipv4.sin_addr.s_addr);
    const auto prefix = local.OnLinkPrefixLength;
    if (!IsLanAddress(ip, prefix)) continue;
    MIB_IF_ROW2 link{};
    link.InterfaceLuid = local.InterfaceLuid;
    if (GetIfEntry2(&link) != NO_ERROR) continue;
    const auto kind = Classify(link);
    if (kind == Kind::kSkip) continue;

    MIB_IPINTERFACE_ROW nic{};
    nic.Family = AF_INET;
    nic.InterfaceLuid = local.InterfaceLuid;
    if (GetIpInterfaceEntry(&nic) != NO_ERROR || !nic.Connected) continue;
    const auto cost = DefaultCost(routes.get(), nic, ip, prefix);
    candidates.push_back({kind, ip, prefix, nic.InterfaceIndex, nic.Metric,
                          cost, Connectivity(nic.InterfaceIndex)});
  }
  return Encode(std::move(candidates));
}
