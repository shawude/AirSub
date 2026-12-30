part of 'controller.dart';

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

  Future<File> _privateFile(String extension) async {
    final folder = await _burnDir.create(recursive: true);
    return File(p.join(folder.path, '${newId()}$extension'))
        .create(exclusive: true);
  }

  Future<void> _discardPayload(Entry e) async {
    final path = e.path;
    if (!e.ephemeral || path == null || !p.isWithin(_burnDir.path, path)) {
      return;
    }
    if (e.videoOnly) await releaseVideo?.call(e);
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
        e.peerKey != link.peerKey) {
      return;
    }
    final receipt = Receipt(e.id, e.peerKey!, type, now);
    e.readAt = now;
    try {
      await library.changeWithReceipt(e, receipt);
    } catch (_) {
      e.readAt = null;
      rethrow;
    }
    if (!_live(e)) return;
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
    if (_closed || _pending.isEmpty || !link.supportsReceipts) return null;
    return _pending.values
        .where(
          (r) =>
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
        if (receipt.peer == link.peerKey) {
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
    final e = messages.lastWhereOrNull((m) => m.id == id);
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
      final payload = await File(e.path!).readAsBytes();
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
    if (seconds < 5 || seconds > 60) throw const FormatException('请选择 5～60 秒');
    if (!link.paired || link.peerKey == null) {
      throw const LanException('需要先完成配对');
    }
    if (link.online && !link.supportsBurn) {
      throw const LanException('对端版本不支持阅后即焚，请更新对端');
    }
  }

  Future<void> enqueueBurnText(String content, {int seconds = 10}) async {
    _checkBurn(seconds);
    final text = content.trim();
    if (text.isEmpty) throw const FormatException('请输入文字');
    if (utf8.encode(text).length > 60000) {
      throw const FormatException('文字过长，请分次发送');
    }
    final key = link.peerKey;
    final parent = replyTo;
    final file = await _privateFile('.txt');
    try {
      await file.writeAsString(text, flush: true);
      await _queue(
        Entry(
          id: newId(),
          replyTo: parent,
          date: DateTime.now(),
          mine: true,
          path: file.path,
          peerKey: key,
          burnSeconds: seconds,
          delivery: Delivery.queued,
        ),
      );
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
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
    try {
      await file.writeAsBytes(png, flush: true);
      await _queue(
        Entry(
          id: newId(),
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
      );
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }
  }
}
