#ifndef RUNNER_KEY_PROTECTION_H_
#define RUNNER_KEY_PROTECTION_H_

#include <cstdint>
#include <vector>

// Protect only AirSub's fixed-size local storage key for the signed-in user.
bool ProtectDataKey(const std::vector<uint8_t>& input, bool wrap,
                    std::vector<uint8_t>* output);

#endif  // RUNNER_KEY_PROTECTION_H_
