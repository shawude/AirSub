// Run via test_update.ps1. All paths and child processes are test fixtures.
#include "../../windows/runner/portable_update.h"

#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>

namespace fs = std::filesystem;

namespace {
void Check(bool ok, const char* message) {
  if (!ok) throw std::runtime_error(message);
}

std::string Content(const fs::path& file) {
  std::ifstream stream(file, std::ios::binary);
  Check(stream.good(), "fixture file missing");
  return {std::istreambuf_iterator<char>(stream), std::istreambuf_iterator<char>()};
}
}  // namespace

int wmain(int argc, wchar_t** argv) {
  try {
    Check(argc == 6, "expected fixture digests");
    const auto dir = fs::current_path();
    const auto launcher = dir / L"同频 fixture.exe";
    Check(dir.filename().wstring().find(L"update-test-") == 0 &&
          fs::is_regular_file(launcher), "invalid test directory");
    // Redirect the Windows temp path only inside this child process.
    Check(SetEnvironmentVariableW(L"TMP", dir.c_str()) &&
          SetEnvironmentVariableW(L"TEMP", dir.c_str()), "temp redirect failed");
    SetEnvironmentVariableW(L"AIRSUB_PORTABLE_PATH", nullptr);
    SetEnvironmentVariableW(L"AIRSUB_PORTABLE_SHA256", nullptr);
    Check(!PortableUpdate::Available(), "unpacked app could self-update");
    SetEnvironmentVariableW(L"AIRSUB_PORTABLE_PATH", launcher.c_str());
    SetEnvironmentVariableW(L"AIRSUB_PORTABLE_SHA256", argv[1]);
    Check(PortableUpdate::Available(), "missing portable app");
    const auto downloads = dir / L"airsub-updates" /
                           L"airsub-1234567890abcdef1234567890abcdef";
    fs::create_directories(downloads);
    const auto supplied = [&](int version) {
      return dir / (std::to_wstring(version) + L".exe");
    };
    const auto package = [&](int version) {
      const auto file = downloads / (L"AirSub-v" + std::to_wstring(version) +
          L".0.0-windows-x64.exe");
      fs::copy_file(supplied(version), file);
      return file;
    };
    Check(PortableUpdate::IsReleaseUrl(L"https://github.com/shawude/AirSub/releases/latest") &&
          PortableUpdate::IsReleaseUrl(L"https://github.com/shawude/AirSub/releases/tag/v0.1.4") &&
          PortableUpdate::IsReleaseUrl(L"https://github.com/shawude/AirSub/releases/tag/0.1.4") &&
          !PortableUpdate::IsReleaseUrl(L"https://github.com/shawude/AirSub/releases/tag/v1.2.3/other") &&
          !PortableUpdate::IsReleaseUrl(L"https://github.com/shawude/AirSub/releases/tag/v1.") &&
          !PortableUpdate::IsReleaseUrl(L"https://github.com/other/AirSub/releases/latest"),
          "release URL allow-list failed");
    std::shared_ptr<PortableUpdate> plan;
    auto latest = package(2);
    Check(FAILED(PortableUpdate::Prepare(supplied(2), argv[2], &plan)),
          "accepted outside temp path");
    Check(FAILED(PortableUpdate::Prepare(package(1), argv[1], &plan)),
          "accepted same version");
    Check(FAILED(PortableUpdate::Prepare(latest, argv[1], &plan)), "wrong digest");
    Check(FAILED(PortableUpdate::Prepare(package(4), argv[4], &plan)),
          "ignored failing verification");
    Check(FAILED(PortableUpdate::Prepare(package(5), argv[5], &plan)),
          "accepted inconsistent architecture");
    const auto renamed = downloads / L"AirSub-v9.0.0-windows-x64.exe";
    fs::copy_file(latest, renamed);
    Check(FAILED(PortableUpdate::Prepare(renamed, argv[2], &plan)),
          "accepted inconsistent release version");
    const auto linked = dir / L"additional-link.exe";
    fs::create_hard_link(latest, linked);
    Check(FAILED(PortableUpdate::Prepare(latest, argv[2], &plan)), "accepted linked download");
    fs::remove(linked);
    Check(SUCCEEDED(PortableUpdate::Prepare(latest, argv[2], &plan)), "cannot stage");
    plan.reset();
    Check(Content(launcher) == Content(supplied(1)), "cancel changed launcher");
    Check(SUCCEEDED(PortableUpdate::Prepare(latest, argv[2], &plan)), "locking fixture failed");
    HANDLE lock = CreateFileW(launcher.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                              OPEN_EXISTING, 0, nullptr);
    Check(lock != INVALID_HANDLE_VALUE, "expected locked launcher");
    const bool replaced = plan->InstallAndRestart();
    CloseHandle(lock);
    Check(!replaced && Content(launcher) == Content(supplied(1)), "overwrote locked file");
    plan.reset();
    Check(SUCCEEDED(PortableUpdate::Prepare(latest, argv[2], &plan)), "restage failed");
    fs::copy_file(supplied(3), launcher, fs::copy_options::overwrite_existing);
    Check(!plan->InstallAndRestart() && Content(launcher) == Content(supplied(3)),
          "replaced changed launcher");
    plan.reset();
    fs::copy_file(supplied(1), launcher, fs::copy_options::overwrite_existing);
    Check(SUCCEEDED(PortableUpdate::Prepare(package(3), argv[3], &plan)),
          "staging rollback fixture failed");
    Check(!plan->InstallAndRestart() && Content(launcher) == Content(supplied(1)),
          "failed startup did not restore previous launcher");
    Check(SUCCEEDED(PortableUpdate::Prepare(latest, argv[2], &plan)), "final staging failed");
    fs::remove(latest);  // The downloaded original is no longer required.
    PortableUpdate::Schedule(std::move(plan));
    Check(PortableUpdate::RestartAfterClose() && Content(launcher) == Content(supplied(2)) &&
          fs::exists(dir / L"started-2"), "expected verified replacement to start");
    for (const auto& item : fs::directory_iterator(dir)) {
      Check(item.path().filename().wstring().find(L"AirSub-update-") != 0, "orphaned update file");
    }
    std::cout << "Portable update and rollback checks passed." << std::endl;
    return 0;
  } catch (const std::exception& error) {
    std::cerr << error.what() << std::endl;
    return 1;
  }
}
