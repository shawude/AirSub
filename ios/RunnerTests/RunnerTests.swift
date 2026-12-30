import Foundation
import Security
import Testing

@testable import Runner

struct RunnerTests {
  @Test func keychainRoundTrip() throws {
    let service = "dev.airsub.tests." + UUID().uuidString
    defer {
      SecItemDelete([
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
      ] as CFDictionary)
    }
    let original = Data((0..<32).map { UInt8($0) })
    let wrapped = try DeviceKey(service: service).protect(original)
    #expect(wrapped.count == 60)
    #expect(try DeviceKey(service: service).unprotect(wrapped) == original)
  }

  @Test func stagedMediaNamesFollowTheActualRepresentation() {
    let source = URL(fileURLWithPath: "/tmp/picker-1.jpeg")
    #expect(AttachmentPicker.fileName(source, suggested: "旅途.heic") == "旅途.jpeg")
    #expect(AttachmentPicker.fileName(source, suggested: "../照片") == "照片.jpeg")
    #expect(AttachmentPicker.fileName(source, suggested: nil) == "picker-1.jpeg")
  }

  @Test func privatePlaybackIsNeverAnExport() throws {
    let store = try AirSubStore()
    let folder = try AirSubStore.privateDirectory(
      store.home.appendingPathComponent("burn", isDirectory: true))
    let file = folder.appendingPathComponent(UUID().uuidString + ".mp4")
    try Data([1]).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(try store.file(file.path, playback: true).lastPathComponent == file.lastPathComponent)
    #expect(throws: AirSubStore.Failure.self) { try store.file(file.path) }
    #expect(throws: AirSubStore.Failure.self) { try store.file(file.path, staging: true) }
    #expect(try store.home.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
  }
}
