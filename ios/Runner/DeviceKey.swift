import CryptoKit
import Foundation
import Security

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
