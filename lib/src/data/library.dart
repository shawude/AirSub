import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:sembast/sembast_io.dart';

import 'local_vault.dart';
import 'photo_group.dart';

part 'protected_database.dart';
part 'group_delivery.dart';

enum Delivery { queued, sending, sent, failed, cancelled }

enum Appearance { system, light, dark }

String newId() {
  final r = Random.secure();
  return List.generate(
    16,
    (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String formatSize(int n) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  double value = n.toDouble();
  int i = 0;
  while (value >= 1024 && i < units.length - 1) {
    value /= 1024;
    i++;
  }
  return '${value.toStringAsFixed(i < 2 ? 0 : 1)} ${units[i]}';
}

String fullTimestamp(DateTime instant) {
  final v = instant.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${v.year.toString().padLeft(4, '0')}-${two(v.month)}-${two(v.day)} ${two(v.hour)}:${two(v.minute)}:${two(v.second)}';
}

class Receipt {
  const Receipt(this.id, this.peer, this.type, this.at, {this.member});
  final String id, peer, type;
  final String? member;
  final DateTime at;
  Map<String, Object?> toMap() => {
    'peer': peer,
    'member': ?member,
    'type': type,
    'at': at.millisecondsSinceEpoch,
  };
  factory Receipt.from(String id, Map<String, Object?> map) => Receipt(
    id,
    map['peer'] as String,
    map['type'] as String,
    DateTime.fromMillisecondsSinceEpoch(map['at'] as int),
    member: map['member'] as String?,
  );
}

// Attachment type is independent of transfer state. Older history records
// carry their original filenames, so no migration or wire change is needed.
const _photos = {'.jpg', '.jpeg', '.png', '.gif', '.bmp', '.webp'};
const _movies = {'.mp4', '.mov', '.m4v', '.webm', '.mkv'};

bool isPrivateMediaName(String name) {
  final ext = p.extension(name).toLowerCase();
  return _photos.contains(ext) || _movies.contains(ext);
}

bool isPhotoName(String name) => const {
  ..._photos,
  '.avif',
  '.heic',
  '.heif',
  '.jfif',
  '.jpe',
  '.tif',
  '.tiff',
}.contains(p.extension(name).toLowerCase());

bool isVideoName(String name) => const {
  ..._movies,
  '.avi',
  '.wmv',
  '.3gp',
  '.mpeg',
  '.mpg',
  '.m2ts',
  '.flv',
}.contains(p.extension(name).toLowerCase());

class Entry {
  Entry({
    required this.id,
    required this.mine,
    required this.date,
    this.text,
    this.path,
    this.fileName,
    this.size = 0,
    this.star = false,
    this.delivery = Delivery.sent,
    this.note,
    this.peerKey,
    this.group,
    this.replyTo,
    this.photoGroup,
    this.burnSeconds = 0,
    this.imageOnly = false,
    this.videoOnly = false,
    this.readAt,
    this.canReceipt = false,
    DateTime? storedAt,
  }) : storedAt = storedAt ?? date;
  final String id;
  final bool mine;
  final DateTime date;
  final DateTime storedAt;
  String? peerKey;
  final GroupDelivery? group;
  final String? replyTo;
  final PhotoGroup? photoGroup;
  final String? text, fileName;
  String? path;
  final int burnSeconds;
  final bool imageOnly, videoOnly;
  bool canReceipt;
  bool get video => !ephemeral && fileName != null && isVideoName(fileName!);
  DateTime? readAt;
  bool get ephemeral => burnSeconds > 0;
  bool get unread => !mine && !ephemeral && readAt == null && canReceipt;
  DateTime? get expiresAt =>
      ephemeral ? readAt?.add(Duration(seconds: burnSeconds)) : null;
  final int size;
  bool star;
  Delivery delivery;
  String? note;
  int transferred = 0;
  bool get picture => !ephemeral && fileName != null && isPhotoName(fileName!);
  bool get active =>
      delivery == Delivery.sending || delivery == Delivery.queued;
  String get preview => ephemeral ? '阅后即焚' : text ?? fileName ?? '文件';
  String get status => group != null && mine
      ? group!.status(this)
      : switch (delivery) {
          Delivery.queued => '等待连接',
          Delivery.sending =>
            size > 0
                ? '已传 ${(transferred * 100 / size).clamp(0, 100).round()}%'
                : '发送中',
          Delivery.sent => mine ? (readAt == null ? '已送达' : '已读') : '已接收',
          Delivery.failed => note ?? '传输失败',
          Delivery.cancelled => '已取消',
        };
  Map<String, Object?> toMap() => {
    'mine': mine,
    'date': date.millisecondsSinceEpoch,
    'text': ephemeral ? null : text,
    'storedAt': storedAt.microsecondsSinceEpoch,
    'peer': peerKey,
    'group': ?group?.toMap(),
    if (replyTo != null) 'replyTo': replyTo,
    if (picture) 'photos': ?photoGroup?.toMap(),
    'burn': burnSeconds,
    'imageOnly': imageOnly,
    'videoOnly': videoOnly,
    'readAt': readAt?.millisecondsSinceEpoch,
    'canReceipt': canReceipt,
    'path': path,
    'fileName': fileName,
    'size': size,
    'star': star,
    'delivery': delivery.name,
    'note': note,
  };
  factory Entry.from(String id, Map<String, Object?> v) {
    final d = Delivery.values.byName(v['delivery'] as String);
    return Entry(
      id: id,
      mine: v['mine'] as bool,
      date: DateTime.fromMillisecondsSinceEpoch(v['date'] as int),
      text: v['text'] as String?,
      peerKey: v['peer'] as String?,
      group: v['group'] == null
          ? null
          : GroupDelivery.from(v['group'] as Map<String, Object?>),
      replyTo: v['replyTo'] as String?,
      photoGroup: PhotoGroup.parse(v['photos']),
      burnSeconds: (v['burn'] as int?) ?? 0,
      imageOnly: v['imageOnly'] == true,
      videoOnly: v['videoOnly'] == true,
      canReceipt: v['canReceipt'] == true,
      readAt: v['readAt'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(v['readAt'] as int),
      storedAt: v['storedAt'] == null
          ? null
          : DateTime.fromMicrosecondsSinceEpoch(v['storedAt'] as int),
      path: v['path'] as String?,
      fileName: v['fileName'] as String?,
      size: v['size'] as int,
      star: v['star'] as bool,
      delivery: d == Delivery.sending ? Delivery.queued : d,
      note: v['note'] as String?,
    );
  }
}

/// Stores messages, receipts and preferences. Attachment files stay outside the database.
class Library {
  Library._(this.db);
  final Database db;
  final _entries = stringMapStoreFactory.store('messages');
  final _prefs = stringMapStoreFactory.store('settings').record('profile');
  final _portrait = stringMapStoreFactory.store('settings').record('portrait');
  static Future<Library> open(
    Directory dir, {
    LocalVault? vault,
    DateTime? discardLegacyThrough,
    bool? relativeAttachments,
  }) async {
    await dir.create(recursive: true);
    final Library library;
    if (vault != null) {
      library = await _openProtected(dir, vault, discardLegacyThrough);
    } else {
      // The unprotected mode is only used for isolated tests and legacy imports.
      if (await File(p.join(dir.path, LocalVault.databaseName)).exists()) {
        throw const VaultUnavailable();
      }
      library = Library._(
        await databaseFactoryIo.openDatabase(p.join(dir.path, 'history.db')),
      );
    }
    if (relativeAttachments ?? Platform.isIOS) {
      library._attachmentRoot = p.normalize(dir.absolute.path);
    }
    return library;
  }

  // An iOS app container may move when the app is updated. Only app-owned
  // relative file names are portable. Desktop user files remain absolute.
  String? _attachmentRoot;

  String _resolve(String root, String relative) {
    final parts = p.split(relative);
    if (!p.isRelative(relative) ||
        parts.length < 2 ||
        !const {'burn', 'inbox', 'outbox'}.contains(parts.first) ||
        parts.any((part) => part == '.' || part == '..') ||
        p.normalize(relative) != relative) {
      throw const FormatException('无效的本机附件路径');
    }
    return p.join(root, relative);
  }

  Map<String, Object?> _record(Entry entry) {
    final data = entry.toMap();
    final root = _attachmentRoot;
    final path = entry.path;
    if (root != null && path != null) {
      final relative = p.relative(path, from: root);
      _resolve(root, relative);
      data['path'] = relative;
    }
    return data;
  }

  Entry _readEntry(String id, Map<String, Object?> value) {
    final entry = Entry.from(id, value);
    final root = _attachmentRoot;
    final path = entry.path;
    if (root != null && path != null) entry.path = _resolve(root, path);
    return entry;
  }

  Future<List<Entry>> read() async {
    final rows = await _entries.find(db);
    // Append offline messages where received, display when originally sent.
    return rows.map((r) => _readEntry(r.key, r.value)).toList()
      ..sort((a, b) => a.storedAt.compareTo(b.storedAt));
  }

  Future<Map<String, Object?>> prefs() async {
    final profile = Map<String, Object?>.of(await _prefs.get(db) ?? {});
    // A legacy profile may still contain an inline avatar. Split it on
    // the next normal write so existing installations need no extra copy.
    final value = (await _portrait.get(db))?['image'];
    if (value is String) profile['avatar'] = value;
    return profile;
  }

  static bool _samePrefs(Map<String, Object?> a, Map<String, Object?> b) =>
      a.length == b.length &&
      a.entries.every(
        (entry) =>
            b.containsKey(entry.key) &&
            (entry.value == b[entry.key] ||
                jsonEncode(entry.value) == jsonEncode(b[entry.key])),
      );

  Future<void> _putPrefs(
    DatabaseClient tx,
    Map<String, Object?> settings,
  ) async {
    final small = Map<String, Object?>.of(settings);
    final picture = small.remove('avatar');
    final old = (await _portrait.get(tx))?['image'];
    if (picture != old) {
      if (picture == null) {
        await _portrait.delete(tx);
      } else {
        await _portrait.put(tx, {'image': picture});
      }
    }
    final current = await _prefs.get(tx);
    if (current == null || !_samePrefs(current, small)) {
      await _prefs.put(tx, small);
    }
  }

  Future<void> writePrefs(Map<String, Object?> settings) =>
      db.transaction((tx) => _putPrefs(tx, settings));

  Future<void> save(Entry e) async {
    await _entries.record(e.id).put(db, _record(e));
  }

  Future<void> saveBatch(List<Entry> entries) async {
    if (entries.length == 1) return save(entries.single);
    await db.transaction((tx) async {
      for (final entry in entries) {
        await _entries.record(entry.id).put(tx, _record(entry));
      }
    });
  }

  Future<void> remove(Entry e) async {
    await _entries.record(e.id).delete(db);
  }

  /// Only touch the ids in the confirmed snapshot. Removal and the outbox
  /// must survive a restart together, including in the middle of a batch.
  Future<void> removeEntries(Iterable<String> ids, List<Receipt> events) async {
    await db.transaction((tx) async {
      await _entries.records(ids.toList(growable: false)).delete(tx);
      for (final event in events) {
        await _receipts.record(event.id).put(tx, event.toMap());
      }
    });
  }

  Future<void> setStars(Iterable<String> ids, bool value) async {
    await db.transaction((tx) async {
      for (final id in ids) {
        final row = _entries.record(id);
        final item = await row.get(tx);
        if (item != null && (item['burn'] ?? 0) == 0) {
          await row.update(tx, {'star': value});
        }
      }
    });
  }

  final _receipts = stringMapStoreFactory.store('receipt_outbox');
  Future<List<Receipt>> pendingReceipts() async =>
      (await _receipts.find(db))
          .map((r) => Receipt.from(r.key, r.value))
          .toList();

  // The local state and its outgoing receipt must survive a restart together.
  // Only the latest receipt for each message is needed: burned supersedes opened.
  Future<void> changeWithReceipt(
    Entry e,
    Receipt r, {
    bool remove = false,
  }) async {
    await db.transaction((tx) async {
      if (remove) {
        await _entries.record(e.id).delete(tx);
      } else {
        await _entries.record(e.id).put(tx, _record(e));
      }
      await _receipts.record(e.id).put(tx, r.toMap());
    });
  }

  Future<void> completeReceipt(Receipt r) async {
    await db.transaction((tx) async {
      final row = _receipts.record(r.id);
      final current = await row.get(tx);
      if (current?['type'] == r.type &&
          current?['peer'] == r.peer &&
          current?['member'] == r.member &&
          current?['at'] == r.at.millisecondsSinceEpoch) {
        await row.delete(tx);
      }
    });
  }

  Future<void> clearReceipts() async {
    await _receipts.delete(db);
  }

  Future<void> purgeHistory(Map<String, Object?> settings) =>
      db.transaction((tx) async {
        await _entries.delete(tx);
        await _receipts.delete(tx);
        await _putPrefs(tx, settings);
      });

  Future<void> compactHistory() => db.compact();

  Future<void> close() => db.close();
}
