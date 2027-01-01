import Foundation

/// Files never appear in the public Documents directory. Only explicit
/// exports leave this container. Backups cannot restore a device-only key.
struct AirSubStore: Sendable {
  enum Failure: Error { case unavailable, invalidPath }

  let home: URL
  let inbox: URL
  let picks: URL

  init(manager: FileManager = .default) throws {
    let support = try manager.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    try self.init(support: support, temporary: manager.temporaryDirectory)
  }

  init(support: URL, temporary: URL) throws {
    home = try Self.privateDirectory(support.appendingPathComponent("AirSub", isDirectory: true))
    inbox = try Self.privateDirectory(home.appendingPathComponent("inbox", isDirectory: true))
    picks = try Self.privateDirectory(
      temporary.appendingPathComponent("airsub-picks", isDirectory: true))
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

  // A draft can be played in the app. It cannot be exported or opened by
  // another app until it becomes a normal attachment.
  func videoFile(_ path: String) throws -> URL {
    let url = try file(path, staging: true, playback: true)
    let base = picks.standardizedFileURL.resolvingSymlinksInPath()
    if url.path.hasPrefix(base.path + "/") {
      let folder = url.deletingLastPathComponent()
      guard folder.deletingLastPathComponent().path == base.path,
            UUID(uuidString: folder.lastPathComponent) != nil,
            ["mp4", "mov", "m4v", "webm", "mkv", "avi", "wmv", "3gp", "mpeg",
             "mpg", "m2ts", "flv"].contains(url.pathExtension.lowercased())
      else { throw Failure.invalidPath }
    }
    return url
  }

  func stage(_ source: URL, suggested: String?) throws -> URL {
    let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true else {
      throw AirSubStore.Failure.invalidPath
    }
    let dir = try AirSubStore.privateDirectory(
      picks.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true))
    do {
      let name = Self.fileName(source, suggested: suggested)
      let target = dir.appendingPathComponent(name, isDirectory: false)
      try FileManager.default.copyItem(at: source, to: target)
      try FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: target.path)
      return target
    } catch {
      try? FileManager.default.removeItem(at: dir)
      throw error
    }
  }

  static func fileName(_ source: URL, suggested: String?) -> String {
    let original = source.lastPathComponent
    guard let suggested, !suggested.isEmpty else { return original }
    let name = (suggested as NSString).lastPathComponent
    let ext = source.pathExtension
    var stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
    stem = stem.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters))
      .joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !stem.isEmpty, stem != ".", stem != "..", stem.utf8.count <= 200 else { return original }
    return ext.isEmpty ? stem : stem + "." + ext
  }

  func cleanup(_ urls: [URL]) {
    for url in urls {
      let folder = url.deletingLastPathComponent()
      if folder.deletingLastPathComponent().path == picks.path,
         UUID(uuidString: folder.lastPathComponent) != nil {
        try? FileManager.default.removeItem(at: folder)
      }
    }
  }
}
