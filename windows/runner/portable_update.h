#ifndef RUNNER_PORTABLE_UPDATE_H_
#define RUNNER_PORTABLE_UPDATE_H_

#include <windows.h>

#include <memory>
#include <string>

// The running Flutter client lives in the runtime cache. The only update
// target is the portable package which created that client.
class PortableUpdate {
 public:
  static bool Available();
  static bool IsReleaseUrl(const std::wstring& url);
  static HRESULT Prepare(const std::wstring& download, const std::wstring& sha256,
                         std::shared_ptr<PortableUpdate>* result);
  ~PortableUpdate();
  PortableUpdate(const PortableUpdate&) = delete;
  PortableUpdate& operator=(const PortableUpdate&) = delete;

  // The platform thread schedules a restart only after Dart's clean shutdown.
  static void Schedule(std::shared_ptr<PortableUpdate> update);
  static bool RestartAfterClose();
  bool InstallAndRestart();

 private:
  PortableUpdate() = default;
  std::wstring target_, old_hash_, staged_, new_hash_;
};

#endif  // RUNNER_PORTABLE_UPDATE_H_
