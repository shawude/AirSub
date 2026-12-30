#include "nearby_service.h"

#include <winsock2.h>
#include <windows.h>
#include <windns.h>
#include <objbase.h>

#include <mutex>
#include <string>

namespace {
// Both the foreground app and the lightweight tray have one active listener.
// DNS-SD is asynchronous: keep the request until its final callback, including
// when a connection is established before registration completes.
class Publisher {
 public:
  void SetPort(int port) {
    std::scoped_lock lock(gate_);
    wanted_ = port > 0 && port <= 65535 ? static_cast<WORD>(port) : 0;
    if (state_ == State::kActive && wanted_ != request_.pServiceInstance->wPort) {
      Withdraw();
    } else if (state_ == State::kIdle && wanted_) {
      Register();
    }
  }

 private:
  enum class State { kIdle, kStarting, kActive, kStopping };

  void Reset() {
    if (request_.pServiceInstance) DnsServiceFreeInstance(request_.pServiceInstance);
    request_ = {};
    state_ = State::kIdle;
  }

  static void WINAPI Complete(DWORD status, void* context, PDNS_SERVICE_INSTANCE instance) {
    auto& self = *static_cast<Publisher*>(context);
    std::scoped_lock lock(self.gate_);
    if (instance && instance != self.request_.pServiceInstance) DnsServiceFreeInstance(instance);
    if (self.state_ == State::kStarting && status == ERROR_SUCCESS) {
      self.state_ = State::kActive;
      if (self.wanted_ != self.request_.pServiceInstance->wPort) self.Withdraw();
    } else {
      self.Reset();  // A later discovery tick can retry or start a new registration.
    }
  }

  void Register() {
    GUID guid{};
    wchar_t id[40]{};
    wchar_t computer[256]{};
    DWORD length = 256;
    if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, id, 40) ||
        !GetComputerNameExW(ComputerNameDnsHostname, computer, &length)) return;
    const auto name = L"AirSub-" + std::wstring(id + 1, 36) + L"._airsub._tcp.local";
    const auto host = std::wstring(computer, length) + L".local";
    request_.pServiceInstance = DnsServiceConstructInstance(
        name.c_str(), host.c_str(), nullptr, nullptr, wanted_, 0, 0, 0, nullptr, nullptr);
    if (!request_.pServiceInstance) return;
    request_.Version = DNS_QUERY_REQUEST_VERSION1;
    request_.pQueryContext = this;
    request_.pRegisterCompletionCallback = Complete;
    state_ = State::kStarting;
    if (DnsServiceRegister(&request_, nullptr) != DNS_REQUEST_PENDING) Reset();
  }

  void Withdraw() {
    state_ = State::kStopping;
    if (DnsServiceDeRegister(&request_, nullptr) != DNS_REQUEST_PENDING) Reset();
  }

  std::mutex gate_;
  WORD wanted_ = 0;
  State state_ = State::kIdle;
  DNS_SERVICE_REGISTER_REQUEST request_{};
};
}  // namespace

void PublishNearbyService(int port) {
  // A DNS callback can outlive the Flutter window. Windows also unregisters
  // process-owned services at exit.
  static auto* publisher = new Publisher();
  publisher->SetPort(port);
}
