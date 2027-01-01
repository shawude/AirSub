import AVFoundation
import CoreImage
import Darwin
import Foundation
import Security
import Testing
import UserNotifications

@testable import Runner

struct RunnerTests {
  @MainActor @Test func chatQrReadsOnlyOrdinaryAttachments() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try AirSubStore(support: root, temporary: root)
    let expected = "https://example.org/airsub-preview"
    let filter = try #require(CIFilter(name: "CIQRCodeGenerator"))
    filter.setValue(Data(expected.utf8), forKey: "inputMessage")
    let qr = try #require(filter.outputImage)
    let padded = qr.composited(over: CIImage(color: .white)
      .cropped(to: qr.extent.insetBy(dx: -6, dy: -6)))
    let enlarged = padded.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
    let context = CIContext(options: [.useSoftwareRenderer: true])
    let png = try #require(context.pngRepresentation(
      of: enlarged, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()))
    let file = store.inbox.appendingPathComponent("qr.png")
    try png.write(to: file)
    let picker = AttachmentPicker(store: store)
    let value: String? = await withCheckedContinuation { result in
      picker.readChatQr(file.path) { text in result.resume(returning: text as? String) }
    }
    #expect(value == expected)
    let privateFile = store.home.appendingPathComponent("private.png")
    try png.write(to: privateFile)
    let hidden: String? = await withCheckedContinuation { result in
      picker.readChatQr(privateFile.path) { text in result.resume(returning: text as? String) }
    }
    #expect(hidden == nil)
    #expect(Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") != nil)
    #expect(Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") == nil)
  }

  @MainActor @Test func updateOpensOnlyAirSubReleases() {
    let base = "https://github.com/shawude/AirSub/releases/"
    for target in ["latest", "tag/v0.1.4", "tag/1.2.3"] {
      #expect(AirSubHost.releaseURL(base + target)?.absoluteString == base + target)
    }
    for target in [base + "latest?ref=elsewhere", base + "tag/../other",
                   "https://example.com/shawude/AirSub/releases/latest",
                   "file:///tmp/update", base + "tag/v1.2.3\n"] {
      #expect(AirSubHost.releaseURL(target) == nil)
    }
  }
  @MainActor @Test func nearbyServiceRoutesOnlyUseValidIPv4Addresses() {
    // Flutter adds its Dart VM service to the simulator's Debug Info.plist.
    let types = Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String] ?? []
    #expect(types.contains(String(NearbyServices.type.dropLast())))
    var v4 = sockaddr_in()
    v4.sin_family = sa_family_t(AF_INET)
    v4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    _ = inet_pton(AF_INET, "192.0.2.41", &v4.sin_addr)
    let route = withUnsafeBytes(of: v4) { Data($0) }
    #expect(NearbyServices.ipv4(route) == "192.0.2.41")
    #expect(NearbyServices.ipv4(Data([1, 2])) == nil)
    var v6 = sockaddr_in6()
    v6.sin6_family = sa_family_t(AF_INET6)
    let ipv6 = withUnsafeBytes(of: v6) { Data($0) }
    #expect(NearbyServices.ipv4(ipv6) == nil)
    let directory = NearbyServices()
    #expect(directory.snapshot(port: 0) == [])
    #expect(directory.snapshot(port: -1) == nil)
  }

  @Test func permissionSnapshotIsReadOnlyAndRepliesOnMain() async {
    let camera = AVCaptureDevice.authorizationStatus(for: .video)
    let notices = await UNUserNotificationCenter.current().notificationSettings()
    let result: [String: Bool] = await withCheckedContinuation { continuation in
      AppPermissions.read { values in
        #expect(Thread.isMainThread)
        continuation.resume(returning: values)
      }
    }
    #expect(result == AppPermissions.values(
      camera: camera, cameraAvailable: AVCaptureDevice.default(for: .video) != nil,
      notifications: notices.authorizationStatus))
    #expect(result["network"] == nil)
    #expect(AVCaptureDevice.authorizationStatus(for: .video) == camera)
    let after = await UNUserNotificationCenter.current().notificationSettings()
    #expect(after.authorizationStatus == notices.authorizationStatus)
  }

  @Test func permissionFlagsDistinguishUndecidedDeniedAndAllowed() {
    let fresh = AppPermissions.values(camera: .notDetermined, cameraAvailable: false,
                                      notifications: .notDetermined)
    #expect(fresh == [
      "camera": false, "cameraAvailable": false, "cameraDenied": false,
      "notifications": false, "notificationsDenied": false,
    ])
    for camera in [AVAuthorizationStatus.denied, .restricted] {
      let blocked = AppPermissions.values(camera: camera, cameraAvailable: true,
                                         notifications: .denied)
      #expect(blocked["camera"] == false && blocked["cameraDenied"] == true)
      #expect(blocked["notifications"] == false && blocked["notificationsDenied"] == true)
    }
    for status in [UNAuthorizationStatus.authorized, .provisional, .ephemeral] {
      let allowed = AppPermissions.values(camera: .authorized, cameraAvailable: true,
                                         notifications: status)
      #expect(allowed["camera"] == true && allowed["cameraDenied"] == false)
      #expect(allowed["notifications"] == true && allowed["notificationsDenied"] == false)
    }
  }

  @Test func networkPromptUsesOnlyScopedLocalInterfaces() throws {
    let flags = UInt32(IFF_UP | IFF_BROADCAST)
    var local = sockaddr_in6()
    local.sin6_family = UInt8(AF_INET6)
    local.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    local.sin6_scope_id = 3
    _ = inet_pton(AF_INET6, "fe80::1234", &local.sin6_addr)
    let target = try #require(LocalNetworkPrompt.destination(local, flags: flags))
    #expect(target.sin6_scope_id == 3)
    #expect(target.sin6_port == UInt16(9).bigEndian)
    let localPrefix = withUnsafeBytes(of: local.sin6_addr) { Array($0.prefix(8)) }
    let targetPrefix = withUnsafeBytes(of: target.sin6_addr) { Array($0.prefix(8)) }
    #expect(targetPrefix == localPrefix)

    for invalid in [UInt32(IFF_UP), UInt32(IFF_BROADCAST),
                    flags | UInt32(IFF_LOOPBACK), flags | UInt32(IFF_POINTOPOINT)] {
      #expect(LocalNetworkPrompt.destination(local, flags: invalid) == nil)
    }
    local.sin6_scope_id = 0
    #expect(LocalNetworkPrompt.destination(local, flags: flags) == nil)
    local.sin6_scope_id = 3
    _ = inet_pton(AF_INET6, "2001:db8::1234", &local.sin6_addr)
    #expect(LocalNetworkPrompt.destination(local, flags: flags) == nil)
    #if targetEnvironment(simulator)
    #expect(!LocalNetworkPrompt.attempt())
    #endif
  }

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

  @Test func diagnosticZipCopySurvivesSourceCleanup() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? manager.removeItem(at: root) }
    let store = try AirSubStore(support: root, temporary: root)
    // Match SystemLog.export's temporary layout, including the nested directory.
    let scratch = store.home.appendingPathComponent("outbox", isDirectory: true)
      .appendingPathComponent("diagnostic-fixture", isDirectory: true)
    try manager.createDirectory(at: scratch, withIntermediateDirectories: true)
    let name = "AirSub-log-20261231T235956Z.zip"
    let archive = scratch.appendingPathComponent(name)
    // Valid empty ZIP. Dart tests cover the contents of a populated archive.
    let bytes = Data([0x50, 0x4b, 0x05, 0x06]) + Data(repeating: 0, count: 18)
    try bytes.write(to: archive)
    let source = try store.file(archive.path)
    #expect(source.lastPathComponent == name)
    #expect(manager.isReadableFile(atPath: source.path))
    #expect(throws: AirSubStore.Failure.self) { try store.file(scratch.path) }
    // Picker import cleanup must leave the ZIP available until the export completes.
    store.cleanup([source])
    let saved = root.appendingPathComponent("诊断 副本.zip")
    try manager.copyItem(at: source, to: saved)
    try manager.removeItem(at: scratch)
    #expect(!manager.fileExists(atPath: archive.path))
    #expect(try Data(contentsOf: saved) == bytes)
    #expect(throws: AirSubStore.Failure.self) { try store.file(saved.path) }
  }

  @Test func rawLogsAndOutboxLookalikesAreNotExportSources() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? manager.removeItem(at: root) }
    let store = try AirSubStore(support: root, temporary: root)
    let diagnostics = store.home.appendingPathComponent("diagnostics", isDirectory: true)
    let sibling = store.home.appendingPathComponent("outbox-backup", isDirectory: true)
    try manager.createDirectory(at: diagnostics, withIntermediateDirectories: true)
    try manager.createDirectory(at: sibling, withIntermediateDirectories: true)
    let raw = diagnostics.appendingPathComponent("events-2026-12-31.log")
    let other = sibling.appendingPathComponent("AirSub-log-20261231T235956Z.zip")
    try Data("fixture".utf8).write(to: raw)
    try manager.copyItem(at: raw, to: other)
    for path in [raw.path, other.path, "outbox/diagnostic-fixture/report.zip"] {
      #expect(throws: AirSubStore.Failure.self) { try store.file(path) }
    }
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
    #expect(throws: AirSubStore.Failure.self) { try store.videoFile(staged.path) }
    let video = try store.stage(file, suggested: "clip.mp4")
    #expect(try store.videoFile(video.path).lastPathComponent == "clip.mp4")
    #expect(throws: AirSubStore.Failure.self) { try store.file(video.path) }
    let loose = store.picks.appendingPathComponent("loose.mp4")
    try Data([3]).write(to: loose)
    #expect(throws: AirSubStore.Failure.self) { try store.videoFile(loose.path) }
    store.cleanup([video])
    store.cleanup([staged, regular])
    #expect(!FileManager.default.fileExists(atPath: staged.path))
    #expect(FileManager.default.fileExists(atPath: regular.path))
    let metadata = store.home.appendingPathComponent("history.vault")
    try Data([4]).write(to: metadata)
    #expect(throws: AirSubStore.Failure.self) { try store.file(metadata.path, playback: true) }
    #expect(try store.home.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
  }
}
