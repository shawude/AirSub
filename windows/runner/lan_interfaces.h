#ifndef RUNNER_LAN_INTERFACES_H_
#define RUNNER_LAN_INTERFACES_H_

#include <flutter/encodable_value.h>

// The first address is preferred. Empty means there is no usable IPv4 LAN.
flutter::EncodableList LanInterfaces();

#endif  // RUNNER_LAN_INTERFACES_H_
