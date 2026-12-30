#ifndef RUNNER_FIREWALL_STATUS_H_
#define RUNNER_FIREWALL_STATUS_H_

// Must be called in a COM apartment on a worker. A rule match is diagnostic
// context, not a claim that packets can or cannot reach the application.
const char* ReadApplicationFirewallStatus();

#endif  // RUNNER_FIREWALL_STATUS_H_
