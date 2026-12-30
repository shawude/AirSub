part of '../controller.dart';

extension GroupConversations on TransferController {
  List<LanGroup> get groups => link.groups.list;
  LanGroup? get currentGroup =>
      _groupSelected ? link.groups.find(chatKey) : null;
  bool get hasChat => _groupSelected ? currentGroup != null : link.paired;
  bool get chatOnline => _groupSelected
      ? currentGroup != null && link.groups.onlineCount(currentGroup!) > 0
      : link.online;
  bool hasConversation(String key) =>
      _groupVersions.containsKey(key) ||
      link.pairedDevices.any((device) => device.key == key);

  String groupStatus(LanGroup group) {
    final count = group.members.length;
    if (paused || !link.running) return '$count 名成员 · 已暂停';
    final online = link.groups.onlineCount(group) + 1;
    return '$count 名成员 · $online 人在线';
  }

  String authorOf(Entry entry) {
    if (entry.mine) return '我';
    final meta = entry.group;
    if (meta == null) return '对方';
    final member = link.groups.find(entry.peerKey)?.member(meta.author);
    return member == null ? meta.authorName : link.groups.nameOf(member);
  }

  Uint8List? avatarOf(Entry entry) {
    if (entry.mine) return avatar;
    if (entry.group == null) return peerAvatar;
    final member = link.groups.find(entry.peerKey)?.member(entry.group!.author);
    return member == null ? null : link.groups.avatarOf(member);
  }

  Future<void> selectChat(String? key) async {
    if (key == null || !_groupVersions.containsKey(key)) {
      return selectDevice(key);
    }
    if (clearing || switching || chatKey == key || _closing != null) return;
    switching = true;
    _refresh();
    try {
      await savePrefs();
      await Future.wait(_sealing.values.toList());
      // Leave add-device mode without initiating any new pairing. Private
      // traffic keeps its own selected key even while a group is on screen.
      if (!link.paired && link.pairedDevices.isNotEmpty) {
        await link.selectPeer(link.pairedDevices.first.key);
      }
      if (link.groups.find(key) == null) throw const LanException('群聊已结束');
      _activateChat(key, group: true);
      await savePrefs();
    } finally {
      switching = false;
      _refresh();
      if (link.online) unawaited(_drain());
      unawaited(_flushReceipts());
      _drainGroups();
    }
  }

  Future<LanGroup> createGroup(String title, Iterable<String> devices) async {
    _checkGroupAction();
    final room = await link.groups.create(title, devices);
    await selectChat(room.key);
    return room;
  }

  Future<void> editGroup(
    String key, {
    String? name,
    Iterable<String> invite = const [],
    String? remove,
  }) {
    _checkGroupAction();
    return link.groups.edit(key, name: name, invite: invite, remove: remove);
  }

  Future<void> leaveGroup(String key) async {
    _checkGroupAction();
    await link.groups.leave(key);
    await savePrefs();
  }

  void _checkGroupAction() {
    if (!ready || _closing != null || switching || clearing || _preparing > 0) {
      throw const LanException('请稍后再试');
    }
  }

  void _groupsChanged() {
    if (_closed) return;
    final next = {for (final room in groups) room.key: room.revision};
    final departed = _groupVersions.keys.toSet().difference(next.keys.toSet());
    final added = next.keys.toSet().difference(_groupVersions.keys.toSet());
    final revised = next.entries.any((e) => _groupVersions[e.key] != e.value);
    _groupVersions
      ..clear()
      ..addAll(next);
    for (final key in departed) {
      if (_chatKey == key) {
        draft = '';
        _activateChat(link.peerKey);
      }
      onGroupRetired?.call(key);
      _drafts.remove(key);
      _incoming.remove(key);
      alerts.clear(key);
    }
    for (final key in added) {
      final room = link.groups.find(key)!;
      if (!room.isOwner && ready) {
        if (foreground) {
          onNotice?.call('已加入群聊「${room.name}」');
        } else if (notifications) {
          unawaited(
            _notificationCall('notify', {
              'peer': key,
              'title': '同频',
              'body': '已加入新的群聊',
            }),
          );
        }
      }
    }
    if (departed.isNotEmpty) unawaited(savePrefs());
    if (ready && !clearing && _closing == null) {
      if (revised || departed.isNotEmpty) {
        _trackGroupUpdate(_reconcileGroupQueues());
      }
      _drainGroups();
      unawaited(_flushReceipts());
      unawaited(syncBackground());
    }
    _refresh();
  }

  void _trackGroupUpdate(Future<void> job) {
    _groupUpdates.add(job);
    unawaited(
      job
          .catchError((Object error) {
            systemLog.failure(
              LogEvent.storage,
              error,
              prompt: true,
              throttle: true,
            );
          })
          .whenComplete(() => _groupUpdates.remove(job)),
    );
  }

  Future<void> _reconcileGroupQueues() async {
    final changed = <Entry>[];
    for (final entry in _allMessages) {
      final meta = entry.group;
      if (meta == null ||
          !entry.mine ||
          entry.delivery == Delivery.sent ||
          _removals.containsKey(entry.id)) {
        continue;
      }
      final room = link.groups.find(entry.peerKey);
      var modified = false;
      for (final id in meta.recipients.keys) {
        if (room?.member(id) != null ||
            meta.recipients[id] == MemberDelivery.left) {
          continue;
        }
        if (meta.recipients[id] == MemberDelivery.queued ||
            meta.recipients[id] == MemberDelivery.failed) {
          meta.recipients[id] = MemberDelivery.left;
          modified = true;
        }
      }
      if (modified) {
        _updateDelivery(entry);
        changed.add(entry);
      }
    }
    if (changed.isNotEmpty) await library.saveBatch(changed);
    for (final r in _pending.values.toList()) {
      if (r.member == null ||
          link.groups.find(r.peer)?.member(r.member!) != null) {
        continue;
      }
      await library.completeReceipt(r);
      if (identical(_pending[r.id], r)) _pending.remove(r.id);
    }
  }

  Future<void> _receiveGroup(
    String key,
    String sender,
    LanMessage message,
  ) async {
    final room = link.groups.find(key);
    final author = room?.member(sender);
    if (room == null ||
        author == null ||
        sender == room.me ||
        message.burnSeconds != 0) {
      throw const LanException('群聊成员已变更');
    }
    await _receive(message, room: room, author: author);
  }

  Future<void> _groupRead(
    String key,
    String member,
    String id,
    DateTime at,
  ) async {
    final entry = _threads[key]?.lastWhereOrNull((e) => e.mine && e.id == id);
    if (entry == null ||
        !_live(entry) ||
        entry.group == null ||
        link.groups.find(key)?.member(member) == null) {
      return;
    }
    final delivery = entry.group!;
    final previous = delivery.recipients[member];
    if (previous == null ||
        previous == MemberDelivery.read ||
        previous == MemberDelivery.left) {
      return;
    }
    delivery.recipients[member] = MemberDelivery.read;
    final now = DateTime.now();
    _updateDelivery(entry, read: at.isAfter(now) ? now : at);
    try {
      await library.save(entry);
    } catch (_) {
      delivery.recipients[member] = previous;
      entry.readAt = null;
      _updateDelivery(entry);
      rethrow;
    }
    _refresh();
  }

  void _groupProgress(
    String room,
    String member,
    String id,
    int bytes,
    int total,
  ) {
    if (_closed) return;
    if (_groupTransfers.containsKey((id, member))) {
      _groupTransfers[(id, member)] = bytes;
      bytes = _groupTransfers.entries
          .where((e) => e.key.$1 == id)
          .map((e) => e.value)
          .reduce((a, b) => a < b ? a : b);
    }
    _progress(id, bytes, total, room: room);
  }

  void _updateDelivery(Entry entry, {DateTime? read}) {
    final delivery = entry.group!;
    final states = delivery.recipients.values;
    if (delivery.total == 0) {
      entry.delivery = Delivery.cancelled;
    } else if (delivery.read == delivery.total) {
      entry.delivery = Delivery.sent;
      entry.readAt ??= read ?? DateTime.now();
    } else if (delivery.delivered == delivery.total) {
      entry.delivery = Delivery.sent;
    } else if (_groupTransfers.keys.any((k) => k.$1 == entry.id)) {
      entry.delivery = Delivery.sending;
    } else if (states.contains(MemberDelivery.failed)) {
      entry.delivery = Delivery.failed;
    } else if (states.contains(MemberDelivery.queued)) {
      entry.delivery = Delivery.queued;
    } else {
      entry.delivery = Delivery.cancelled;
    }
  }

  bool get _canSendGroups =>
      !clearing && !_closed && _closing == null && link.running;
  void _drainGroups() {
    if (!_canSendGroups) return;
    for (final room in groups) {
      for (final target in room.others) {
        final key = (room.key, target.id);
        if (_groupWorkers.containsKey(key) ||
            !link.groups.online(room.key, target.id) ||
            _nextGroupEntry(room.key, target.id) == null) {
          continue;
        }
        _groupWorkers[key] =
            Future<void>.microtask(() => _drainTo(room.key, target.id))
                .catchError((Object error) {
                  systemLog.failure(
                    LogEvent.storage,
                    error,
                    throttle: true,
                    prompt: true,
                  );
                })
                .whenComplete(() {
                  _groupWorkers.remove(key);
                  _refresh();
                });
      }
    }
  }

  Entry? _nextGroupEntry(String room, String target) => _threads[room]
      ?.where(
        (e) =>
            e.mine &&
            !_removals.containsKey(e.id) &&
            e.group?.recipients[target] == MemberDelivery.queued,
      )
      .firstOrNull;

  Future<void> _drainTo(String room, String target) async {
    while (_canSendGroups && link.groups.online(room, target)) {
      final e = _nextGroupEntry(room, target);
      if (e == null) return;
      final states = e.group!.recipients;
      final key = (e.id, target);
      _groupTransfers[key] = 0;
      e.delivery = Delivery.sending;
      _refresh();
      try {
        if (e.text != null) {
          await link.groups.sendText(
            room,
            target,
            e.id,
            e.text!,
            e.date,
            e.replyTo,
          );
        } else {
          await link.groups.sendFile(
            room,
            target,
            e.id,
            e.path!,
            e.fileName!,
            e.date,
            e.replyTo,
            e.photoGroup,
          );
        }
        if (states[target] == MemberDelivery.queued) {
          states[target] = MemberDelivery.delivered;
        }
        systemLog.record(LogEvent.send, throttle: true);
      } catch (error) {
        if (states[target] == MemberDelivery.queued &&
            link.groups.online(room, target)) {
          states[target] = error is TransferDeclined
              ? MemberDelivery.cancelled
              : MemberDelivery.failed;
          e.note = error is LanException ? error.message : '文件不可用';
          systemLog.failure(
            LogEvent.send,
            error,
            warning: true,
            throttle: true,
          );
        }
      } finally {
        _groupTransfers.remove(key);
        if (!_groupTransfers.keys.any((k) => k.$1 == e.id)) {
          _rates.remove(e.id);
          _finishTransferNotice(e.id);
        }
        if (_live(e)) {
          _updateDelivery(e);
          await library.save(e);
        }
        _refresh();
      }
    }
  }

  void cancelIncoming(String id) {
    if (_groupSelected) {
      link.groups.cancel(id);
    } else {
      link.cancel(id);
    }
  }

  void _cancelTransfer(Entry entry) {
    if (entry.group case final delivery?) {
      delivery.recipients.updateAll(
        (_, v) => v == MemberDelivery.queued || v == MemberDelivery.failed
            ? MemberDelivery.cancelled
            : v,
      );
      link.groups.cancel(entry.id);
    } else if (entry.peerKey == link.peerKey) {
      link.cancel(entry.id);
    }
  }

  Future<void> _retryGroup(Entry entry) async {
    final room = currentGroup;
    if (room == null ||
        room.key != entry.peerKey ||
        !_live(entry) ||
        !entry.mine ||
        entry.active) {
      return;
    }
    entry.group!.recipients.updateAll(
      (id, state) =>
          (state == MemberDelivery.cancelled ||
                  state == MemberDelivery.failed) &&
              room.member(id) != null
          ? MemberDelivery.queued
          : state,
    );
    entry.note = null;
    _updateDelivery(entry);
    await library.save(entry);
    _refresh();
    _drainGroups();
  }
}
