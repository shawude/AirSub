part of 'lan_link.dart';

// ALPN keeps group traffic on the existing TLS listener without having to
// disconnect a private chat or send a new opcode to a legacy private client.
const _rosterProtocol = 'airsub-roster/1';
const _memberProtocol = 'airsub-member/1';
const _groupTimeout = Duration(seconds: 8);
String _groupProof(String token, String mode, String pin, String challenge) =>
    Hmac(
      sha256,
      base64Url.decode(token),
    ).convert(utf8.encode('$mode|$pin|$challenge')).toString();

class _GroupRoute {
  _GroupRoute(LanGroup group, GroupMember other)
    : room = group.key,
      member = other.id,
      dial = group.me.compareTo(other.id) < 0,
      pin = other._pin,
      ip = other._ip,
      port = other._port,
      token = group._grants[_pairId(group.me, other.id)]!;
  final String room, member, pin, ip, token;
  final int port;
  final bool dial;
  late final String channel = _hash('airsub/edge/1|$token');
  late final String _prefix = _senderPrefix(room, member);
  bool accepts(String id) => _hashText.hasMatch(id) && id.startsWith(_prefix);
}

class _GroupTransport {
  final routes = <String, _GroupRoute>{};
  final live = <(String, String), _Session>{};
  final profiles = <String, (String, Uint8List?)>{};
  final paths = <String, (String, int)>{};
  final sessions = <_Session>{};
  final control = <SecureSocket>{};
  final jobs = <Future<void>>{};
  final opening = <String>{};
  Timer? tick, wake;
  String? query;
  int attempts = 0;
  bool get busy =>
      control.isNotEmpty ||
      sessions.any(
        (s) =>
            s._out != null ||
            s._in != null ||
            s._receiving ||
            s._receiptBacklog > 0 ||
            s._receiptAcks.isNotEmpty,
      );
}

extension GroupTransport on GroupLinks {
  List<String>? get _protocols => _link.onGroupMessage == null
      ? null
      : const [_rosterProtocol, _memberProtocol];
  bool get _enabled => _loaded && _link.running;
  bool get _active => _book.rooms.isNotEmpty || _book.pending.isNotEmpty;
  bool online(String room, String member) =>
      _transport.live[(room, member)]?.online == true;
  int onlineCount(LanGroup room) =>
      room.others.where((m) => online(room.key, m.id)).length;
  String nameOf(GroupMember member) => member._pin == _link._identity?.pin
      ? _link._name
      : _transport.profiles[member._pin]?.$1 ?? member.name;
  Uint8List? avatarOf(GroupMember member) => member._pin == _link._identity?.pin
      ? _link._avatar
      : _transport.profiles.containsKey(member._pin)
      ? _transport.profiles[member._pin]?.$2
      : _link._store._known[member._pair]?.avatar;

  _Session _connection(String room, String target) {
    final session = _transport.live[(room, target)];
    if (session == null || !session.online) throw const LanException('成员离线');
    return session;
  }

  Future<void> sendText(
    String room,
    String target,
    String id,
    String text,
    DateTime sentAt,
    String? replyTo,
  ) => _connection(room, target).sendText(id, text, sentAt, 0, replyTo);

  Future<void> sendFile(
    String room,
    String target,
    String id,
    String path,
    String name,
    DateTime sentAt,
    String? replyTo,
    PhotoGroup? photos,
  ) => _connection(
    room,
    target,
  ).sendFile(id, File(path), name, sentAt, 0, replyTo, false, photos);

  Future<void> markRead(String room, String target, String id, DateTime at) =>
      _connection(room, target).receipt(id, 'read', at);

  void cancel(String id) {
    for (final session in _transport.live.values) {
      session.cancel(id);
    }
  }

  void _profile(_Session session, String name, Uint8List? photo) {
    if (!_current(session)) return;
    _transport.profiles[session.route!.pin] = (name, photo);
    _link.onGroupsChanged?.call();
  }

  void _syncProfiles() {
    for (final session in _transport.live.values) {
      session.syncProfile();
    }
  }

  void _track(Future<void> job) {
    _transport.jobs.add(job);
    unawaited(
      job
          .catchError((Object error) {
            _link.systemLog?.failure(
              LogEvent.session,
              error,
              warning: true,
              throttle: true,
            );
          })
          .whenComplete(() => _transport.jobs.remove(job)),
    );
  }

  void _start() {
    if (!_enabled) return;
    _reconcile();
    _wake();
  }

  void _reconcile() {
    final t = _transport;
    for (final entry in _departing.entries) {
      if (!entry.value.isCompleted &&
          !_book.pending.values.any((c) => c.pair == entry.key)) {
        entry.value.complete();
      }
    }
    t.routes.clear();
    for (final room in list) {
      for (final m in room.others) {
        final route = _GroupRoute(room, m);
        t.routes[route.channel] = route;
      }
    }
    for (final session in t.sessions.toList()) {
      if (session.route != null &&
          !t.routes.containsKey(session.route!.channel)) {
        session.close();
      }
    }
    final pins = t.routes.values.map((r) => r.pin).toSet();
    t.profiles.removeWhere((pin, _) => !pins.contains(pin));
    t.paths.removeWhere(
      (pin, _) =>
          !pins.contains(pin) &&
          !_link._store._known.values.any((peer) => peer.groupPin == pin),
    );
    if (!_active) {
      t.tick?.cancel();
      t.tick = null;
      t.query = null;
    }
  }

  void _wake() {
    if (!_enabled || !_active) return;
    final t = _transport;
    t.tick ??= Timer.periodic(
      _link.loopbackOnly
          ? const Duration(milliseconds: 380)
          : const Duration(seconds: 3),
      (_) => _pump(),
    );
    t.wake ??= Timer(const Duration(milliseconds: 20), () {
      t.wake = null;
      _pump();
    });
  }

  Future<void> _stop() async {
    final t = _transport;
    t.tick?.cancel();
    t.tick = null;
    t.wake?.cancel();
    t.wake = null;
    t.query = null;
    for (final session in t.sessions.toList()) {
      session.close();
    }
    for (final socket in t.control.toList()) {
      socket.destroy();
    }
    if (t.jobs.isNotEmpty) {
      await Future.wait(
        t.jobs.toList().map((f) => f.catchError((Object _) {})),
      );
    }
    if (_writing > 0) await _writes;
    t.profiles.clear();
  }

  void _pump() {
    if (!_enabled || !_active) return;
    final t = _transport;
    final epoch = _link._epoch;
    if (t.attempts++ % 2 == 0 &&
        (_book.pending.isNotEmpty || t.live.length < t.routes.length)) {
      _probeGroups();
    }
    for (final change in _book.pending.values) {
      final peer = _link._store._known[change.pair];
      if (peer?.groupPin == null || !t.opening.add(change.key)) continue;
      _track(
        _deliverChange(
          epoch,
          change,
          peer!,
        ).whenComplete(() => t.opening.remove(change.key)),
      );
    }
    for (final route in t.routes.values) {
      if (!route.dial ||
          online(route.room, route.member) ||
          t.sessions.any((s) => s.route?.channel == route.channel) ||
          !t.opening.add(route.channel)) {
        continue;
      }
      _track(
        _dial(epoch, route).whenComplete(() => t.opening.remove(route.channel)),
      );
    }
  }

  void _rememberPath(String pin, String ip, int port) {
    if (_link._validServiceAddress(ip)) _transport.paths[pin] = (ip, port);
  }

  Future<SecureSocket?> _open(
    int epoch,
    String pin,
    String ip,
    int port,
    String protocol,
  ) async {
    // A cached route is only a hint. On failure retry the saved endpoint
    // next time, unless discovery has already supplied a fresher address.
    final endpoint = _transport.paths.remove(pin) ?? (ip, port);
    if (!_link._validServiceAddress(endpoint.$1) ||
        (!_link.loopbackOnly && endpoint.$2 != _link._port)) {
      return null;
    }
    final socket = await SecureSocket.connect(
      InternetAddress(endpoint.$1),
      endpoint.$2,
      supportedProtocols: [protocol],
      context: SecurityContext()
        ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2,
      onBadCertificate: (cert) => _pin(cert) == pin,
      timeout: const Duration(seconds: 4),
    );
    if (epoch != _link._epoch ||
        !_enabled ||
        socket.selectedProtocol != protocol ||
        socket.peerCertificate == null ||
        _pin(socket.peerCertificate!) != pin) {
      socket.destroy();
      return null;
    }
    _rememberPath(pin, endpoint.$1, endpoint.$2);
    return socket;
  }

  Future<void> _dial(int epoch, _GroupRoute route) async {
    final socket = await _open(
      epoch,
      route.pin,
      route.ip,
      route.port,
      _memberProtocol,
    );
    if (socket == null) return;
    if (!_transport.routes.containsKey(route.channel)) {
      socket.destroy();
      return;
    }
    _attach(socket, route);
  }

  void _accept(SecureSocket socket) {
    if (!_enabled ||
        _transport.control.length >= 32 ||
        _transport.sessions.length > _transport.routes.length + 16) {
      socket.destroy();
      return;
    }
    switch (socket.selectedProtocol) {
      case _rosterProtocol:
        _track(_acceptChange(socket));
      case _memberProtocol:
        _attach(socket, null);
      default:
        socket.destroy();
    }
  }

  void _attach(SecureSocket socket, _GroupRoute? route) {
    final session = _Session(
      _link,
      socket,
      route?.pin ?? _link._identity!.pin,
      null,
      incoming: route == null,
      group: true,
      route: route,
    );
    _transport.sessions.add(session);
    _track(
      session.run().whenComplete(() {
        _transport.sessions.remove(session);
      }),
    );
  }

  void _connected(_Session session) {
    final route = session.route!;
    if (!_enabled ||
        !_transport.routes.containsKey(route.channel) ||
        online(route.room, route.member)) {
      session.close();
      return;
    }
    _rememberPath(route.pin, session.ip, route.port);
    _transport.live[(route.room, route.member)] = session;
    _link.onGroupsChanged?.call();
  }

  bool _current(_Session session) =>
      session.route != null &&
      identical(
        _transport.live[(session.route!.room, session.route!.member)],
        session,
      );

  void _detach(_Session session) {
    if (!_current(session)) return;
    final route = session.route!;
    _transport.live.remove((route.room, route.member));
    if (session._in case final file?) session._progress(file.id, -1, file.size);
    _link.onGroupsChanged?.call();
  }

  Future<void> _rosterSocket(
    SecureSocket socket,
    Future<void> Function(_RosterStream) exchange,
  ) async {
    _transport.control.add(socket);
    final wire = _RosterStream(socket);
    unawaited(socket.done.then<void>((_) {}, onError: (Object _) {}));
    try {
      await exchange(wire);
    } finally {
      _transport.control.remove(socket);
      socket.destroy();
      await wire.frames.cancel();
    }
  }

  Future<void> _deliverChange(
    int epoch,
    _GroupChange change,
    _Peer peer,
  ) async {
    final pin = peer.groupPin!;
    final socket = await _open(
      epoch,
      pin,
      peer.ip,
      peer.groupPort,
      _rosterProtocol,
    );
    if (socket == null) return;
    await _rosterSocket(socket, (wire) async {
      final challenge = _field(await wire.receive(), 'nonce');
      if (!identical(_book.pending[change.key], change)) return;
      final room = _book.rooms[change.room];
      await wire.write({
        ...change.encode(),
        'proof': _groupProof(peer.key, _rosterProtocol, pin, challenge),
        if (change.action == 'sync')
          'roster': room!._encode(recipient: change.member),
      });
      if ((await wire.receive())['saved'] == true) {
        await _change((book) {
          if (identical(book.pending[change.key], change)) {
            book.pending.remove(change.key);
          }
        });
      }
    });
  }

  Future<void> _acceptChange(SecureSocket socket) => _rosterSocket(socket, (
    wire,
  ) async {
    final nonce = _random();
    await wire.write({'nonce': nonce});
    final data = await wire.receive();
    final peer = _link._store._known[_field(data, 'pair')];
    if (peer == null ||
        peer.groupPin == null ||
        !_enabled ||
        !_match(
          _groupProof(peer.key, _rosterProtocol, _link._identity!.pin, nonce),
          _field(data, 'proof'),
        )) {
      throw _invalid;
    }
    _rememberPath(peer.groupPin!, socket.remoteAddress.address, peer.groupPort);
    await _apply(peer, data);
    await wire.write({'saved': true});
  });

  // Only the endpoint's public certificate pin is advertised. A discovery
  // response may suggest a route but cannot grant membership or change a pin.
  void _probeGroups() {
    final socket = _link._discovery;
    if (socket == null || _link.loopbackOnly) return;
    final nonce = _transport.query = _random(12);
    final bytes = utf8.encode(jsonEncode({'airsub': 1, 'groupProbe': nonce}));
    final targets = {
      if (_link.broadcastDiscovery) ...{
        for (final route in _link._routes) ?route.broadcast,
        '255.255.255.255',
      },
      ..._link._resolved,
    };
    for (final ip in targets) {
      try {
        socket.send(bytes, InternetAddress(ip), _link.port);
      } on SocketException {
        // Saved addresses remain usable without broadcast.
      }
    }
  }

  bool _discovery(_Json data, Datagram packet) {
    if (!_enabled || _link.loopbackOnly || packet.port != _link.port) {
      return false;
    }
    final query = data['groupProbe'];
    if (query is! String || query.length != 16) return false;
    final pin = data['groupPin'];
    if (pin == null) {
      if (_link._store._known.isNotEmpty || _active) {
        _link._discovery?.send(
          utf8.encode(
            jsonEncode({
              'airsub': 1,
              'groupProbe': query,
              'groupPin': _link._identity!.pin,
            }),
          ),
          packet.address,
          packet.port,
        );
      }
    } else if (query == _transport.query &&
        pin is String &&
        (_transport.routes.values.any((r) => r.pin == pin) ||
            _link._store._known.values.any((p) => p.groupPin == pin))) {
      _transport.paths[pin] = (packet.address.address, packet.port);
    }
    return true;
  }
}

class _RosterStream {
  _RosterStream(this.socket) : frames = StreamIterator(_decode(socket));
  final SecureSocket socket;
  final StreamIterator<({bool binary, Uint8List data})> frames;
  Future<_Json> receive() async {
    if (!await frames.moveNext().timeout(_groupTimeout) ||
        frames.current.binary ||
        frames.current.data.length > 65536) {
      throw _invalid;
    }
    final data = jsonDecode(utf8.decode(frames.current.data));
    if (data is! _Json) throw _invalid;
    return data;
  }

  Future<void> write(_Json frame) async {
    final data = utf8.encode(jsonEncode(frame));
    final prefix = ByteData(4)..setUint32(0, data.length);
    socket.add(prefix.buffer.asUint8List());
    socket.add(data);
    await socket.flush().timeout(_groupTimeout);
  }
}

extension _GroupHandshake on _Session {
  Future<void> _groupHandshake(String op, _Json item) async {
    switch (_stage) {
      case _Stage.welcome:
        if (op != 'challenge') throw _invalid;
        _stage = _Stage.issued;
        await send({
          'op': 'member',
          'channel': route!.channel,
          'proof': _groupProof(
            route!.token,
            _memberProtocol,
            pin,
            _field(item, 'nonce'),
          ),
        });
        return;
      case _Stage.hello:
        if (op != 'member') throw _invalid;
        final target = owner.groups._transport.routes[_field(item, 'channel')];
        if (target == null ||
            target.dial ||
            !_match(
              _groupProof(target.token, _memberProtocol, pin, _hostRandom),
              _field(item, 'proof'),
            )) {
          throw _invalid;
        }
        route = target;
        await send({'op': 'accepted'});
      case _Stage.issued:
        if (op != 'accepted') throw _invalid;
      default:
        throw _invalid;
    }
    _profiles = true;
    _receipts = owner.onGroupRead != null;
    await _goLive();
  }
}
