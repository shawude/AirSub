import UIKit

/// Hide the inactive snapshot before the system switches apps. For an active
/// recording or mirror, do not disclose a private message or start its timer.
/// iOS provides no mechanism for preventing an ordinary still screenshot.
final class ScreenPrivacy: NSObject {
  private let curtain = UIView()
  private var privateView = false
  private var inactive = false
  var onCapture: (() -> Void)?
  var onActive: (() -> Void)?

  override init() {
    super.init()
    curtain.backgroundColor = .systemBackground
    curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    curtain.isAccessibilityElement = true
    curtain.accessibilityLabel = "内容已隐藏"
    curtain.accessibilityViewIsModal = true
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(background(_:)), name: UIScene.willDeactivateNotification, object: nil)
    center.addObserver(self, selector: #selector(background(_:)), name: UIScene.didEnterBackgroundNotification, object: nil)
    center.addObserver(self, selector: #selector(foreground(_:)), name: UIScene.didActivateNotification, object: nil)
    center.addObserver(self, selector: #selector(capture), name: UIScreen.capturedDidChangeNotification, object: nil)
  }

  private var window: UIWindow? {
    UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }.first { $0.rootViewController != nil && $0.windowLevel == .normal }
  }

  private var captured: Bool { window?.windowScene?.screen.isCaptured ?? true }

  func setPrivate(_ enabled: Bool) -> Bool {
    if enabled && (inactive || captured || window?.windowScene?.activationState != .foregroundActive) {
      return false
    }
    privateView = enabled
    update()
    return true
  }

  @objc private func background(_ note: Notification) {
    guard let scene = note.object as? UIWindowScene, scene === window?.windowScene else { return }
    inactive = true
    update()
  }

  @objc private func foreground(_ note: Notification) {
    guard let scene = note.object as? UIWindowScene, scene === window?.windowScene else { return }
    inactive = false
    capture()
    onActive?()
  }

  @objc private func capture() {
    update()
    if privateView && captured { onCapture?() }
  }

  private func update() {
    if inactive || (privateView && captured) {
      if let window {
        curtain.frame = window.bounds
        window.addSubview(curtain)
      }
    } else {
      curtain.removeFromSuperview()
    }
  }

  deinit { NotificationCenter.default.removeObserver(self) }
}
