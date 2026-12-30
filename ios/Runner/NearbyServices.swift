import Darwin
import Foundation

/// Only browse this app's service type. No profile, pairing ticket or peer
/// identity is put in the Bonjour instance name. A route is just a hint for
/// the normal AirSub unicast exchange.
final class NearbyServices: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
  static let type = "_airsub._tcp."
  private var publisher: NetService?
  private var browser: NetServiceBrowser?
  private var services = [String: NetService]()
  private var retryAt = [String: TimeInterval]()
  private var port = 0
  private var restartAfter: TimeInterval = 0

  // The Flutter host and Foundation delegates run on the main run loop.
  func snapshot(port requested: Int) -> [String]? {
    if requested == 0 {
      stop()
      restartAfter = 0
      return []
    }
    guard (1...65535).contains(requested) else { return nil }
    let now = ProcessInfo.processInfo.systemUptime
    if now < restartAfter { return nil }
    if port != requested || browser == nil {
      stop()
      port = requested
      let instance = "AirSub-" + UUID().uuidString
      let service = NetService(domain: "local.", type: Self.type, name: instance, port: Int32(port))
      publisher = service
      service.delegate = self
      service.publish()
      let search = NetServiceBrowser()
      browser = search
      search.delegate = self
      search.searchForServices(ofType: Self.type, inDomain: "local.")
    }
    var addresses = Set<String>()
    for (key, service) in services {
      if let time = retryAt[key], now >= time {
        retryAt[key] = nil
        service.resolve(withTimeout: 5)
      }
      guard service.port == port else { continue }
      for data in service.addresses ?? [] {
        if let ip = Self.ipv4(data) { addresses.insert(ip) }
      }
    }
    return Array(addresses.sorted().prefix(32))
  }

  static func ipv4(_ data: Data) -> String? {
    var address = sockaddr_in()
    guard data.count >= MemoryLayout<sockaddr_in>.size else { return nil }
    _ = withUnsafeMutableBytes(of: &address) { data.copyBytes(to: $0) }
    guard address.sin_family == sa_family_t(AF_INET) else { return nil }
    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
    guard inet_ntop(AF_INET, &address.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil
    else { return nil }
    return String(cString: buffer)
  }

  // Only present a Wi-Fi/Ethernet or hotspot address in the QR. Cellular,
  // loopback and tunnel addresses can't be used by the other LAN device.
  static func interfaces() -> [[String: Any]] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return [] }
    defer { freeifaddrs(first) }
    var result: [[String: Any]] = []
    var current = list
    while let entry = current?.pointee {
      current = entry.ifa_next
      guard let name = entry.ifa_name, let addr = entry.ifa_addr,
            addr.pointee.sa_family == sa_family_t(AF_INET),
            Int(addr.pointee.sa_len) >= MemoryLayout<sockaddr_in>.size,
            entry.ifa_flags & UInt32(IFF_UP) != 0,
            entry.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
      let label = String(cString: name)
      guard label.hasPrefix("en") || label.hasPrefix("bridge"),
            let ip = ipv4(Data(bytes: addr, count: MemoryLayout<sockaddr_in>.size)) else { continue }
      var prefix = 0
      if let mask = entry.ifa_netmask, Int(mask.pointee.sa_len) >= MemoryLayout<sockaddr_in>.size {
        let v4 = UnsafeRawPointer(mask).load(as: sockaddr_in.self)
        prefix = v4.sin_addr.s_addr.nonzeroBitCount
      }
      result.append(["ip": ip, "prefix": prefix, "preferred": label == "en0"])
    }
    return result
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService,
                         moreComing: Bool) {
    guard browser === self.browser, service.name != publisher?.name,
          services.count < 32, services[service.name] == nil else { return }
    services[service.name] = service
    service.delegate = self
    service.resolve(withTimeout: 5)
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService,
                         moreComing: Bool) {
    guard browser === self.browser else { return }
    let removed = services.removeValue(forKey: service.name)
    removed?.delegate = nil
    removed?.stop()
    retryAt[service.name] = nil
  }

  func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
    guard services[sender.name] === sender else { return }
    retryAt[sender.name] = ProcessInfo.processInfo.systemUptime + 5
  }

  func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
    guard browser === self.browser else { return }
    stop()
    restartAfter = ProcessInfo.processInfo.systemUptime + 10
  }

  func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
    guard sender === publisher else { return }
    stop()
    restartAfter = ProcessInfo.processInfo.systemUptime + 10
  }

  func stop() {
    browser?.delegate = nil
    browser?.stop()
    browser = nil
    publisher?.delegate = nil
    publisher?.stop()
    publisher = nil
    for item in services.values {
      item.delegate = nil
      item.stop()
    }
    services.removeAll()
    retryAt.removeAll()
    port = 0
  }

  deinit { stop() }
}
