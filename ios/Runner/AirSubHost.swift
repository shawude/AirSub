import Flutter
import UIKit

/// Keep lifetime tied to the implicit Flutter engine. All channel requests
/// arrive on the main thread. Storage errors never expose a key or local path.
final class AirSubHost: NSObject {
  let channel: FlutterMethodChannel
  let store = try? AirSubStore()
  private let key = DeviceKey()

  init(registrar: FlutterApplicationRegistrar) {
    channel = FlutterMethodChannel(name: "airsub/platform", binaryMessenger: registrar.messenger())
    super.init()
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
    switch call.method {
    case "dataDir", "downloads":
      guard let store else {
        result(FlutterError(code: "folder", message: "无法访问应用存储", details: nil))
        return
      }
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
    case "lanInterfaces":
      // The shared IPv4 interface enumerator is sufficient for direct connections.
      result(nil)
    case "isForeground":
      result(window?.windowScene?.activationState == .foregroundActive &&
        presenter is FlutterViewController)
    case "scanPairingCode":
      PairScanner.open(from: presenter, result: result)
    case "appPermissions":
      openSettings(UIApplication.openSettingsURLString, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func openSettings(_ value: String, result: @escaping FlutterResult) {
    guard let url = URL(string: value) else { result(false); return }
    UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
  }
}
