import Flutter
import UserNotifications

/// Only locally delivered events. There is no push token or background
/// entitlement. The notification contains the same optional snippet as Dart.
final class LocalNotices: NSObject, UNUserNotificationCenterDelegate {
  private let center = UNUserNotificationCenter.current()
  private var target: String?
  var onTap: (() -> Void)?

  func request(_ reply: @escaping FlutterResult) {
    center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
      DispatchQueue.main.async { reply(allowed) }
    }
  }

  private func identifier(_ peer: String) -> String { "airsub.local." + peer }

  func show(_ args: [String: Any], result: @escaping FlutterResult) {
    let peer = args["peer"] as? String ?? ""
    let content = UNMutableNotificationContent()
    content.title = args["title"] as? String ?? "同频"
    content.body = args["body"] as? String ?? "有新消息"
    content.threadIdentifier = identifier(peer)
    content.userInfo = ["chat": peer]
    if args["quiet"] as? Bool != true { content.sound = .default }
    let request = UNNotificationRequest(identifier: identifier(peer), content: content, trigger: nil)
    center.add(request) { error in
      DispatchQueue.main.async { result(error == nil) }
    }
  }

  func dismiss(_ peer: String?) {
    if let peer {
      let ids = [identifier(peer)]
      center.removePendingNotificationRequests(withIdentifiers: ids)
      center.removeDeliveredNotifications(withIdentifiers: ids)
    } else {
      center.removeAllPendingNotificationRequests()
      center.removeAllDeliveredNotifications()
    }
  }

  func take() -> String? {
    defer { target = nil }
    return target
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    // The controller already suppresses the active chat, including its sound.
    completion(notification.request.content.sound == nil ? [.banner, .list] : [.banner, .list, .sound])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completion: @escaping () -> Void
  ) {
    let chat = response.notification.request.content.userInfo["chat"] as? String
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier, let chat else {
      completion()
      return
    }
    DispatchQueue.main.async { [weak self] in
      self?.target = chat
      self?.onTap?()
      completion()
    }
  }
}
