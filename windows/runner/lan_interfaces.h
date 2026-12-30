#ifndef RUNNER_LAN_INTERFACES_H_
#define RUNNER_LAN_INTERFACES_H_

#include <cstdint>
#include <string>
#include <vector>

struct LanAddress {
  std::string ip;
  uint8_t prefix;
};

// The first address is preferred. Empty means there is no usable IPv4 LAN.
std::vector<LanAddress> LanInterfaces();

#endif  // RUNNER_LAN_INTERFACES_H_
