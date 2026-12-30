part of '../controller.dart';

/// Delivery, reading and destruction are separate, idempotent events. Receipt
/// processing must not wait for a second reply while servicing a network frame.
extension MessageLifecycle on TransferController {
  Directory get _burnDir => Directory(p.join(home.path, 'burn'));

  Future<void> _restoreLifecycle() async {
    for (final receipt in await library.pendingReceipts()) {
      _pending[receipt.id] = receipt;
      if (receipt.type == 'burned' || receipt.type == 'deleted') {
        _seen.add(receipt.id);
      }
    }
    for (final e in List.of(_allMessages)) {
      if (!e.ephemeral) continue;
      if (e.readAt != null) {
        // A viewer interrupted by process exit may never be reopened.
        if (!e.mine || !e.expiresAt!.isAfter(DateTime.now())) {
          await destroy(e, inform: !e.mine);
        } else {
          _arm(e);
        }
      } else if (e.mine && e.delivery == Delivery.sent && e.path == null) {
        // Versions before inline previews discarded the sender copy on ACK.
        continue;
      } else if (e.path == null || !await File(e.path!).exists()) {
        await destroy(e);
      }
      if (vault != null &&
          _live(e) &&
          e.path != null &&
          !PrivatePayload.encrypted(e.path!)) {
        final previous = File(e.path!);
        if (previous.parent.path != _burnDir.path) {
          throw const VaultUnavailable();
        }
        final next = await _privateFile(p.extension(previous.path));
        await PrivatePayload(vault!, e.id).sealFile(previous, next);
        if (!_live(e)) {
          await next.delete();
          continue;
        }
        e.path = next.path;
        await library.save(e);
        await previous.delete();
      }
    }
    // Only this private directory is owned by the expiring-message feature.
    // The picker source, public Downloads and normal chat files stay intact.
    if (await _burnDir.exists()) {
      final referenced = _allMessages
          .where((e) => e.ephemeral)
          .map((e) => e.path)
          .toSet();
      await for (final f in _burnDir.list(followLinks: false)) {
        if (f is File && !referenced.contains(f.path)) {
          try {
            await f.delete();
          } on FileSystemException {
            /* Recheck next launch. */
          }
        }
      }
    }
  }

  Future<File> _privateFile(String extension, {bool playback = false}) async {
    final folder = await _burnDir.create(recursive: true);
    final marker = playback || vault == null ? '' : PrivatePayload.marker;
    return File(p.join(folder.path, '${newId()}$marker$extension'))
        .create(exclusive: true);
  }

  Future<void> _storeBytes(String id, File target, Uint8List bytes) async {
    final key = vault;
    if (key == null) {
      await target.writeAsBytes(bytes, flush: true);
    } else {
      await PrivatePayload(key, id).writeBytes(target, bytes);
    }
  }

  Future<void> _storeText(String id, File target, String text) async {
    final data = utf8.encode(text);
    try {
      await _storeBytes(id, target, data);
    } finally {
      data.fillRange(0, data.length, 0);
    }
  }

  Future<Uint8List> _readPrivate(Entry entry) async {
    final f = File(entry.path!);
    if (!entry.ephemeral || f.parent.path != _burnDir.path) {
      throw const VaultUnavailable();
    }
    final key = vault;
    if (key == null) return f.readAsBytes();
    if (!PrivatePayload.encrypted(f.path)) throw const VaultUnavailable();
    return PrivatePayload(
      key,
      entry.id,
    ).readBytes(f, maximum: entry.imageOnly ? 32 * 1024 * 1024 : 1024 * 1024);
  }

  Future<String> _readPrivateText(Entry entry) async {
    final data = await _readPrivate(entry);
    try {
      return utf8.decode(data);
    } finally {
      data.fillRange(0, data.length, 0);
    }
  }

  Future<void> _removePlayback(File file) async {
    if (file.parent.path != _burnDir.path ||
        PrivatePayload.encrypted(file.path)) {
      return;
    }
    for (int attempt = 0; attempt < 5; attempt++) {
      try {
        await file.delete();
        return;
      } on PathNotFoundException {
        return;
      } on FileSystemException {
        await Future<void>.delayed(Duration(milliseconds: 80 * (attempt + 1)));
      }
    }
    onNotice?.call('播放临时文件将在下次启动时清理');
  }

  Future<void> closeVideo(Entry e) => _releasingVideo.putIfAbsent(
    e,
    () => _finishVideo(e).whenComplete(() {
      _releasingVideo.remove(e);
    }),
  );

  Future<void> _finishVideo(Entry e) async {
    if (_opening.contains(e.id)) _abandoned.add(e);
    final temporary = _playback.remove(e);
    await releaseVideo?.call(e);
    if (temporary != null) await _removePlayback(temporary);
  }

  Future<void> _discardPayload(Entry e) async {
    final path = e.path;
    if (!e.ephemeral || path == null || !p.isWithin(_burnDir.path, path)) {
      return;
    }
    if (e.videoOnly) await closeVideo(e);
    final f = File(path);
    try {
      if (e.videoOnly) {
        // A platform texture may be relinquishing the last file handle.
        for (var attempt = 0; ; attempt++) {
          try {
            await f.delete();
            break;
          } on PathNotFoundException {
            break;
          } on FileSystemException {
            if (attempt >= 4) rethrow;
            await Future<void>.delayed(
              Duration(milliseconds: 80 * (attempt + 1)),
            );
          }
        }
      } else {
        await f.delete();
      }
    } on PathNotFoundException {
      /* Already discarded. */
    }
    e.path = null;
  }

  Future<void> _readOrOpen(Entry e, String type, DateTime now) async {
    if (e.mine ||
        e.readAt != null ||
        !_live(e) ||
        e.peerKey == null ||
        e.peerKey != chatKey) {
      return;
    }
    final receipt = Receipt(
      e.id,
      e.peerKey!,
      type,
      now,
      member: e.group?.author,
    );
    e.readAt = now;
    try {
      await library.changeWithReceipt(e, receipt);
    } catch (_) {
      e.readAt = null;
      rethrow;
    }
    if (!_live(e)) return;
    alerts.withdraw(e);
    _pending[e.id] = receipt;
    _refresh();
    unawaited(_flushReceipts());
  }

  Future<void> markVisible(Entry e) async {
    if (!foreground || !e.unread || e.ephemeral || _sealing.containsKey(e.id)) {
      return;
    }
    await _readOrOpen(e, 'read', DateTime.now());
  }

  Receipt? get _nextReceipt {
    if (_closed || _pending.isEmpty) return null;
    return _pending.values
        .where(
          (r) => r.member != null
              ? link.groups.online(r.peer, r.member!)
              : link.supportsReceipts &&
                    r.peer == link.peerKey &&
                    (r.type == 'read' ||
                        r.type == 'opened' ||
                        r.type == 'burned' ||
                        link.supportsActions),
        )
        .firstOrNull;
  }

  Future<void> _flushReceipts() async {
    if (_flushing || _nextReceipt == null) {
      return;
    }
    _flushing = true;
    _retryReceipt?.cancel();
    try {
      while (true) {
        final receipt = _nextReceipt;
        if (receipt == null) break;
        if (receipt.member case final target?) {
          await link.groups.markRead(
            receipt.peer,
            target,
            receipt.id,
            receipt.at,
          );
        } else if (receipt.peer == link.peerKey) {
          await link.sendReceipt(receipt.id, receipt.type, receipt.at);
        }
        if (_closed) return;
        if (identical(_pending[receipt.id], receipt)) {
          await library.completeReceipt(receipt);
          if (identical(_pending[receipt.id], receipt)) {
            _pending.remove(receipt.id);
          }
        }
      }
    } catch (_) {
      // A reconnect or the short retry below replays unacknowledged events.
    } finally {
      _flushing = false;
      if (_nextReceipt != null) {
        _retryReceipt = Timer(const Duration(seconds: 3), _flushReceipts);
      }
    }
  }

  Future<void> _handleReceipt(String id, String type, DateTime at) async {
    final e = _thread(link.peerKey).lastWhereOrNull((m) => m.id == id);
    if (e == null ||
        !_live(e) ||
        e.peerKey != link.peerKey ||
        e.peerKey == null) {
      return;
    }
    if (type.startsWith('seal:')) {
      final duration = int.tryParse(type.substring(5));
      if (duration != null && !e.mine && !e.ephemeral) {
        await _convert(e, duration, inform: false);
      }
      return;
    }
    if (type == 'deleted') {
      await delete(e);
      return;
    }
    if (type == 'burned') {
      if (e.ephemeral) await destroy(e, inform: false);
      return;
    }
    if (!e.mine || e.readAt != null) return;
    if ((type == 'read' && !e.ephemeral) || (type == 'opened' && e.ephemeral)) {
      final now = DateTime.now();
      final old = e.delivery;
      // A slow receiver clock must not make an opened message expire
      // immediately. The receiver's burned event is authoritative.
      e.readAt = at.isAfter(now) || (e.ephemeral && at.isBefore(e.date))
          ? now
          : at;
      e.delivery = Delivery.sent;
      try {
        if (e.ephemeral) {
          if (!e.expiresAt!.isAfter(now)) {
            await destroy(e, inform: false);
            return;
          }
        }
        if (_live(e)) await library.save(e);
        if (e.ephemeral && _live(e)) _arm(e);
      } catch (_) {
        e.readAt = null;
        e.delivery = old;
        rethrow;
      }
      _refresh();
    }
  }

  void _arm(Entry e) {
    _expiry.remove(e.id)?.cancel();
    final left = e.expiresAt!.difference(DateTime.now());
    _expiry[e.id] = Timer(
      left.isNegative ? Duration.zero : left,
      () => destroy(e, inform: !e.mine),
    );
  }

  /// Opens an incoming text or photo exactly once. Does not expose content
  /// through Entry, clipboard history, OS notifications or the mixed library.
  Future<Uint8List?> openOnce(Entry e) async {
    if (!foreground ||
        e.videoOnly ||
        e.mine ||
        !e.ephemeral ||
        e.readAt != null ||
        e.path == null ||
        e.peerKey == null ||
        e.peerKey != link.peerKey ||
        !_live(e) ||
        !_opening.add(e.id)) {
      return null;
    }
    try {
      final payload = await _readPrivate(e);
      if (!foreground || !_live(e) || e.peerKey != link.peerKey) {
        payload.fillRange(0, payload.length, 0);
        return null;
      }
      await _discardPayload(e);
      await _readOrOpen(e, 'opened', DateTime.now());
      if (e.readAt == null || !_live(e)) {
        payload.fillRange(0, payload.length, 0);
        return null;
      }
      _arm(e);
      return payload;
    } catch (_) {
      await destroy(e);
      rethrow;
    } finally {
      _opening.remove(e.id);
    }
  }

  Future<void> destroy(Entry e, {bool inform = true}) {
    if (!e.ephemeral || !_records(e).contains(e)) return Future.value();
    return _removeOnce(e, () => _destroy(e, inform));
  }

  Future<void> _destroy(Entry e, bool inform) async {
    if (e.delivery == Delivery.sending) link.cancel(e.id);
    _expiry.remove(e.id)?.cancel();
    try {
      final key = e.peerKey;
      if (inform && key != null) {
        final r = Receipt(e.id, key, 'burned', DateTime.now());
        await library.changeWithReceipt(e, r, remove: true);
        _pending[e.id] = r;
        unawaited(_flushReceipts());
      } else {
        await library.remove(e);
      }
      _remove(e);
      _refresh();
    } finally {
      try {
        await _discardPayload(e);
      } on FileSystemException {
        onNotice?.call('临时文件未能清理，重新启动时会再试。');
      }
    }
  }

  void _checkBurn(int seconds) {
    if (_groupSelected) throw const LanException('阅后即焚仅用于私聊');
    if (seconds < 5 || seconds > 60) throw const FormatException('请选择 5～60 秒');
    if (!link.paired || link.peerKey == null) {
      throw const LanException('需要先完成配对');
    }
    if (link.online && !link.supportsBurn) {
      throw const LanException('对端版本不支持阅后即焚，请更新对端');
    }
  }

  Future<void> enqueueBurnImage(Uint8List png, {int seconds = 10}) async {
    _checkBurn(seconds);
    if (png.isEmpty || png.length > 32 * 1024 * 1024) {
      throw const FormatException('请使用不超过 32 MB 的图片');
    }
    final key = link.peerKey;
    final parent = replyTo;
    final file = await _privateFile('.png');
    final id = newId();
    try {
      await _storeBytes(id, file, png);
      await _queueAll([
        Entry(
          id: id,
          replyTo: parent,
          date: DateTime.now(),
          mine: true,
          path: file.path,
          peerKey: key,
          burnSeconds: seconds,
          imageOnly: true,
          size: png.length,
          delivery: Delivery.queued,
        ),
      ]);
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }
  }
}
