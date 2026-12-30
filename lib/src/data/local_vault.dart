import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart'
    show AEADParameters, AESEngine, GCMBlockCipher, KeyParameter;

/// Only the 32-byte data key crosses this boundary. The OS protects it for
/// the current Windows user or the private Android app installation.
typedef KeyOperation = Future<Uint8List> Function(Uint8List value);

class VaultUnavailable implements Exception {
  const VaultUnavailable();
  @override
  String toString() => '无法解锁受保护的本机数据。原数据已保留。';
}

class LocalVault {
  LocalVault._(this._key);

  static const keyName = 'vault.key';
  static const databaseName = 'history.vault';
  static const _nonceBytes = 12;
  static const _tagBytes = 16;
  static const _version = 1;
  static const overhead = 1 + _nonceBytes + _tagBytes;
  static final Random _random = Random.secure();
  final Uint8List _key;
  bool _disposed = false;

  static Uint8List _fresh(int length) => Uint8List.fromList(
    List<int>.generate(length, (_) => _random.nextInt(256)),
  );

  /// Provision a key exactly once. Do not replace an inaccessible key or
  /// reinitialize an existing store under a different key.
  static Future<LocalVault> open(
    Directory home, {
    required KeyOperation wrap,
    required KeyOperation unwrap,
  }) async {
    await home.create(recursive: true);
    final file = File(p.join(home.path, keyName));
    final lock = await File(p.join(home.path, 'vault.lock'))
        .open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.exclusive);
      if (!await file.exists()) {
        for (final name in [
          databaseName,
          'link/local.vault',
          'link/paired.vault',
        ]) {
          if (await File(p.join(home.path, name)).exists()) {
            throw const VaultUnavailable();
          }
        }
        final raw = _fresh(32);
        Uint8List? opened;
        try {
          final sealed = await wrap(raw);
          if (sealed.length <= 32 || sealed.length > 16384) {
            throw const VaultUnavailable();
          }
          opened = await unwrap(sealed);
          if (opened.length != raw.length) throw const VaultUnavailable();
          for (var i = 0; i < raw.length; ++i) {
            if (raw[i] != opened[i]) throw const VaultUnavailable();
          }
          await atomicWrite(file, sealed);
        } finally {
          raw.fillRange(0, raw.length, 0);
          opened?.fillRange(0, opened.length, 0);
        }
      }
      final len = await file.length();
      if (len <= 32 || len > 16384) throw const VaultUnavailable();
      final key = await unwrap(await file.readAsBytes());
      if (key.length != 32) throw const VaultUnavailable();
      return LocalVault._(key);
    } on VaultUnavailable {
      rethrow;
    } catch (_) {
      throw const VaultUnavailable();
    } finally {
      await lock.close();
    }
  }

  static Future<void> atomicWrite(File target, Uint8List bytes) async {
    final tmp = File('${target.path}.${base64UrlEncode(_fresh(12))}.tmp');
    await tmp.create(exclusive: true);
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(target.path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  GCMBlockCipher _cipher(String purpose, Uint8List nonce, bool encrypt) {
    if (_disposed) throw const VaultUnavailable();
    final aad = utf8.encode('dev.airsub.storage/$_version/$purpose');
    return GCMBlockCipher(AESEngine())..init(
      encrypt,
      AEADParameters(KeyParameter(_key), _tagBytes * 8, nonce, aad),
    );
  }

  /// Each call uses a fresh 96-bit nonce. The authenticated storage purpose
  /// prevents a pairing record from being interpreted as a chat record.
  Uint8List seal(Uint8List clear, String purpose) {
    final nonce = _fresh(_nonceBytes);
    final result = _cipher(purpose, nonce, true).process(clear);
    return Uint8List(1 + _nonceBytes + result.length)
      ..[0] = _version
      ..setRange(1, 1 + _nonceBytes, nonce)
      ..setRange(1 + _nonceBytes, 1 + _nonceBytes + result.length, result);
  }

  Uint8List unseal(Uint8List box, String purpose) {
    if (box.length < 1 + _nonceBytes + _tagBytes || box.first != _version) {
      throw const VaultUnavailable();
    }
    try {
      final nonce = Uint8List.sublistView(box, 1, 1 + _nonceBytes);
      return _cipher(
        purpose,
        nonce,
        false,
      ).process(Uint8List.sublistView(box, 1 + _nonceBytes));
    } catch (_) {
      throw const VaultUnavailable();
    }
  }

  Uint8List sealJson(Object? value, String purpose) {
    final data = utf8.encode(jsonEncode(value));
    try {
      return seal(data, purpose);
    } finally {
      data.fillRange(0, data.length, 0);
    }
  }

  Object? readJson(Uint8List sealed, String purpose) {
    final data = unseal(sealed, purpose);
    try {
      return jsonDecode(utf8.decode(data));
    } finally {
      data.fillRange(0, data.length, 0);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _key.fillRange(0, _key.length, 0);
  }
}
