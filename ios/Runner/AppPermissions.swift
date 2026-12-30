import AVFoundation
import Darwin
import Foundation
import UserNotifications

enum AppPermissions {
  // Reading settings must never start capture, request access or touch the LAN.
  static func read(_ completion: @escaping ([String: Bool]) -> Void) {
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      let state = Self.values(
        camera: AVCaptureDevice.authorizationStatus(for: .video),
        cameraAvailable: AVCaptureDevice.default(for: .video) != nil,
        notifications: settings.authorizationStatus)
      DispatchQueue.main.async { completion(state) }
    }
  }

  static func values(camera: AVAuthorizationStatus, cameraAvailable: Bool,
                     notifications: UNAuthorizationStatus) -> [String: Bool] {
    // iOS does not expose a general local network permission status.
    [
      "camera": camera == .authorized,
      "cameraAvailable": cameraAvailable,
      "cameraDenied": camera == .denied || camera == .restricted,
      "notifications": notifications == .authorized || notifications == .provisional ||
        notifications == .ephemeral,
      "notificationsDenied": notifications == .denied,
    ]
  }

  static func requestCamera(_ completion: @escaping (Bool) -> Void) {
    Task { @MainActor in
      let status = AVCaptureDevice.authorizationStatus(for: .video)
      let granted: Bool
      if status == .notDetermined {
        granted = await AVCaptureDevice.requestAccess(for: .video)
      } else {
        granted = status == .authorized
      }
      completion(granted)
    }
  }
}

/// Apple's TN3179 describes a best-effort local network privacy prompt.
/// UDP connect checks the local route without transmitting a datagram.
/// A true result only means we attempted the check, even when connect fails.
enum LocalNetworkPrompt {
  static func attempt() -> Bool {
    #if targetEnvironment(simulator)
    // The simulator does not implement local network privacy.
    return false
    #else
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let head = list else { return false }
    defer { freeifaddrs(head) }

    var attempted = false
    var current = list
    while let entry = current?.pointee {
      current = entry.ifa_next
      guard let raw = entry.ifa_addr, Int32(raw.pointee.sa_family) == AF_INET6,
            Int(raw.pointee.sa_len) >= MemoryLayout<sockaddr_in6>.size else { continue }
      var local = UnsafeRawPointer(raw).load(as: sockaddr_in6.self)
      if local.sin6_scope_id == 0, let name = entry.ifa_name {
        local.sin6_scope_id = if_nametoindex(name)
      }
      guard let address = destination(local, flags: entry.ifa_flags) else { continue }
      let fd = Darwin.socket(AF_INET6, SOCK_DGRAM, 0)
      guard fd >= 0 else { continue }
      defer { _ = Darwin.close(fd) }
      withUnsafePointer(to: address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { endpoint in
          _ = Darwin.connect(fd, endpoint, socklen_t(MemoryLayout<sockaddr_in6>.size))
        }
      }
      attempted = true
    }
    return attempted
    #endif
  }

  static func destination(_ local: sockaddr_in6, flags: UInt32) -> sockaddr_in6? {
    let required = UInt32(IFF_UP | IFF_BROADCAST)
    guard flags & required == required, flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
          local.sin6_scope_id != 0 else { return nil }
    let linkLocal = withUnsafeBytes(of: local.sin6_addr) { bytes in
      bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80
    }
    guard linkLocal else { return nil }

    var target = local
    target.sin6_port = UInt16(9).bigEndian
    withUnsafeMutableBytes(of: &target.sin6_addr) { bytes in
      for index in 8..<16 { bytes[index] = UInt8.random(in: 0...255) }
    }
    return target
  }
}
