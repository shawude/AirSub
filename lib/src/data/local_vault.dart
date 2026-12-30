import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:cryptography/cryptography.dart'
    show Mac, SecretBox, SecretKeyData;
import 'package:cryptography/dart.dart' show DartAesGcm;

/// Only the 32-byte data key crosses this boundary. The OS protects it for
/// the current Windows user or the private Android or iOS installation.
typedef KeyOperation = Future<Uint8List> Function(Uint8List value);

class VaultUnavailable implements Exception {
  const VaultUnavailable();
  @override
  String toString() => '无法解锁受保护的本机数据。原数据已保留。';
}

class LocalVault {
  LocalVault._(Uint8List key) : _key = SecretKeyData(key);

  static const keyName = 'vault.key';
  static const databaseName = 'history.vault';
  static const _nonceBytes = 12;
  static const _tagBytes = 16;
  static const _version = 1;
  static const overhead = 1 + _nonceBytes + _tagBytes;
  static final Random _random = Random.secure();
  static final _aes = DartAesGcm(secretKeyLength: 32, nonceLength: _nonceBytes);
  final SecretKeyData _key;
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
          'link/groups.vault',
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
          // Flutter may return a read-only platform-message buffer. Wipe
          // an owned copy, never mutate the native transport's view.
          opened = Uint8List.fromList(await unwrap(sealed));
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
      final key = Uint8List.fromList(await unwrap(await file.readAsBytes()));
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

  Uint8List _domain(String purpose) {
    if (_disposed) throw const VaultUnavailable();
    return utf8.encode('dev.airsub.storage/$_version/$purpose');
  }

  /// Each record uses a new 96-bit nonce. The storage purpose is authenticated
  /// so a pairing record cannot be decoded as a database entry.
  Uint8List seal(Uint8List clear, String purpose) {
    final aad = _domain(purpose);
    final box = _aes.encryptSync(
      clear,
      secretKeyData: _key,
      nonce: _fresh(_nonceBytes),
      aad: aad,
    );
    final result = Uint8List(overhead + clear.length);
    result[0] = _version;
    result.setRange(1, 1 + _nonceBytes, box.nonce);
    result.setRange(1 + _nonceBytes, result.length - _tagBytes, box.cipherText);
    result.setRange(result.length - _tagBytes, result.length, box.mac.bytes);
    return result;
  }

  Uint8List unseal(Uint8List box, String purpose) {
    if (box.length < overhead || box.first != _version) {
      throw const VaultUnavailable();
    }
    try {
      final end = box.length - _tagBytes;
      final cipher = SecretBox(
        Uint8List.sublistView(box, 1 + _nonceBytes, end),
        nonce: Uint8List.sublistView(box, 1, 1 + _nonceBytes),
        mac: Mac(Uint8List.sublistView(box, end)),
      );
      final plain = _aes.decryptSync(
        cipher,
        secretKeyData: _key,
        aad: _domain(purpose),
      );
      return plain is Uint8List ? plain : Uint8List.fromList(plain);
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
    _key.destroy();
  }
}
