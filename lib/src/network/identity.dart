part of 'lan_link.dart';

String _pin(X509Certificate certificate) =>
    sha256.convert(certificate.der).toString();

String _random([int bytes = 32]) {
  final rng = Random.secure();
  return base64UrlEncode(List.generate(bytes, (_) => rng.nextInt(256)));
}

String _hash(String data) => sha256.convert(utf8.encode(data)).toString();

String _proof(String key, String pin, String challenge) => Hmac(
  sha256,
  base64Url.decode(key),
).convert(utf8.encode('airsub/1/auth|$pin|$challenge')).toString();

bool _match(String expected, String received) {
  if (expected.length != received.length) return false;
  var diff = 0;
  for (var i = 0; i < expected.length; i++) {
    diff |= expected.codeUnitAt(i) ^ received.codeUnitAt(i);
  }
  return diff == 0;
}

/// Public pairing metadata only. The opaque key is the same local queue
/// identifier used by LanLink.peerKey, never the pairing credential.
class PairedDevice {
  const PairedDevice._(this.key, this.name, this.ip, this.avatar);
  final String key, name, ip;
  final Uint8List? avatar;
}

class _Peer {
  _Peer(this.name, this.ip, this.pin, this.key, this.avatar);
  final Uint8List? avatar;
  late final String queueId = _hash('airsub/1/queue|$key');
  final String name, ip, pin, key;
  late final PairedDevice device = PairedDevice._(queueId, name, ip, avatar);

  factory _Peer.fromJson(Map<String, dynamic> data) => _Peer(
    data['name'] as String,
    data['ip'] as String,
    data['pin'] as String,
    data['key'] as String,
    _readAvatar(data['avatar']),
  );

  Map<String, String> toJson() => {
    'name': name,
    'ip': ip,
    'pin': pin,
    'key': key,
    if (avatar != null) 'avatar': base64Encode(avatar!),
  };
}

class _Identity {
  const _Identity(this.context, this.pin);
  final SecurityContext context;
  final String pin;
}

Map<String, String> _generatePem() {
  final pair = CryptoUtils.generateEcKeyPair();
  final private = pair.privateKey as ECPrivateKey;
  final public = pair.publicKey as ECPublicKey;
  final request = X509Utils.generateEccCsrPem(
    {'CN': 'AirSub'},
    private,
    public,
  );
  return {
    'key': CryptoUtils.encodeEcPrivateKeyToPem(private),
    'certificate': X509Utils.generateSelfSignedCertificate(
      private,
      request,
      3650,
      notBefore: DateTime.now().toUtc().subtract(const Duration(days: 1)),
    ),
  };
}

/// Credentials live under the application-private data directory, never
/// under the receive directory or the user's exported conversation history.
class _Store {
  _Store(this.folder);
  final Directory folder;
  File get _credentials => File(p.join(folder.path, 'paired.json'));

  Future<void> _save(File file, Map<String, Object> data) async {
    final tmp = File('${file.path}.${_random(12)}.tmp');
    try {
      await tmp.writeAsString(jsonEncode(data), flush: true);
      await tmp.rename(file.path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  Future<_Identity> identity() async {
    final file = File(p.join(folder.path, 'local.json'));
    final Map<String, dynamic> data;
    if (await file.exists()) {
      data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    } else {
      final pem = await Isolate.run(_generatePem);
      await _save(file, pem);
      data = pem;
    }
    final cert = data['certificate'] as String;
    final ctx = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(cert))
      ..usePrivateKeyBytes(utf8.encode(data['key'] as String));
    final bytes = CryptoUtils.getBytesFromPEMString(cert);
    return _Identity(ctx, sha256.convert(bytes).toString());
  }

  // Serialize trust changes. If the user forgets a device while the last
  // pairing write is still pending, the removal must happen afterwards.
  Future<void> _pending = Future<void>.value();

  Future<void> _change(Future<void> Function() operation) {
    final done = _pending.then((_) => operation());
    _pending = done.catchError((Object _) {});
    return done;
  }

  // The selected record stays in its v1 shape. When adding a new device
  // the top-level record is absent and the saved pairings remain intact.
  Map<String, _Peer> _known = {};
  String? _selected;
  bool _loaded = false;
  _Peer? get selected => _known[_selected];
  List<PairedDevice> get devices =>
      List.unmodifiable(_known.values.map((p) => p.device));
  bool hasKey(String key) => _known.containsKey(key);
  bool hasHost(String pin) => _known.values.any((peer) => peer.pin == pin);

  Future<void> loadPeers() => _change(() async {
    if (_loaded) return;
    if (await _credentials.exists()) {
      final data =
          jsonDecode(await _credentials.readAsString()) as Map<String, dynamic>;
      final primary = data.containsKey('key') ? _Peer.fromJson(data) : null;
      final records = <String, _Peer>{};
      if (primary != null) records[primary.queueId] = primary;
      final others = data['saved'] as List<dynamic>? ?? const [];
      for (final row in others) {
        final peer = _Peer.fromJson(row as Map<String, dynamic>);
        records.putIfAbsent(peer.queueId, () => peer);
      }
      if (records.isEmpty) throw const FormatException('配对记录无效');
      _known = records;
      _selected = primary?.queueId;
    }
    _loaded = true;
  });

  Future<void> _persist(Map<String, _Peer> next, String? current) async {
    if (current != null && !next.containsKey(current)) {
      throw const LanException('设备尚未配对');
    }
    if (next.isEmpty) {
      if (await _credentials.exists()) await _credentials.delete();
    } else {
      final others = [
        for (final entry in next.entries)
          if (entry.key != current) entry.value.toJson(),
      ];
      await _save(_credentials, {
        if (current != null) ...next[current]!.toJson(),
        if (others.isNotEmpty) 'saved': others,
      });
    }
    _known = next;
    _selected = current;
  }

  Future<void> select(String? key, {required bool forget}) => _change(() async {
    final next = {..._known};
    if (forget) next.remove(_selected);
    await _persist(next, key);
  });

  Future<void> savePeer(_Peer peer) => _change(() async {
    if (_selected != null && _selected != peer.queueId) {
      throw const LanException('当前已选择其他设备');
    }
    await _persist({..._known, peer.queueId: peer}, peer.queueId);
  });
}
