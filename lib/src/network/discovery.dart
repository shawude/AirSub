part of 'lan_link.dart';

/// Native routes are ordered by usability; the prefix is used for directed
/// broadcasts without assuming the network is a /24.
class LanInterface {
  const LanInterface(this.ip, this.prefix, {this.preferred = false});
  final String ip;
  final int prefix;
  final bool preferred;

  static int _value(InternetAddress ip) =>
      ByteData.sublistView(ip.rawAddress).getUint32(0);
  int get _mask => (0xffffffff << (32 - prefix)) & 0xffffffff;
  bool contains(InternetAddress address) =>
      prefix >= 1 &&
      prefix <= 32 &&
      (_value(InternetAddress(ip)) & _mask) == (_value(address) & _mask);

  String? get broadcast {
    final address = InternetAddress.tryParse(ip);
    if (address == null ||
        address.type != InternetAddressType.IPv4 ||
        prefix < 1 ||
        prefix > 30) {
      return null;
    }
    final bits = _value(address) | (0xffffffff ^ _mask);
    return [24, 16, 8, 0].map((s) => (bits >> s) & 255).join('.');
  }

  static bool _usable(String ip) {
    final a = InternetAddress.tryParse(ip);
    if (a == null ||
        a.type != InternetAddressType.IPv4 ||
        a.isLoopback ||
        a.isLinkLocal ||
        a.isMulticast ||
        a.address != ip) {
      return false;
    }
    return a.rawAddress.first > 0 && a.rawAddress.first < 224;
  }

  static List<LanInterface> ranked(Iterable<LanInterface> routes) {
    final valid = routes.where(
      (i) => _usable(i.ip) && i.prefix >= 0 && i.prefix <= 32,
    );
    final seen = <String>{};
    return [
      for (final preferred in [true, false])
        for (final route in valid)
          if (route.preferred == preferred && seen.add(route.ip)) route,
    ];
  }
}

class _Candidate {
  _Candidate(
    this.name,
    this.pin,
    this.port,
    this.query, {
    required this.desktop,
    this.invitation,
  });
  final bool desktop;
  final String name, query;
  final String? pin;
  final int port;
  final Stopwatch age = Stopwatch()..start();
  final Stopwatch? invitation;
  bool get fresh => age.elapsed < const Duration(seconds: 13);
  bool get invited =>
      invitation != null && invitation!.elapsed < const Duration(seconds: 20);
}

const _ticketDuration = Duration(minutes: 2);
final _pinPattern = RegExp(r'^[0-9a-f]{64}$');
typedef _Scan = ({String address, String pin, String ticket});
final _qrFormat = RegExp(
  r'^airsub://pair/1/([0-9.]{7,15})/([a-f0-9]{64})/([A-Za-z0-9_-]{32})$',
);

String _selectionTag(_Peer peer, String query) => Hmac(
  sha256,
  base64Url.decode(peer.key),
).convert(utf8.encode('airsub/1/discovery|$query')).toString();

extension _Discovery on LanLink {
  bool get _useDatagrams =>
      broadcastDiscovery || (nearbyEnabled && nearbyServices != null);

  void _renewTicket() {
    if (_server == null || !running || _switching || paired) return;
    _qrTicket = _random(24);
    _qrLifetime
      ..reset()
      ..start();
  }

  bool _consumeTicket(String candidate) {
    final active = _qrTicket;
    if (_server == null ||
        !running ||
        paired ||
        active == null ||
        _qrLifetime.elapsed >= _ticketDuration ||
        !_match(active, candidate)) {
      return false;
    }
    _qrTicket = null;
    return true;
  }

  _Scan? _parseQr(String raw) {
    if (raw.length > 150) return null;
    final match = _qrFormat.firstMatch(raw);
    if (match == null) return null;
    final ip = InternetAddress.tryParse(match[1]!);
    if (ip == null ||
        ip.address != match[1] ||
        ip.type != InternetAddressType.IPv4) {
      return null;
    }
    if (loopbackOnly) {
      if (!ip.isLoopback) return null;
    } else {
      if (!LanInterface._usable(ip.address) || _ips.contains(ip.address)) {
        return null;
      }
      final bytes = ip.rawAddress;
      final private =
          bytes[0] == 10 ||
          (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
          (bytes[0] == 192 && bytes[1] == 168);
      if (!private && !_routes.any((r) => r.contains(ip))) return null;
      if (_routes.any((r) => r.broadcast == ip.address)) return null;
    }
    return (address: ip.address, pin: match[2]!, ticket: match[3]!);
  }

  Future<void> _refreshIps(int epoch) async {
    try {
      final List<LanInterface> next;
      if (loopbackOnly) {
        next = const [LanInterface('127.0.0.1', 8)];
      } else {
        final native = await interfaces?.call();
        final routes =
            native ??
            [
              for (final i in await NetworkInterface.list(
                type: InternetAddressType.IPv4,
              ))
                if (!RegExp(
                  r'VMware|vEthernet|VirtualBox|VMnet|WSL|^tun\d+$|^awdl',
                  caseSensitive: false,
                ).hasMatch(i.name))
                  for (final a in i.addresses) LanInterface(a.address, 0),
            ];
        next = LanInterface.ranked(routes);
      }
      if (epoch != _epoch) return;
      String signature(List<LanInterface> list) =>
          list.map((r) => '${r.ip}/${r.prefix}').join(',');
      if (running && signature(next) == signature(_routes)) return;
      systemLog?.record(
        LogEvent.interfaces,
        count: next.length,
        level: next.isEmpty ? LogLevel.warning : LogLevel.info,
        code: next.isEmpty ? LogCode.unavailable : LogCode.ok,
      );
      _routes = next;
      _ips = List.unmodifiable(next.map((r) => r.ip));
      _nearby.clear();
      if (running) {
        _stopServices();
        _renewTicket();
        onChanged();
        discover();
      }
    } on SocketException catch (error) {
      systemLog?.failure(
        LogEvent.interfaces,
        error,
        warning: true,
        throttle: true,
      );
      // Poll again when the network becomes available.
    }
  }

  Future<SecureServerSocket> _listenForPeer(int epoch) async {
    // Dart's server ALPN callback needs to be installed on the TLS context
    // itself. Passing only supportedProtocols leaves selectedProtocol null.
    if (groups._protocols case final protocols?) {
      _identity!.context.setAlpnProtocols(protocols, true);
    }
    final address = loopbackOnly
        ? InternetAddress.loopbackIPv4
        : InternetAddress.anyIPv4;
    // A TCP port allocated by the OS is not necessarily available for UDP.
    // Reserve UDP first when the caller requested a dynamic local test port.
    // The normal fixed LAN endpoint never silently changes its port.
    if (_useDatagrams && loopbackOnly && _port == 0) {
      for (int attempt = 0; attempt < 4 && epoch == _epoch; attempt++) {
        RawDatagramSocket? socket;
        try {
          socket = await RawDatagramSocket.bind(
            address,
            0,
            reuseAddress: false,
          );
          final server = await SecureServerSocket.bind(
            address,
            socket.port,
            _identity!.context,
            supportedProtocols: groups._protocols,
          );
          if (epoch == _epoch) {
            _listenDiscovery(socket, epoch);
          } else {
            socket.close();
          }
          return server;
        } on SocketException {
          socket?.close();
          if (socket == null) break;
        }
      }
    }
    return SecureServerSocket.bind(
      address,
      _port,
      _identity!.context,
      supportedProtocols: groups._protocols,
    );
  }

  void _listenDiscovery(RawDatagramSocket socket, int epoch) {
    if (broadcastDiscovery && !loopbackOnly) socket.broadcastEnabled = true;
    _discovery = socket;
    systemLog?.record(LogEvent.discovery, throttle: true);
    void unavailable() {
      if (epoch != _epoch || !identical(socket, _discovery)) return;
      _discovery = null;
      systemLog?.record(
        LogEvent.discovery,
        level: LogLevel.warning,
        code: LogCode.interrupted,
        throttle: true,
      );
      _nearby.clear();
      socket.close();
      if (running) onChanged();
    }

    socket.listen(
      (event) {
        if (event != RawSocketEvent.read || epoch != _epoch) return;
        Datagram? data;
        try {
          while ((data = socket.receive()) != null) {
            _onDiscovery(socket, data!);
          }
        } on SocketException {
          unavailable();
        }
      },
      onError: (Object _) => unavailable(),
      onDone: unavailable,
    );
  }

  Future<void> _initDiscovery(int epoch) async {
    if (epoch != _epoch || _discovery != null || _openingDiscovery == epoch) {
      return;
    }
    _openingDiscovery = epoch;
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(
        loopbackOnly ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4,
        port,
        reuseAddress: false,
      );
      if (epoch != _epoch) {
        socket.close();
        return;
      }
      _listenDiscovery(socket, epoch);
      if (running) {
        onChanged();
        _probe();
      }
    } on SocketException catch (error) {
      systemLog?.failure(
        LogEvent.discovery,
        error,
        warning: true,
        throttle: true,
      );
      socket?.close();
      // The next refresh tries again. QR and manual pairing stay available.
    } finally {
      if (_openingDiscovery == epoch) _openingDiscovery = null;
    }
  }

  // Bonjour only supplies routes. A matching AirSub reply provides the
  // device name. Neither is authoritative for authentication or pairing.
  void _syncServices() {
    final services = nearbyServices;
    if (services == null) return;
    if (!running ||
        !nearbyEnabled ||
        (online && !groups._active) ||
        _switching) {
      _stopServices();
      return;
    }
    if (_polling != null || connecting) return;
    _published = true;
    final request = _polling = Object();
    unawaited(() async {
      List<String>? result;
      try {
        result = await services(port).timeout(const Duration(seconds: 3));
      } catch (error) {
        systemLog?.failure(
          LogEvent.discovery,
          error,
          warning: true,
          throttle: true,
        );
      }
      if (!identical(_polling, request)) return;
      _polling = null;
      final ready = discoveryReady;
      _servicesReady = result != null;
      final next = <String>{
        for (final value in (result ?? const <String>[]).take(32))
          if (_validServiceAddress(value)) value,
      };
      for (final ip in next.difference(_resolved.toSet())) {
        _queryPeer(ip, reverse: true);
      }
      _resolved = next.toList();
      if (ready != discoveryReady) onChanged();
    }());
  }

  bool _validServiceAddress(String value) {
    final address = parseAddress(value);
    if (address == null) return false;
    if (loopbackOnly) return address.isLoopback;
    if (!LanInterface._usable(value) ||
        _routes.any((r) => r.broadcast == value)) {
      return false;
    }
    final a = address.rawAddress;
    return a[0] == 10 ||
        (a[0] == 172 && a[1] >= 16 && a[1] <= 31) ||
        (a[0] == 192 && a[1] == 168) ||
        _routes.any((r) => r.contains(address));
  }

  void _stopServices() {
    if (!_published) return;
    _published = false;
    _polling = null;
    _servicesReady = false;
    _resolved = const [];
    unawaited(
      Future.sync(() => nearbyServices!(0))
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  void _record(String ip, _Candidate device) {
    final old = _nearby[ip];
    if (old == null && _nearby.length >= 32) return;
    if (device.pin != null) {
      _nearby.removeWhere(
        (other, entry) => other != ip && entry.pin == device.pin,
      );
    }
    _nearby[ip] = device;
    if (old == null) systemLog?.record(LogEvent.discoverPeer, throttle: true);
    if (old?.name != device.name ||
        old?.pin != device.pin ||
        old?.desktop != device.desktop ||
        old?.invitation != device.invitation) {
      onChanged();
    }
  }

  void _onDiscovery(RawDatagramSocket udp, Datagram packet) {
    if (packet.data.length > 512 || !running || !nearbyEnabled) {
      return;
    }
    final ip = packet.address.address;
    if (loopbackOnly && (!packet.address.isLoopback || packet.port == port)) {
      return;
    }
    if (!loopbackOnly && (!LanInterface._usable(ip) || _ips.contains(ip))) {
      return;
    }
    try {
      final data = jsonDecode(utf8.decode(packet.data));
      if (data is! _Json || data['airsub'] != 1) return;
      if (groups._discovery(data, packet) ||
          _switching ||
          online ||
          connecting) {
        return;
      }
      final nonce = data['query'];
      if (nonce is! String || nonce.length != 16) return;
      final validPort = loopbackOnly ? packet.port > 0 : packet.port == port;
      if (data['name'] == null) {
        final label = data['handset'];
        final advertised = data['pin'];
        final duplex = data['duplex'] == true && validPort;
        if (advertised == _identity?.pin) return;
        if (!paired && label is String && label.trim().isNotEmpty) {
          if (!duplex ||
              (advertised is String &&
                  _pinPattern.hasMatch(advertised) &&
                  !_store.hasHost(advertised))) {
            final old = _nearby[ip];
            _record(
              ip,
              _Candidate(
                _displayName(label),
                duplex ? advertised as String : null,
                packet.port,
                nonce,
                desktop: data['desktop'] == true,
                invitation: old != null && old.pin == advertised && old.invited
                    ? old.invitation
                    : null,
              ),
            );
          }
        }
        final reply = {
          'airsub': 1,
          'query': nonce,
          'name': discoveryName,
          'desktop': desktop,
          'pin': _identity!.pin,
          'paired': paired,
          // Per-query hint only. Selection still requires proof inside TLS.
          if (_peer case final peer?) 'selection': _selectionTag(peer, nonce),
        };
        udp.send(utf8.encode(jsonEncode(reply)), packet.address, packet.port);
        // An iOS listener doesn't broadcast. Query it directly when it
        // resolves us via Bonjour and asks our paired dialer to reconnect.
        if (duplex && _shouldReconnect && data['reverse'] == true) {
          _queryPeer(ip, targetPort: packet.port);
        }
      } else if (nonce == _query && validPort && data['name'] is String) {
        final pin = data['pin'];
        if (pin is! String ||
            !_pinPattern.hasMatch(pin) ||
            pin == _identity?.pin) {
          return;
        }
        if (paired && _peer?.pin != pin || !paired && data['paired'] == true) {
          return;
        }
        if (_peer case final peer?) {
          final selection = data['selection'];
          if (data['paired'] == false ||
              (selection is String &&
                  !_match(_selectionTag(peer, nonce), selection))) {
            // A TCP retry must not interrupt a different selected device.
            _query = null;
            if (_error != _credentialError.message) {
              _error = _credentialError.message;
              onChanged();
            }
            return;
          }
        } else if (_store.hasHost(pin)) {
          return;
        }
        final name = _displayName(data['name'] as String);
        final old = _nearby[ip];
        final invite = !paired && data['invite'] == true && old?.pin == pin;
        final same = old != null && old.pin == pin && old.invited;
        _record(
          ip,
          _Candidate(
            name,
            pin,
            packet.port,
            old?.query ?? nonce,
            desktop: data['desktop'] != false,
            invitation: invite
                ? (Stopwatch()..start())
                : same
                ? old.invitation
                : null,
          ),
        );
        if (_shouldReconnect) unawaited(connect(ip));
      }
    } on Object {
      // Discovery messages provide names and routes only, never trust.
    }
  }

  void _queryPeer(String ip, {bool reverse = false, int? targetPort}) {
    final udp = _discovery;
    final destination = targetPort ?? _destination(ip);
    if (udp == null || destination == 0 || connecting || online) return;
    try {
      udp.send(
        utf8.encode(
          jsonEncode({
            'airsub': 1,
            'query': _query ??= _random(12),
            'duplex': true,
            'desktop': desktop,
            if (reverse) 'reverse': true,
            if (!paired) ...{'handset': _name, 'pin': _identity!.pin},
          }),
        ),
        InternetAddress(ip),
        destination,
      );
    } on SocketException catch (error) {
      systemLog?.failure(
        LogEvent.discovery,
        error,
        warning: true,
        throttle: true,
      );
    }
  }

  void _probe() {
    if (!running || _switching || online || connecting) return;
    final count = _nearby.length;
    _nearby.removeWhere((_, d) => !d.fresh);
    if (count != _nearby.length) onChanged();
    if (_discovery != null && nearbyEnabled) {
      _query = _random(12);
      if (broadcastDiscovery && (!paired || _shouldReconnect)) {
        final targets = loopbackOnly
            ? {'127.0.0.1'}
            : {
                for (final route in _routes) ?route.broadcast,
                '255.255.255.255',
              };
        for (final ip in targets) {
          _queryPeer(ip);
        }
      }
      for (final ip in _resolved) {
        _queryPeer(ip, reverse: true);
      }
    }
    if (_shouldReconnect) {
      final epoch = _epoch;
      final query = _query;
      final expected = _peer!;
      Timer(const Duration(milliseconds: 550), () {
        if (epoch == _epoch &&
            _query == query &&
            expected == _peer &&
            running &&
            !_switching &&
            !connecting &&
            !online) {
          unawaited(connect(expected.ip));
        }
      });
    }
  }
}
