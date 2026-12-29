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

class _Peer {
  _Peer(this.name, this.ip, this.pin, this.key, this.avatar);
  final Uint8List? avatar;
  late final String queueId = _hash('airsub/1/queue|$key');
  final String name, ip, pin, key;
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

  Future<void> _save(File file, Map<String, String> data) async {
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

  Future<_Peer?> loadPeer() async {
    await _pending;
    if (!await _credentials.exists()) return null;
    final data =
        jsonDecode(await _credentials.readAsString()) as Map<String, dynamic>;
    return _Peer(
      data['name'] as String,
      data['ip'] as String,
      data['pin'] as String,
      data['key'] as String,
      _readAvatar(data['avatar']),
    );
  }

  Future<void> savePeer(_Peer peer) => _change(
    () => _save(_credentials, {
      'name': peer.name,
      'ip': peer.ip,
      'pin': peer.pin,
      'key': peer.key,
      if (peer.avatar != null) 'avatar': base64Encode(peer.avatar!),
    }),
  );

  Future<void> clearPeer() => _change(() async {
    if (await _credentials.exists()) await _credentials.delete();
  });
}
