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
  _Candidate(this.name, this.pin, this.port, this.query, {this.invitation});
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
typedef _Scan = ({String address, String pin, String ticket});
final _qrFormat = RegExp(
  r'^airsub://pair/1/([0-9.]{7,15})/([a-f0-9]{64})/([A-Za-z0-9_-]{32})$',
);

String _selectionTag(_Peer peer, String query) => Hmac(
  sha256,
  base64Url.decode(peer.key),
).convert(utf8.encode('airsub/1/discovery|$query')).toString();

extension _Discovery on LanLink {
  void _renewTicket() {
    if (!host || !running || _switching || paired) return;
    _qrTicket = _random(24);
    _qrLifetime
      ..reset()
      ..start();
  }

  bool _consumeTicket(String candidate) {
    final active = _qrTicket;
    if (!host ||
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
    final address = loopbackOnly
        ? InternetAddress.loopbackIPv4
        : InternetAddress.anyIPv4;
    // A TCP port allocated by the OS is not necessarily available for UDP.
    // Reserve UDP first when the caller requested a dynamic local test port.
    // The normal fixed LAN endpoint never silently changes its port.
    if (broadcastDiscovery && loopbackOnly && _port == 0) {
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
    return SecureServerSocket.bind(address, _port, _identity!.context);
  }

  void _listenDiscovery(RawDatagramSocket socket, int epoch) {
    if (!host && !loopbackOnly) socket.broadcastEnabled = true;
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
        host ? port : 0,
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

  void _record(String ip, _Candidate device) {
    final old = _nearby[ip];
    if (old == null && _nearby.length >= 32) return;
    _nearby[ip] = device;
    if (old == null) systemLog?.record(LogEvent.discoverPeer, throttle: true);
    if (old?.name != device.name ||
        old?.pin != device.pin ||
        old?.invitation != device.invitation) {
      onChanged();
    }
  }

  void _onDiscovery(RawDatagramSocket udp, Datagram packet) {
    if (packet.data.length > 512 ||
        !running ||
        _switching ||
        online ||
        connecting) {
      return;
    }
    final ip = packet.address.address;
    if (!loopbackOnly && (!LanInterface._usable(ip) || _ips.contains(ip))) {
      return;
    }
    try {
      final data = jsonDecode(utf8.decode(packet.data));
      if (data is! Map || data['airsub'] != 1) return;
      final nonce = data['query'];
      if (nonce is! String || nonce.length != 16) return;
      if (host && data['name'] == null) {
        final label = data['handset'];
        if (!paired && label is String && label.trim().isNotEmpty) {
          _record(
            ip,
            _Candidate(_displayName(label), null, packet.port, nonce),
          );
        }
        final reply = {
          'airsub': 1,
          'query': nonce,
          'name': discoveryName,
          'pin': _identity!.pin,
          'paired': paired,
          // Per-query hint only. Selection still requires proof inside TLS.
          if (_peer case final peer?) 'selection': _selectionTag(peer, nonce),
        };
        udp.send(utf8.encode(jsonEncode(reply)), packet.address, packet.port);
      } else if (!host &&
          nonce == _query &&
          packet.port == port &&
          data['name'] is String) {
        final pin = data['pin'];
        if (pin is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(pin)) return;
        if (paired && _peer?.pin != pin || !paired && data['paired'] == true) {
          return;
        }
        if (_peer case final peer?) {
          final selection = data['selection'];
          if (data['paired'] == false ||
              (selection is String &&
                  !_match(_selectionTag(peer, nonce), selection))) {
            // Another phone is selected or the desktop is pairing. A TCP
            // retry to its saved IP would collide with the intended phone.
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
        // A peer visible via more than one adapter needs only one row.
        _nearby.removeWhere((other, value) => other != ip && value.pin == pin);
        _record(
          ip,
          _Candidate(
            name,
            pin,
            packet.port,
            nonce,
            invitation: invite
                ? (Stopwatch()..start())
                : same
                ? old.invitation
                : null,
          ),
        );
        if (paired) unawaited(connect(ip));
      }
    } on Object {
      // Discovery messages provide names and routes only, never trust.
    }
  }

  void _probe() {
    if (!running || _switching || online || connecting) return;
    final count = _nearby.length;
    _nearby.removeWhere((_, d) => !d.fresh);
    if (count != _nearby.length) onChanged();
    if (host) return;
    final udp = _discovery;
    if (udp != null) {
      _query = _random(12);
      final request = utf8.encode(
        jsonEncode({
          'airsub': 1,
          'query': _query,
          if (!paired) 'handset': _name,
        }),
      );
      final targets = loopbackOnly
          ? {'127.0.0.1'}
          : {for (final route in _routes) ?route.broadcast, '255.255.255.255'};
      for (final ip in targets) {
        try {
          udp.send(request, InternetAddress(ip), port);
        } on SocketException catch (error) {
          systemLog?.failure(
            LogEvent.discovery,
            error,
            warning: true,
            throttle: true,
          );
          // Another interface or direct pairing may still work.
        }
      }
    }
    if (paired) {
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
