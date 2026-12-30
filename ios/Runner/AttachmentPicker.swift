import Flutter
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import UIKit

/// An import is always a private staging copy. The Dart composer owns it once
/// staged and moves or discards it when the user sends or removes the item.
final class AttachmentPicker: NSObject, UIDocumentPickerDelegate, PHPickerViewControllerDelegate,
                              UIAdaptivePresentationControllerDelegate, QLPreviewControllerDataSource,
                              UIDropInteractionDelegate {
  private let store: AirSubStore
  private var reply: FlutterResult?
  private var exporting = false
  private var preview: URL?
  private weak var dropView: UIView?
  var didDrop: (([String]) -> Void)?
  var dropFailed: (() -> Void)?

  init(store: AirSubStore) {
    self.store = store
    super.init()
  }

  func attach(to controller: UIViewController?) {
    guard let view = controller?.viewIfLoaded, view !== dropView else { return }
    view.addInteraction(UIDropInteraction(delegate: self))
    dropView = view
  }

  private func begin(_ result: @escaping FlutterResult, from presenter: UIViewController?) -> UIViewController? {
    guard reply == nil, let presenter, presenter is FlutterViewController,
          !presenter.isBeingDismissed, presenter.viewIfLoaded?.window != nil else {
      result(FlutterError(code: "busy", message: "请先完成当前操作", details: nil))
      return nil
    }
    exporting = false
    reply = result
    return presenter
  }

  private func finish(_ value: Any?) {
    let result = reply
    reply = nil
    exporting = false
    result?(value)
  }

  func pick(from presenter: UIViewController?, avatar: Bool, media: Bool, result: @escaping FlutterResult) {
    guard let presenter = begin(result, from: presenter) else { return }
    let controller: UIViewController
    if avatar || media {
      var config = PHPickerConfiguration()
      config.selectionLimit = avatar ? 1 : 0
      config.filter = avatar ? .images : .any(of: [.images, .videos])
      config.selection = .ordered
      config.preferredAssetRepresentationMode = .compatible
      let photos = PHPickerViewController(configuration: config)
      photos.delegate = self
      controller = photos
    } else {
      let files = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)
      files.allowsMultipleSelection = true
      files.delegate = self
      controller = files
    }
    presenter.present(controller, animated: true)
    controller.presentationController?.delegate = self
  }

  func exportFile(_ path: String, from presenter: UIViewController?, result: @escaping FlutterResult) {
    guard let presenter = begin(result, from: presenter) else { return }
    do {
      let file = try store.file(path)
      exporting = true
      let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
      picker.delegate = self
      presenter.present(picker, animated: true)
      picker.presentationController?.delegate = self
    } catch {
      finish(FlutterError(code: "file", message: "找不到可导出的文件", details: nil))
    }
  }

  func open(_ path: String, from presenter: UIViewController?, result: @escaping FlutterResult) {
    guard let presenter, presenter is FlutterViewController, reply == nil,
          let file = try? store.file(path),
          QLPreviewController.canPreview(file as NSURL) else { result(false); return }
    preview = file
    let viewer = QLPreviewController()
    viewer.dataSource = self
    presenter.present(viewer, animated: true) { result(true) }
  }

  func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
    preview == nil ? 0 : 1
  }

  func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
    // The data source is installed only after a successful file check.
    return preview! as NSURL
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    if exporting { finish(false) } else { finish([String]()) }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    if exporting { finish(false) } else { finish([String]()) }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    controller.presentationController?.delegate = nil
    if exporting { finish(!urls.isEmpty); return }
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      var staged: [URL] = []
      do {
        for url in urls { staged.append(try copyDocument(url)) }
        let paths = staged.map(\.path)
        DispatchQueue.main.async { self.finish(paths) }
      } catch {
        cleanup(staged)
        DispatchQueue.main.async { self.finish(self.importError()) }
      }
    }
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.presentationController?.delegate = nil
    picker.dismiss(animated: true) { [self] in
      importProviders(results.map(\.itemProvider)) { files in
        if let files { self.finish(files) } else { self.finish(self.importError()) }
      }
    }
  }

  private func importError() -> FlutterError {
    FlutterError(code: "import", message: "无法读取所选内容，请检查可用空间或先下载原件", details: nil)
  }

  private func copyDocument(_ url: URL) throws -> URL {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let coordinator = NSFileCoordinator()
    var error: NSError?
    var target: URL?
    coordinator.coordinate(readingItemAt: url, options: [], error: &error) { source in
      target = try? stage(source, suggested: nil)
    }
    if let error {
      if let target { cleanup([target]) }
      throw error
    }
    guard let target else { throw AirSubStore.Failure.invalidPath }
    return target
  }

  private func stage(_ source: URL, suggested: String?) throws -> URL {
    let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true else {
      throw AirSubStore.Failure.invalidPath
    }
    let dir = try AirSubStore.privateDirectory(
      store.picks.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true))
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

  private func cleanup(_ urls: [URL]) {
    for url in urls {
      let folder = url.deletingLastPathComponent()
      if folder.deletingLastPathComponent().path == store.picks.path,
         UUID(uuidString: folder.lastPathComponent) != nil {
        try? FileManager.default.removeItem(at: folder)
      }
    }
  }

  // The temporary provider URL is valid only for the duration of its callback.
  // Copy one item at a time to preserve order and bound memory on large videos.
  private func importProviders(_ providers: [NSItemProvider], completion: @escaping ([String]?) -> Void) {
    var staged: [URL] = []
    func next(_ index: Int) {
      guard index < providers.count else { completion(staged.map(\.path)); return }
      let provider = providers[index]
      let formats = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
      guard let type = formats.first(where: { $0.conforms(to: .movie) || $0.conforms(to: .image) })
          ?? formats.first(where: { $0.conforms(to: .data) }) else {
        cleanup(staged)
        completion(nil)
        return
      }
      let name = provider.suggestedName
      provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { [self] url, _ in
        let copy = url.flatMap { try? stage($0, suggested: name) }
        DispatchQueue.main.async {
          guard let copy else {
            self.cleanup(staged)
            completion(nil)
            return
          }
          staged.append(copy)
          next(index + 1)
        }
      }
    }
    next(0)
  }

  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    reply == nil && session.localDragSession == nil &&
      session.hasItemsConforming(toTypeIdentifiers: [UTType.data.identifier])
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
    UIDropProposal(operation: reply == nil ? .copy : .cancel)
  }

  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    importProviders(session.items.map(\.itemProvider)) { [weak self] paths in
      guard let self else { return }
      if let paths { didDrop?(paths) } else { dropFailed?() }
    }
  }
}
