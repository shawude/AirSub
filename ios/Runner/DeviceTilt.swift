import CoreMotion
import Flutter
import UIKit

/// A subscription exists only with glass and dynamic highlights enabled.
/// Keep the motion manager idle while the application is not foregrounded.
final class DeviceTilt: NSObject, FlutterStreamHandler {
  private lazy var manager = CMMotionManager()
  private var events: FlutterEventSink?
  private let channel: FlutterEventChannel

  init(registrar: FlutterApplicationRegistrar) {
    channel = FlutterEventChannel(name: "airsub/tilt", binaryMessenger: registrar.messenger())
    super.init()
    channel.setStreamHandler(self)
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(start), name: UIApplication.didBecomeActiveNotification, object: nil)
    center.addObserver(self, selector: #selector(stop), name: UIApplication.willResignActiveNotification, object: nil)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.events = events
    start()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stop()
    events = nil
    return nil
  }

  @objc private func start() {
    guard events != nil, UIApplication.shared.applicationState == .active,
          manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
    manager.deviceMotionUpdateInterval = 1.0 / 30
    manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
      guard let self, let gravity = motion?.gravity, let events = self.events,
            self.manager.isDeviceMotionActive else { return }
      let x = gravity.x
      let y = -gravity.y
      let orientation = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }?.interfaceOrientation
      switch orientation {
      case .landscapeLeft: events([y, -x])
      case .landscapeRight: events([-y, x])
      case .portraitUpsideDown: events([-x, -y])
      default: events([x, y])
      }
    }
  }

  @objc private func stop() {
    if events != nil { manager.stopDeviceMotionUpdates() }
  }

  deinit {
    stop()
    NotificationCenter.default.removeObserver(self)
  }
}
