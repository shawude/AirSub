import Flutter
import UIKit

/// Keep lifetime tied to the implicit Flutter engine. All channel requests
/// arrive on the main thread. Storage errors never expose a key or local path.
final class AirSubHost: NSObject {
  let channel: FlutterMethodChannel
  let store: AirSubStore?
  private let key = DeviceKey()
  private let video: InlineVideo
  private let tilt: DeviceTilt
  private let notices: LocalNotices
  private let privacy = ScreenPrivacy()
  private let nearby = NearbyServices()
  private lazy var files: AttachmentPicker? = {
    guard let store else { return nil }
    let picker = AttachmentPicker(store: store)
    picker.didDrop = { [weak self] paths in
      self?.channel.invokeMethod("dropFiles", arguments: paths)
    }
    picker.dropFailed = { [weak self] in
      self?.channel.invokeMethod("shareFailed", arguments: nil)
    }
    return picker
  }()

  init(registrar: FlutterApplicationRegistrar, notices: LocalNotices) {
    self.notices = notices
    let storage = try? AirSubStore()
    store = storage
    video = InlineVideo(registrar: registrar, store: storage)
    tilt = DeviceTilt(registrar: registrar)
    channel = FlutterMethodChannel(name: "airsub/platform", binaryMessenger: registrar.messenger())
    super.init()
    privacy.onCapture = { [weak self] in
      self?.channel.invokeMethod("privateCapture", arguments: nil)
    }
    privacy.onActive = { [weak self] in
      guard let self else { return }
      self.files?.attach(to: self.window?.rootViewController)
    }
    notices.onTap = { [weak self] in
      self?.channel.invokeMethod("notificationReady", arguments: nil)
    }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterMethodNotImplemented); return }
      self.handle(call, result: result)
    }
  }

  var window: UIWindow? {
    UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }.first { $0.isKeyWindow }
  }

  var presenter: UIViewController? {
    var top = window?.rootViewController
    while let next = top?.presentedViewController { top = next }
    return top
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "dataDir", "downloads":
      guard let store else {
        result(FlutterError(code: "folder", message: "无法访问应用存储", details: nil))
        return
      }
      files?.attach(to: window?.rootViewController)
      result((call.method == "dataDir" ? store.home : store.inbox).path)
    case "protectDataKey", "unprotectDataKey":
      do {
        guard let value = call.arguments as? FlutterStandardTypedData else {
          throw AirSubStore.Failure.unavailable
        }
        let bytes = try call.method == "protectDataKey"
          ? key.protect(value.data) : key.unprotect(value.data)
        result(FlutterStandardTypedData(bytes: bytes))
      } catch {
        result(FlutterError(code: "data-key", message: "无法解锁本机数据", details: nil))
      }
    case "deviceName":
      result(UIDevice.current.name)
    case "nearbyServices":
      guard let port = args["port"] as? Int else { result(nil); return }
      result(nearby.snapshot(port: port))
    case "lanInterfaces":
      result(NearbyServices.interfaces())
    case "secureViewer":
      result(privacy.setPrivate(args["enabled"] as? Bool == true))
    case "isForeground":
      result(window?.windowScene?.activationState == .foregroundActive &&
        presenter is FlutterViewController)
    case "pickFiles", "openFile", "saveAs", "saveChatMedia", "shareChatMedia", "readChatQr":
      guard let files else {
        result(FlutterError(code: "storage", message: "应用存储不可用", details: nil))
        return
      }
      let path = args["path"] as? String ?? ""
      if call.method == "pickFiles" {
        files.pick(from: presenter, avatar: args["images"] as? Bool == true,
                   media: args["media"] as? Bool == true, result: result)
      } else if call.method == "saveAs" {
        files.exportFile(path, from: presenter, result: result)
      } else if call.method == "saveChatMedia" {
        files.saveToPhotos(path, video: args["video"] as? Bool == true, result: result)
      } else if call.method == "shareChatMedia" {
        files.share(path, from: presenter, result: result)
      } else if call.method == "readChatQr" {
        files.readChatQr(path, result: result)
      } else {
        files.open(path, from: presenter, result: result)
      }
    case "videoThumbnail":
      video.thumbnail(args["path"] as? String ?? "", edge: args["edge"] as? Int ?? 720,
                      result: result)
    case "scanPairingCode":
      PairScanner.open(from: presenter, result: result)
    case "permissionStatus":
      AppPermissions.read { result($0) }
    case "requestCameraPermission":
      AppPermissions.requestCamera { result($0) }
    case "requestNetworkPermission":
      guard UIApplication.shared.applicationState == .active else { result(false); return }
      DispatchQueue.global(qos: .userInitiated).async {
        let attempted = LocalNetworkPrompt.attempt()
        DispatchQueue.main.async { result(attempted) }
      }
    case "requestPermission":
      notices.request(result)
    case "notify":
      notices.show(args, result: result)
    case "dismissNotification":
      if let peer = args["peer"] as? String { notices.dismiss(peer) }
      result(nil)
    case "dismissAllNotifications":
      notices.dismiss(nil)
      result(nil)
    case "takeNotification":
      result(notices.take())
    case "openUpdateUrl":
      guard let value = args["url"] as? String, let url = Self.releaseURL(value) else {
        result(false)
        return
      }
      UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
    case "notificationSettings":
      if #available(iOS 16.0, *) {
        openSettings(UIApplication.openNotificationSettingsURLString, result: result)
      } else {
        openSettings(UIApplication.openSettingsURLString, result: result)
      }
    case "appPermissions":
      openSettings(UIApplication.openSettingsURLString, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  static func releaseURL(_ value: String) -> URL? {
    let pattern = #"\Ahttps://github\.com/shawude/AirSub/releases/(?:latest|tag/v?[0-9]+\.[0-9]+\.[0-9]+)\z"#
    guard value.utf8.count <= 160, value.range(of: pattern, options: .regularExpression) != nil
    else { return nil }
    return URL(string: value)
  }

  func openSettings(_ value: String, result: @escaping FlutterResult) {
    guard let url = URL(string: value) else { result(false); return }
    UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
  }
}
