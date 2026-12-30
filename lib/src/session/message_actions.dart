part of '../controller.dart';

extension PrivateActions on TransferController {
  bool canSeal(Entry e) =>
      e.mine &&
      !e.ephemeral &&
      belongsToPeer(e) &&
      e.delivery == Delivery.sent &&
      (e.text != null ||
          (e.fileName != null && isPrivateMediaName(e.fileName!)));

  Future<void> seal(Entry e, int seconds) {
    if (!canSeal(e)) throw const LanException('仅支持把自己发出的文字、图片或视频设为阅后即焚');
    _requireActions(e);
    return _convert(e, seconds, inform: true);
  }

  Future<void> _convert(Entry e, int seconds, {required bool inform}) {
    if (!_live(e) || e.ephemeral || e.mine != inform) return Future.value();
    if (seconds < 5 || seconds > 60) throw const FormatException('请选择 5～60 秒');
    return _sealing.putIfAbsent(
      e.id,
      () =>
          Future<void>.microtask(() async {
            if (!_live(e)) return;
            final text = e.text;
            File? copy;
            var committed = false;
            try {
              if (text != null) {
                copy = await _privateFile('.txt');
                await _storeText(e.id, copy, text);
              } else if (e.path != null && (e.picture || e.video)) {
                copy = await _mediaCopy(e.id, e.path!, name: e.fileName);
              } else {
                throw const FormatException('只支持文字、图片或视频');
              }
              if (!_live(e)) return;
              final next = Entry(
                id: e.id,
                mine: e.mine,
                date: e.date,
                storedAt: e.storedAt,
                peerKey: e.peerKey,
                replyTo: e.replyTo,
                canReceipt: true,
                path: copy.path,
                size: e.size,
                imageOnly: e.picture,
                videoOnly: e.video,
                burnSeconds: seconds,
              );
              if (inform) {
                final r = Receipt(
                  e.id,
                  e.peerKey!,
                  'seal:$seconds',
                  DateTime.now(),
                );
                await library.changeWithReceipt(next, r);
                _pending[e.id] = r;
              } else {
                await library.save(next);
              }
              committed = true;
              final records = _records(e);
              final index = records.indexOf(e);
              if (index < 0) return;
              records[index] = next;
              alerts.withdraw(e);
              onSealing?.call(e);
              _refresh();
              if (inform) unawaited(_flushReceipts());
              // Only retire the Android copy we made for the normal message.
              // Downloads and user-selected original files remain the user's files.
              if (!desktop &&
                  e.mine &&
                  e.path != null &&
                  p.isWithin(p.join(home.path, 'outbox', e.id), e.path!)) {
                try {
                  await File(e.path!).delete();
                } on FileSystemException {
                  /* Already moved. */
                }
              }
            } on FormatException {
              if (inform || text != null) rethrow;
              // A missing receiver attachment cannot be sealed. Only retire
              // its stale local reference; never request a bilateral deletion.
              await _deleteRecord(e, false);
            } finally {
              if (!committed && copy != null && await copy.exists()) {
                await copy.delete();
              }
            }
          }).whenComplete(() {
            _sealing.remove(e.id);
          }),
    );
  }

  Future<bool> _validateBurnMedia(String source, {String? name}) async {
    final image = await isBurnImageFile(source, name: name);
    final video = !image && await isBurnVideoFile(source, name: name);
    if (!image && !video) {
      throw const FormatException('阅后模式只支持图片（32 MB 以内）和视频（512 MB 以内）');
    }
    if (video && link.online && !link.supportsBurnVideo) {
      throw const LanException('请更新另一台设备后发送阅后视频');
    }
    return image;
  }

  Future<File> _mediaCopy(String id, String source, {String? name}) async {
    await _validateBurnMedia(source, name: name);
    final result = await _privateFile(
      p.extension(name ?? source).toLowerCase(),
    );
    try {
      if (vault == null) return await File(source).copy(result.path);
      await PrivatePayload(vault!, id).sealFile(File(source), result);
      return result;
    } catch (_) {
      if (await result.exists()) await result.delete();
      rethrow;
    }
  }

  /// A sender's preview is local only. It never creates an opened receipt.
  Future<Uint8List?> previewOwn(Entry e) async {
    if (!foreground ||
        !e.mine ||
        !e.ephemeral ||
        e.videoOnly ||
        !belongsToPeer(e) ||
        !_live(e) ||
        e.path == null ||
        !p.isWithin(_burnDir.path, e.path!)) {
      return null;
    }
    final bytes = await _readPrivate(e);
    if (!foreground || !_live(e)) {
      bytes.fillRange(0, bytes.length, 0);
      return null;
    }
    return bytes;
  }

  /// Keep large payloads off the Dart heap. Only the in-app texture player
  /// receives the private path, and the file is deleted at expiry.
  Future<String?> openVideo(Entry e) async {
    final path = e.path;
    if (!foreground ||
        !e.ephemeral ||
        !e.videoOnly ||
        !belongsToPeer(e) ||
        path == null ||
        !p.isWithin(_burnDir.path, path) ||
        !_live(e) ||
        (!e.mine && e.readAt != null) ||
        !_opening.add(e.id)) {
      return null;
    }
    File? temporary;
    bool active() =>
        foreground && _live(e) && !_abandoned.contains(e) && belongsToPeer(e);
    try {
      if (!await File(path).exists()) {
        await destroy(e);
        return null;
      }
      if (!active()) return null;
      final key = vault;
      if (key != null) {
        if (!PrivatePayload.encrypted(path)) throw const VaultUnavailable();
        final running = _playback[e];
        if (running != null) return running.path;
        temporary = await _privateFile(p.extension(path), playback: true);
        await PrivatePayload(key, e.id).playback(File(path), temporary);
        if (!active()) return null;
      }
      if (!e.mine) {
        await _readOrOpen(e, 'opened', DateTime.now());
        if (e.readAt == null || !active()) {
          if (e.readAt != null) await destroy(e);
          return null;
        }
        _arm(e);
      }
      if (temporary == null) return path;
      _playback[e] = temporary;
      final result = temporary.path;
      temporary = null;
      return result;
    } finally {
      _opening.remove(e.id);
      _abandoned.remove(e);
      if (temporary != null) await _removePlayback(temporary);
    }
  }
}
