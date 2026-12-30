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
    #expect(AirSubStore.fileName(source, suggested: "旅途.heic") == "旅途.jpeg")
    #expect(AirSubStore.fileName(source, suggested: "../照片") == "照片.jpeg")
    #expect(AirSubStore.fileName(source, suggested: nil) == "picker-1.jpeg")
  }

  @Test func privatePlaybackIsNeverAnExport() throws {
    // The host app sweeps its own stale private files during startup. A
    // separate container keeps this test independent of that async work.
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try AirSubStore(support: root, temporary: root)
    let folder = try AirSubStore.privateDirectory(
      store.home.appendingPathComponent("burn", isDirectory: true))
    let file = folder.appendingPathComponent(UUID().uuidString + ".mp4")
    try Data([1]).write(to: file)
    #expect(try store.file(file.path, playback: true).lastPathComponent == file.lastPathComponent)
    #expect(throws: AirSubStore.Failure.self) { try store.file(file.path) }
    #expect(throws: AirSubStore.Failure.self) { try store.file(file.path, staging: true) }
    let regular = store.inbox.appendingPathComponent("message.txt")
    try Data([2]).write(to: regular)
    #expect(try store.file(regular.path).lastPathComponent == regular.lastPathComponent)
    let staged = try store.stage(regular, suggested: "queued.txt")
    #expect(staged.lastPathComponent == "queued.txt")
    #expect(try store.file(staged.path, staging: true).lastPathComponent == staged.lastPathComponent)
    #expect(throws: AirSubStore.Failure.self) { try store.file(staged.path) }
    store.cleanup([staged, regular])
    #expect(!FileManager.default.fileExists(atPath: staged.path))
    #expect(FileManager.default.fileExists(atPath: regular.path))
    let metadata = store.home.appendingPathComponent("history.vault")
    try Data([4]).write(to: metadata)
    #expect(throws: AirSubStore.Failure.self) { try store.file(metadata.path, playback: true) }
    #expect(try store.home.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
  }
}
