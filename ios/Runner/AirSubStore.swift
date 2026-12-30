import CryptoKit
import Foundation
import Security

/// Files never appear in the public Documents directory. Only explicit
/// exports leave this container. Backups cannot restore a device-only key.
struct AirSubStore {
  enum Failure: Error { case unavailable, invalidPath }

  let home: URL
  let inbox: URL
  let picks: URL

  init(manager: FileManager = .default) throws {
    let support = try manager.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    home = try Self.privateDirectory(support.appendingPathComponent("AirSub", isDirectory: true))
    inbox = try Self.privateDirectory(home.appendingPathComponent("inbox", isDirectory: true))
    picks = try Self.privateDirectory(
      manager.temporaryDirectory.appendingPathComponent("airsub-picks", isDirectory: true))
  }

  static func privateDirectory(_ url: URL) throws -> URL {
    var directory = url
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
    return directory
  }

  /// Limit preview and export to files owned by this client. Private playback
  /// additionally permits a temporary decoded video, never a library/key file.
  func file(_ path: String, staging: Bool = false, playback: Bool = false) throws -> URL {
    guard path.hasPrefix("/") else { throw Failure.invalidPath }
    let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
    var allowed = [inbox, home.appendingPathComponent("outbox", isDirectory: true)]
    if staging { allowed.append(picks) }
    if playback { allowed.append(home.appendingPathComponent("burn", isDirectory: true)) }
    guard allowed.contains(where: {
      file.path.hasPrefix($0.standardizedFileURL.resolvingSymlinksInPath().path + "/")
    }), try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
    else { throw Failure.invalidPath }
    return file
  }
}

/// A random wrapping key stays in the current signing identity's Keychain
/// access group. A missing key on read never becomes a new, unrelated key.
struct DeviceKey {
  private let service: String
  private static let context = Data("dev.airsub.storage.wrap.v1".utf8)

  init(service: String = (Bundle.main.bundleIdentifier ?? "dev.airsub.airsub") + ".storage") {
    self.service = service
  }

  private func wrappingKey(create: Bool) throws -> SymmetricKey {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: "vault.v1",
      kSecAttrSynchronizable as String: false,
    ]
    var lookup = query
    lookup[kSecReturnData as String] = true
    lookup[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(lookup as CFDictionary, &item)
    if status == errSecSuccess, let bytes = item as? Data, bytes.count == 32 {
      return SymmetricKey(data: bytes)
    }
    guard status == errSecItemNotFound && create else { throw AirSubStore.Failure.unavailable }
    let key = SymmetricKey(size: .bits256)
    var insert = query
    insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    insert[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
    let result = SecItemAdd(insert as CFDictionary, nil)
    if result == errSecDuplicateItem { return try wrappingKey(create: false) }
    guard result == errSecSuccess else { throw AirSubStore.Failure.unavailable }
    return key
  }

  func protect(_ input: Data) throws -> Data {
    guard input.count == 32 else { throw AirSubStore.Failure.unavailable }
    let box = try AES.GCM.seal(input, using: wrappingKey(create: true), authenticating: Self.context)
    guard let combined = box.combined else { throw AirSubStore.Failure.unavailable }
    return combined
  }

  func unprotect(_ input: Data) throws -> Data {
    guard input.count == 12 + 32 + 16 else { throw AirSubStore.Failure.unavailable }
    let box = try AES.GCM.SealedBox(combined: input)
    let plain = try AES.GCM.open(box, using: wrappingKey(create: false), authenticating: Self.context)
    guard plain.count == 32 else { throw AirSubStore.Failure.unavailable }
    return plain
  }
}
