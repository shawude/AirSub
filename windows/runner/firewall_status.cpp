#include "firewall_status.h"

#include <windows.h>
#include <netfw.h>
#include <wrl/client.h>

#include <string>

namespace {
using Microsoft::WRL::ComPtr;

bool IsCurrentApp(INetFwRule* rule, const std::wstring& executable) {
  BSTR raw = nullptr;
  if (FAILED(rule->get_ApplicationName(&raw)) || !raw) return false;
  const bool match = CompareStringOrdinal(raw, -1, executable.c_str(), -1, TRUE) == CSTR_EQUAL;
  SysFreeString(raw);
  return match;
}
}  // namespace

// Read only. Never export policy details, paths, application names, profile
// names or addresses. Check the actual process, not the portable launcher.
const char* ReadApplicationFirewallStatus() {
  constexpr auto kUnknown = "unavailable";
  std::wstring path(32768, L'\0');
  const DWORD count = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (count == 0 || count >= path.size()) return kUnknown;
  path.resize(count);

  ComPtr<INetFwPolicy2> policy;
  if (FAILED(CoCreateInstance(__uuidof(NetFwPolicy2), nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(policy.GetAddressOf())))) return kUnknown;
  long active = 0;
  if (FAILED(policy->get_CurrentProfileTypes(&active)) || !active) return kUnknown;
  long enabled = 0;
  for (const auto profile : {NET_FW_PROFILE2_DOMAIN, NET_FW_PROFILE2_PRIVATE,
                             NET_FW_PROFILE2_PUBLIC}) {
    if (!(active & profile)) continue;
    VARIANT_BOOL on = VARIANT_FALSE;
    if (FAILED(policy->get_FirewallEnabled(profile, &on))) return kUnknown;
    if (on == VARIANT_FALSE) continue;
    enabled |= profile;
    VARIANT_BOOL locked = VARIANT_FALSE;
    if (SUCCEEDED(policy->get_BlockAllInboundTraffic(profile, &locked)) &&
        locked != VARIANT_FALSE) return "inboundLocked";
  }
  if (!enabled) return "firewallOff";

  ComPtr<INetFwRules> rules;
  ComPtr<IUnknown> items;
  ComPtr<IEnumVARIANT> enumerator;
  if (FAILED(policy->get_Rules(rules.GetAddressOf())) ||
      FAILED(rules->get__NewEnum(items.GetAddressOf())) ||
      FAILED(items.As(&enumerator))) return kUnknown;
  bool allow = false;
  const auto until = GetTickCount64() + 1800;
  while (GetTickCount64() < until) {
    VARIANT item;
    VariantInit(&item);
    const HRESULT hr = enumerator->Next(1, &item, nullptr);
    ComPtr<INetFwRule> rule;
    if (hr == S_OK && item.vt == VT_DISPATCH && item.pdispVal) {
      item.pdispVal->QueryInterface(IID_PPV_ARGS(rule.GetAddressOf()));
    }
    VariantClear(&item);
    if (hr == S_FALSE) return allow ? "allowRule" : "noAppRule";
    if (FAILED(hr)) return kUnknown;
    if (!rule || !IsCurrentApp(rule.Get(), path)) continue;
    NET_FW_RULE_DIRECTION direction;
    NET_FW_ACTION action;
    VARIANT_BOOL on = VARIANT_FALSE;
    long profiles = 0;
    if (FAILED(rule->get_Enabled(&on)) || !on ||
        FAILED(rule->get_Direction(&direction)) || direction != NET_FW_RULE_DIR_IN ||
        FAILED(rule->get_Profiles(&profiles)) || !(profiles & enabled) ||
        FAILED(rule->get_Action(&action))) continue;
    if (action == NET_FW_ACTION_BLOCK) return "blockRule";
    if (action == NET_FW_ACTION_ALLOW) allow = true;
  }
  return kUnknown;
}
