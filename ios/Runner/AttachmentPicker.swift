import CoreImage
import Flutter
import ImageIO
import Photos
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import UIKit
import Vision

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
      // Keep the ordered system picker and the in-app preview at the same
      // size on a phone. Let iPad keep its adaptive sheet in split view.
      if media && !avatar && presenter.traitCollection.userInterfaceIdiom == .phone {
        photos.modalPresentationStyle = .fullScreen
      }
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

  func saveToPhotos(_ path: String, video: Bool, result: @escaping FlutterResult) {
    guard let url = try? store.file(path) else { result(false); return }
    // Never request permission to browse the library to save a single attachment.
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async { result(false) }
        return
      }
      PHPhotoLibrary.shared().performChanges({
        let request = PHAssetCreationRequest.forAsset()
        request.addResource(with: video ? .video : .photo, fileURL: url, options: nil)
      }, completionHandler: { saved, _ in
        DispatchQueue.main.async { result(saved) }
      })
    }
  }

  func share(_ path: String, from presenter: UIViewController?, result: @escaping FlutterResult) {
    guard let file = try? store.file(path) else { result(false); return }
    guard let presenter = begin(result, from: presenter) else { return }
    let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
    if let popover = sheet.popoverPresentationController {
      let bounds = presenter.view.bounds
      popover.sourceView = presenter.view
      popover.sourceRect = CGRect(x: bounds.midX, y: bounds.maxY - 40, width: 1, height: 1)
    }
    sheet.completionWithItemsHandler = { [weak self] _, completed, _, _ in
      self?.finish(completed)
    }
    presenter.present(sheet, animated: true)
  }

  func readChatQr(_ path: String, result: @escaping FlutterResult) {
    guard let file = try? store.file(path) else { result(nil); return }
    DispatchQueue.global(qos: .userInitiated).async {
      let text: String? = autoreleasepool {
        let options: [CFString: Any] = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 2048
        ]
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        // Keep QR decoding available on hosts without a GPU/Neural Engine.
        // A software-backed Core Image detector needs no model compilation.
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: context,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let codes = detector?.features(in: CIImage(cgImage: frame)) ?? []
        for case let code as CIQRCodeFeature in codes {
          if let value = code.messageString, !value.isEmpty { return value }
        }
        let request = VNDetectBarcodesRequest()
        #if targetEnvironment(simulator)
        request.usesCPUOnly = true
        #endif
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cgImage: frame, options: [:]).perform([request])
        return request.results?.first?.payloadStringValue
      }
      DispatchQueue.main.async { result(text) }
    }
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
    let storage = store
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      var staged: [URL] = []
      do {
        for url in urls { staged.append(try storage.copyDocument(url)) }
        let paths = staged.map(\.path)
        DispatchQueue.main.async { self.finish(paths) }
      } catch {
        storage.cleanup(staged)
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

  // The temporary provider URL is valid only for the duration of its callback.
  // Copy one item at a time to preserve order and bound memory on large videos.
  private func importProviders(_ providers: [NSItemProvider], completion: @escaping ([String]?) -> Void) {
    let storage = store
    var staged: [URL] = []
    func next(_ index: Int) {
      guard index < providers.count else { completion(staged.map(\.path)); return }
      let provider = providers[index]
      let formats = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
      guard let type = formats.first(where: { $0.conforms(to: .movie) || $0.conforms(to: .image) })
          ?? formats.first(where: { $0.conforms(to: .data) }) else {
        storage.cleanup(staged)
        completion(nil)
        return
      }
      let name = provider.suggestedName
      provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
        let copy = url.flatMap { try? storage.stage($0, suggested: name) }
        DispatchQueue.main.async {
          guard let copy else {
            storage.cleanup(staged)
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

// Coordinate external document access away from the UIKit thread.
private extension AirSubStore {
  func copyDocument(_ url: URL) throws -> URL {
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
}
