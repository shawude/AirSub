part of '../controller.dart';

/// A calendar interval clears *all* local conversations at once. It is not a
/// sliding "delete messages older than N days" policy.
extension LocalRetention on TransferController {
  static DateTime nextDate(DateTime from, int days) {
    final local = from.toLocal();
    return DateTime(
      local.year,
      local.month,
      local.day + days,
      local.hour,
      local.minute,
      local.second,
      local.millisecond,
    );
  }

  void _loadRetention(Map<String, Object?> profile) {
    final days = profile['clearEveryDays'];
    clearEveryDays = days is int && days >= 1 && days <= 365 ? days : 0;
    DateTime? date(String name) {
      final value = profile[name];
      if (value is! int || value <= 0 || value > 8640000000000000) return null;
      return DateTime.fromMillisecondsSinceEpoch(value);
    }

    lastClearAt = date('lastClearAt');
    if (clearEveryDays != 0) {
      nextClearAt =
          date('nextClearAt') ?? nextDate(DateTime.now(), clearEveryDays);
    }
    _sweepPending = profile['sweepPending'] == true && lastClearAt != null;
  }

  /// Keeping the same setting must not postpone an already scheduled purge.
  Future<void> setClearInterval(int days, {DateTime? now}) async {
    if (days < 0 || days > 365) {
      throw const FormatException('清理间隔应在 1 到 365 天之间');
    }
    if (days == clearEveryDays || clearing || _closed) return;
    final previous = (clearEveryDays, nextClearAt);
    clearEveryDays = days;
    nextClearAt = days == 0 ? null : nextDate(now ?? DateTime.now(), days);
    try {
      await savePrefs();
    } catch (_) {
      clearEveryDays = previous.$1;
      nextClearAt = previous.$2;
      rethrow;
    }
    _armCleanup();
    _refresh();
  }

  void _armCleanup({bool retry = false}) {
    _cleanupTimer?.cancel();
    _cleanupTimer = null;
    if (_closed || clearing || (nextClearAt == null && !_sweepPending)) return;
    final left =
        nextClearAt?.difference(DateTime.now()) ?? const Duration(hours: 1);
    final delay = retry
        ? const Duration(minutes: 1)
        : left.isNegative
        ? Duration.zero
        : left > const Duration(hours: 1)
        ? const Duration(hours: 1)
        : left;
    _cleanupTimer = Timer(delay, () => unawaited(checkRetention()));
  }

  Future<bool> checkRetention({DateTime? now}) {
    if (_closed || _closing != null) return Future.value(false);
    if (_cleanupTask case final task?) return task;
    final time = now ?? DateTime.now();
    final target = nextClearAt;
    final due = clearEveryDays > 0 && target != null && !time.isBefore(target);
    if (!due && !_sweepPending) {
      _armCleanup();
      return Future.value(false);
    }
    // Never remove a source or a .part file while a live transport owns it.
    if (systemLog.exporting ||
        starting ||
        switching ||
        _draining != null ||
        _groupWorkers.isNotEmpty ||
        _groupUpdates.isNotEmpty ||
        link.groups.busy ||
        _flushing ||
        _preparing > 0 ||
        incoming.isNotEmpty ||
        _sealing.isNotEmpty ||
        _opening.isNotEmpty ||
        _removals.isNotEmpty ||
        canClearLocal?.call() == false) {
      _armCleanup(retry: true);
      return Future.value(false);
    }
    _cleanupTimer?.cancel();
    final task = Future<bool>.microtask(() => _clearLocal(time, due));
    _cleanupTask = task.whenComplete(() {
      _cleanupTask = null;
      final overdue =
          nextClearAt != null && !nextClearAt!.isAfter(DateTime.now());
      _armCleanup(retry: _sweepPending || overdue);
      _refresh();
      if (!_closed && link.online) unawaited(_drain());
      _drainGroups();
    });
    return _cleanupTask!;
  }

  Future<bool> _clearLocal(DateTime time, bool due) async {
    final resume = link.running && !paused;
    _refresh();
    try {
      if (resume) await link.stop();
      if (due) {
        // An inaccessible diagnostics directory must never block the scheduled
        // removal of chat history and private media.
        try {
          await systemLog.clear();
        } on FileSystemException {
          onNotice?.call('日志暂时无法清空，将继续清理聊天记录');
        }
        final next = nextDate(time, clearEveryDays);
        final settings = _profile()
          ..['drafts'] = <String, String>{}
          ..['draft'] = ''
          ..['lastClearAt'] = time.millisecondsSinceEpoch
          ..['nextClearAt'] = next.millisecondsSinceEpoch
          ..['sweepPending'] = true;
        await library.purgeHistory(settings);
        lastClearAt = time;
        nextClearAt = next;
        _sweepPending = true;
        for (final t in _expiry.values) {
          t.cancel();
        }
        _expiry.clear();
        _retryReceipt?.cancel();
        _pending.clear();
        _seen.clear();
        for (final e in _playback.keys.toList()) {
          await closeVideo(e);
        }
        _threads.clear();
        _incoming.clear();
        _drafts.clear();
        draft = '';
        replyTo = null;
        burnMode = false;
        alerts.clearAll();
        _clearTransferNotices();
        await _notificationCall('dismissAllNotifications', {});
        onLocalClear?.call();
        onChatReset?.call();
      }
      final swept = await _sweepFiles(lastClearAt!);
      await library.compactHistory();
      _sweepPending = !swept;
      await library.writePrefs(_profile());
      if (due) onNotice?.call(swept ? '已定期清空本机数据' : '已清空记录，稍后重试清理占用中的文件');
      return due;
    } catch (error) {
      systemLog.failure(LogEvent.storage, error, prompt: true, throttle: true);
      onNotice?.call('清理未全部完成，稍后会自动重试');
      return false;
    } finally {
      if (resume && !paused && !_closed) await link.start();
    }
  }

  /// Never follow links, remove parents recursively or walk public Downloads.
  /// A retry after a busy file must not remove newly received attachments.
  Future<bool> _sweepFiles(DateTime through) async {
    final protectedPaths = _allMessages
        .map((e) => e.path)
        .whereType<String>()
        .toSet();
    final paths = <String>{
      p.join(home.path, 'burn'),
      p.join(home.path, 'outbox'),
      p.join(home.path, 'partial'),
      if (!desktop &&
          (inbox.path == p.join(home.parent.path, 'Documents', 'AirSub') ||
              inbox.path == p.join(home.path, 'inbox')))
        inbox.path,
      if (Platform.isAndroid)
        p.join(home.parent.parent.path, 'cache', 'airsub-picks'),
      if (Platform.isIOS) p.join(Directory.systemTemp.path, 'airsub-picks'),
    };
    bool ok = true;
    for (final path in paths) {
      final dir = Directory(path);
      try {
        if (await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.directory) {
          continue;
        }
        final subdirs = <Directory>[];
        await for (final item in dir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (item is Directory) {
            subdirs.add(item);
            continue;
          }
          if (item is! File ||
              !p.isWithin(path, item.path) ||
              protectedPaths.contains(item.path)) {
            continue;
          }
          try {
            if ((await item.lastModified()).isAfter(through)) continue;
            await item.delete();
          } on PathNotFoundException {
            // Another cleanup already retired this item.
          } on FileSystemException {
            ok = false;
          }
        }
        for (final folder in subdirs.reversed) {
          try {
            if (await folder.list(followLinks: false).isEmpty) {
              await folder.delete();
            }
          } on FileSystemException {
            // Never recurse into a directory that has become non-empty.
          }
        }
      } on FileSystemException {
        ok = false;
      }
    }
    return ok;
  }
}
