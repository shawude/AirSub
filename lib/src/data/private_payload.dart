import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'local_vault.dart';

/// Fixed-size authenticated records keep a large video off the UI heap.
/// Every record includes the message, the full length and its position in
/// the authenticated context. No plaintext is returned before verification.
class PrivatePayload {
  const PrivatePayload(this._vault, this._message);

  final LocalVault _vault;
  final String _message;
  static const block = 128 * 1024;
  static const marker = '.sealed';
  static bool encrypted(String path) =>
      p.basenameWithoutExtension(path).endsWith(marker);

  static int clearLength(int stored) {
    const full = block + LocalVault.overhead;
    final records = (stored + full - 1) ~/ full;
    final n = stored - records * LocalVault.overhead;
    if (n <= 0 || (n + block - 1) ~/ block != records) {
      throw const VaultUnavailable();
    }
    return n;
  }

  String _label(int length, int index) => 'burn/$_message/$length/$index';

  Uint8List encode(Uint8List clear, int length, int offset) {
    if (offset % block != 0 ||
        clear.isEmpty ||
        clear.length != min(block, length - offset)) {
      throw const VaultUnavailable();
    }
    return _vault.seal(clear, _label(length, offset ~/ block));
  }

  Future<Uint8List> readRecord(
    RandomAccessFile input,
    int length,
    int offset,
  ) async {
    if (offset % block != 0 || offset >= length) throw const VaultUnavailable();
    final amount = min(block, length - offset) + LocalVault.overhead;
    final bytes = await input.read(amount);
    if (bytes.length != amount) throw const VaultUnavailable();
    return _vault.unseal(bytes, _label(length, offset ~/ block));
  }

  Future<void> writeBytes(File output, Uint8List data) async {
    if (data.isEmpty) throw const VaultUnavailable();
    if (data.length <= block) {
      await output.writeAsBytes(encode(data, data.length, 0), flush: true);
      return;
    }
    await Isolate.run(() async {
      final writer = await output.open(mode: FileMode.writeOnly);
      try {
        for (int pos = 0; pos < data.length; pos += block) {
          final piece = Uint8List.sublistView(
            data,
            pos,
            min(data.length, pos + block),
          );
          await writer.writeFrom(encode(piece, data.length, pos));
        }
        await writer.flush();
      } finally {
        await writer.close();
      }
    });
  }

  Future<void> sealFile(File source, File output) =>
      Isolate.run(() => _copy(source, output, true));

  /// Output is a new app-private file with no public URI. Only the native
  /// video viewer needs a seekable plaintext file, while the user watches.
  Future<void> playback(File source, File output) =>
      Isolate.run(() => _copy(source, output, false));

  Future<void> _copy(File source, File output, bool protect) async {
    final input = await source.open();
    try {
      final n = await input.length();
      final length = protect ? n : clearLength(n);
      if (length <= 0) throw const VaultUnavailable();
      final sink = await output.open(mode: FileMode.writeOnly);
      try {
        for (int pos = 0; pos < length; pos += block) {
          final plain = protect
              ? await input.read(min(block, length - pos))
              : await readRecord(input, length, pos);
          try {
            await sink.writeFrom(protect ? encode(plain, length, pos) : plain);
          } finally {
            plain.fillRange(0, plain.length, 0);
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
    } finally {
      await input.close();
    }
  }

  Future<Uint8List> readBytes(File input, {required int maximum}) async {
    final length = clearLength(await input.length());
    if (length > maximum) throw const VaultUnavailable();
    if (length > block) return Isolate.run(() => _readBytes(input, length));
    return _readBytes(input, length);
  }

  Future<Uint8List> _readBytes(File source, int length) async {
    final reader = await source.open();
    try {
      if (length <= block) return await readRecord(reader, length, 0);
      final output = Uint8List(length);
      try {
        for (var pos = 0; pos < length; pos += block) {
          final clear = await readRecord(reader, length, pos);
          output.setRange(pos, pos + clear.length, clear);
          clear.fillRange(0, clear.length, 0);
        }
        return output;
      } catch (_) {
        output.fillRange(0, output.length, 0);
        rethrow;
      }
    } finally {
      await reader.close();
    }
  }
}

/// Network frames may arrive in smaller pieces than a storage record.
class PrivatePayloadSink {
  PrivatePayloadSink(this.payload, this.output, this.length);
  final PrivatePayload payload;
  final RandomAccessFile output;
  final int length;
  final _buffer = Uint8List(PrivatePayload.block);
  int _written = 0, _used = 0;
  Future<void> add(Uint8List bytes) async {
    if (_written + _used + bytes.length > length) {
      throw const VaultUnavailable();
    }
    int start = 0;
    while (start < bytes.length) {
      final n = min(PrivatePayload.block - _used, bytes.length - start);
      _buffer.setRange(_used, _used + n, bytes, start);
      _used += n;
      start += n;
      if (_used == PrivatePayload.block || _written + _used == length) {
        final clear = Uint8List.sublistView(_buffer, 0, _used);
        try {
          await output.writeFrom(payload.encode(clear, length, _written));
        } finally {
          clear.fillRange(0, clear.length, 0);
        }
        _written += _used;
        _used = 0;
      }
    }
  }

  void clear() => _buffer.fillRange(0, _buffer.length, 0);
}
