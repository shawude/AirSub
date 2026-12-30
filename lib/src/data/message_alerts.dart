import 'dart:async';

import 'library.dart';

class MessageAlert {
  const MessageAlert(this.peer, this.title, this.body, this.count, this.quiet);

  final String peer, title, body;
  final int count;
  final bool quiet;

  Map<String, Object> toMap() => {
    'peer': peer,
    'title': title,
    'body': body,
    'count': count,
    'quiet': quiet,
  };
}

class _AlertGroup {
  _AlertGroup(this.title);
  String title;
  final items = <String, Entry>{};
  Timer? pending;
  Timer? cooldown;
  bool shown = false;
}

/// One system notification per chat. Recheck visibility at delivery time:
/// the user may have returned while files were arriving.
class MessageAlerts {
  MessageAlerts({
    required this.visible,
    required this.preview,
    required this.show,
    required this.dismiss,
  });

  final bool Function(String peer) visible;
  final bool Function() preview;
  final void Function(MessageAlert) show;
  final void Function(String peer) dismiss;
  final _groups = <String, _AlertGroup>{};

  bool has(String? peer) => _groups.containsKey(peer);

  void receive(Entry entry, String title) {
    final key = entry.peerKey;
    if (key == null || entry.mine || entry.readAt != null || visible(key)) {
      return;
    }
    final group = _groups.putIfAbsent(key, () => _AlertGroup(title));
    group.title = title;
    group.items[entry.id] = entry;
    // Fixed window: a steady stream must not keep deferring the first alert.
    group.pending ??= Timer(const Duration(milliseconds: 520), () {
      group.pending = null;
      _publish(key, group);
    });
  }

  void _publish(String key, _AlertGroup group, {bool silent = false}) {
    if (visible(key) || group.items.isEmpty) {
      clear(key);
      return;
    }
    final count = group.items.length;
    final last = group.items.values.last;
    final files = group.items.values
        .where((e) => !e.ephemeral && e.fileName != null)
        .length;
    final String body;
    if (count > 1) {
      body = files == count
          ? '收到 $count 个文件'
          : files == 0
          ? '收到 $count 条新消息'
          : '收到 ${count - files} 条消息和 $files 个文件';
    } else if (last.ephemeral) {
      body = '收到一条阅后即焚消息';
    } else if (preview()) {
      final content = last.text ?? '文件 · ${last.fileName}';
      final value = last.group == null
          ? content
          : '${last.group!.authorName} · $content';
      final clean = value.replaceAll(RegExp(r'[\s\x00-\x1f\x7f]+'), ' ').trim();
      body =
          String.fromCharCodes(clean.runes.take(90)) +
          (clean.runes.length > 90 ? '…' : '');
    } else {
      body = last.picture
          ? '收到一张图片'
          : last.video
          ? '收到一个视频'
          : files > 0
          ? '收到一个文件'
          : '收到一条新消息';
    }
    final quiet = silent || group.cooldown != null;
    if (!quiet) {
      group.cooldown = Timer(
        const Duration(seconds: 5),
        () => group.cooldown = null,
      );
    }
    group.shown = true;
    show(MessageAlert(key, group.title, body, count, quiet));
  }

  void withdraw(Entry entry) {
    final key = entry.peerKey;
    if (key == null) return;
    final group = _groups[key];
    if (group == null || group.items.remove(entry.id) == null) return;
    if (group.items.isEmpty) {
      clear(key);
    } else if (group.shown && group.pending == null) {
      _publish(key, group, silent: true);
    }
  }

  void clear(String key) {
    final group = _groups.remove(key);
    if (group == null) return;
    group.pending?.cancel();
    group.cooldown?.cancel();
    if (group.shown) dismiss(key);
  }

  void clearAll() {
    for (final key in _groups.keys.toList()) {
      clear(key);
    }
  }
}
