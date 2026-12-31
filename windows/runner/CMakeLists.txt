cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "window_chrome.cpp"
  "desktop_bridge.cpp"
  "file_exchange.cpp"
  "media_window.cpp"
  "shell_task.cpp"
  "portable_update.cpp"
  "firewall_status.cpp"
  "desktop_environment.cpp"
  "standby_launcher.cpp"
  "key_protection.cpp"
  "system_notices.cpp"
  "video_bridge.cpp"
  "lan_interfaces.cpp"
  "nearby_service.cpp"
  "flutter_window.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")
target_compile_options(${BINARY_NAME} PRIVATE "$<$<COMPILE_LANGUAGE:CXX>:/utf-8>")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
# C++/WinRT reports shell failures as exceptions in this isolated unit.
set_source_files_properties("system_notices.cpp" "shell_task.cpp" PROPERTIES
  COMPILE_OPTIONS "/std:c++20;/U_HAS_EXCEPTIONS")
target_link_libraries(${BINARY_NAME} PRIVATE windowsapp runtimeobject advapi32 shlwapi)
target_link_libraries(${BINARY_NAME} PRIVATE bcrypt version windowscodecs)
target_link_libraries(${BINARY_NAME} PRIVATE crypt32 dwmapi gdi32 shell32 ole32 uuid comctl32 iphlpapi ws2_32 dnsapi)
target_link_libraries(${BINARY_NAME} PRIVATE d3d11 dxgi mfplat mfuuid oleaut32 delayimp)
# Windows N without the Media Feature Pack must still be able to run chat.
target_link_options(${BINARY_NAME} PRIVATE "/DELAYLOAD:mfplat.dll")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Keep a tray-only Dart AOT image beside the UI. It uses the same encrypted
# store, network stack, system notification and adapter implementations.
add_library(airsub_tray SHARED
  "standby_native.cpp"
  "desktop_environment.cpp"
  "key_protection.cpp"
  "lan_interfaces.cpp"
  "nearby_service.cpp"
  "system_notices.cpp"
)
set_target_properties(airsub_tray PROPERTIES
  ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/import")
apply_standard_settings(airsub_tray)
target_compile_definitions(airsub_tray PRIVATE NOMINMAX)
target_compile_options(airsub_tray PRIVATE "$<$<COMPILE_LANGUAGE:CXX>:/utf-8>")
target_link_libraries(airsub_tray PRIVATE windowsapp runtimeobject advapi32 shlwapi
  crypt32 shell32 ole32 uuid iphlpapi ws2_32 dnsapi)
include("${FLUTTER_MANAGED_DIR}/ephemeral/generated_config.cmake")
# The standalone Dart runtime must match the runner and its FFI library.
# Reject a mismatched generator instead of shipping an emulated tray process.
string(TOLOWER "${CMAKE_VS_PLATFORM_NAME}" AIRSUB_ARCH)
if(NOT AIRSUB_ARCH MATCHES "^(x64|arm64)$")
  message(FATAL_ERROR "Unsupported Windows build platform: ${CMAKE_VS_PLATFORM_NAME}")
endif()
if(DEFINED FLUTTER_TARGET_PLATFORM AND
    NOT FLUTTER_TARGET_PLATFORM STREQUAL "windows-${AIRSUB_ARCH}")
  message(FATAL_ERROR "Flutter ${FLUTTER_TARGET_PLATFORM} does not match the ${AIRSUB_ARCH} runner")
endif()

file(GLOB_RECURSE TRAY_DART_SOURCES CONFIGURE_DEPENDS
  "${PROJECT_DIR}/lib/src/*.dart" "${PROJECT_DIR}/lib/standby.dart")
add_custom_command(
  OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/airsub_tray.exe"
  COMMAND "${FLUTTER_ROOT}/bin/cache/dart-sdk/bin/dart.exe" compile exe
    "--target-arch=${AIRSUB_ARCH}" "${PROJECT_DIR}/lib/standby.dart"
    -o "${CMAKE_CURRENT_BINARY_DIR}/airsub_tray.exe"
  DEPENDS ${TRAY_DART_SOURCES} "${PROJECT_DIR}/pubspec.lock"
  WORKING_DIRECTORY "${PROJECT_DIR}"
  VERBATIM
)
add_custom_target(tray_aot DEPENDS "${CMAKE_CURRENT_BINARY_DIR}/airsub_tray.exe")
add_dependencies(${BINARY_NAME} airsub_tray tray_aot)
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/airsub_tray.exe"
  DESTINATION "$<TARGET_FILE_DIR:${BINARY_NAME}>" COMPONENT Runtime)

# Built only on request. Test binaries never enter the shipping Release tree.
add_executable(airsub_network_check EXCLUDE_FROM_ALL
  "../../tool/windows/network_check.cpp"
  "lan_interfaces.cpp"
)
set_target_properties(airsub_network_check PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/checks")
apply_standard_settings(airsub_network_check)
target_compile_definitions(airsub_network_check PRIVATE NOMINMAX)
target_compile_options(airsub_network_check PRIVATE /utf-8)
target_link_libraries(airsub_network_check PRIVATE iphlpapi ws2_32)

# Optional local regression test on an isolated desktop.
add_executable(airsub_shell_check EXCLUDE_FROM_ALL
  "../../tool/windows/shell_check.cpp"
  "file_exchange.cpp"
  "shell_task.cpp"
  "portable_update.cpp"
  "firewall_status.cpp"
)
set_target_properties(airsub_shell_check PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/checks")
apply_standard_settings(airsub_shell_check)
target_compile_definitions(airsub_shell_check PRIVATE NOMINMAX)
target_compile_options(airsub_shell_check PRIVATE /utf-8 /U_HAS_EXCEPTIONS)
target_link_libraries(airsub_shell_check PRIVATE user32 gdi32 shell32 ole32 oleaut32 uuid bcrypt version windowscodecs)
