part of '../controller.dart';

// Only copies created by this editor session can be consumed on desktop.
// Never infer ownership from the name/path of a file dragged in by the user.
final _editedDrafts = <String>{};
const _editedPhotoName = '图片标注.png';

bool _ownsOutboxCopy(Entry entry, Directory home, bool desktop) {
  final path = entry.path;
  return entry.mine &&
      path != null &&
      (!desktop || p.basename(path) == _editedPhotoName) &&
      p.isWithin(p.join(home.path, 'outbox', entry.id), path);
}

Future<String> stageEditedPhoto(Directory home, Uint8List bytes) async {
  const signature = [137, 80, 78, 71, 13, 10, 26, 10];
  if (bytes.length < 24 ||
      !Iterable<int>.generate(signature.length)
          .every((i) => bytes[i] == signature[i])) {
    throw const FormatException('无效的图片副本');
  }
  final root = Directory(p.join(home.path, 'outbox'));
  await root.create(recursive: true);
  if (await FileSystemEntity.type(root.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw const FileSystemException('无法创建图片副本');
  }
  final folder = await root.createTemp('markup-');
  final path = p.normalize(p.join(folder.path, _editedPhotoName));
  _editedDrafts.add(path);
  try {
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  } catch (_) {
    await discardPickerFiles([path], home);
    rethrow;
  }
}

bool _pickerFile(File file, Directory home) {
  if (_editedDrafts.contains(file.path) &&
      file.parent.parent.path == p.normalize(p.join(home.path, 'outbox'))) {
    return true;
  }
  if (!Platform.isAndroid && !Platform.isIOS) return false;
  final parent = file.parent;
  final picks = p.join(p.normalize(Directory.systemTemp.path), 'airsub-picks');
  return (parent.parent.path == picks ||
          (Platform.isAndroid &&
              parent.parent.path ==
                  p.join(home.parent.parent.path, 'cache', 'airsub-picks'))) &&
      RegExp(r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$')
          .hasMatch(p.basename(parent.path));
}

Future<void> discardPickerFiles(Iterable<String> paths, Directory home) async {
  if (!Platform.isAndroid && !Platform.isIOS && _editedDrafts.isEmpty) return;
  for (final path in paths) {
    final file = File(p.normalize(path));
    if (!_pickerFile(file, home)) continue;
    _editedDrafts.remove(file.path);
    try {
      if (await file.exists()) await file.delete();
      await file.parent.delete();
    } on FileSystemException {
      // The system may already have evicted this cache entry.
    }
  }
}

extension ComposerOutbox on TransferController {
  Future<void> enqueueText(String text) => enqueueBatch(text, const []);
  Future<void> enqueueFile(String filePath) => enqueueBatch('', [filePath]);

  Future<void> enqueueBurnText(String content, {int seconds = 10}) async {
    _checkBurn(seconds);
    if (content.trim().isEmpty) throw const FormatException('请输入文字');
    await _prepareBatch(content, const [], seconds);
  }

  Future<void> enqueueBurnMedia(String source, {required int seconds}) async {
    _checkBurn(seconds);
    await _prepareBatch('', [source], seconds);
  }

  /// Nothing is sent until the complete, ordered batch is ready and durable.
  /// A failed selection can be corrected and retried without duplicates.
  Future<void> enqueueBatch(
    String text,
    List<String> paths, {
    bool mergePhotos = true,
  }) => _prepareBatch(
    text,
    List.of(paths),
    burnMode ? burnDuration : 0,
    mergePhotos: mergePhotos,
  );

  Future<void> _prepareBatch(
    String content,
    List<String> paths,
    int seconds, {
    bool mergePhotos = true,
  }) async {
    if (_closing != null) throw const LanException('正在退出');
    if (clearing) throw const LanException('正在清理，请稍后再发');
    if (_preparing == 0) _outboxIdle = Completer<void>();
    _preparing++;
    try {
      await _buildBatch(content, paths, seconds, mergePhotos: mergePhotos);
    } finally {
      _preparing--;
      if (_preparing == 0) {
        _outboxIdle?.complete();
        _outboxIdle = null;
      }
    }
  }

  Future<void> _buildBatch(
    String content,
    List<String> paths,
    int seconds, {
    required bool mergePhotos,
  }) async {
    final text = content.trim();
    if (text.isEmpty && paths.isEmpty) return;
    final key = chatKey;
    final room = currentGroup;
    if (room != null && room.others.isEmpty) {
      throw const LanException('请先邀请群成员');
    }
    if (room != null && seconds != 0) throw const LanException('阅后即焚仅用于私聊');
    if (key == null || !hasChat) throw const LanException('请先配对设备');
    if (switching) throw const LanException('正在切换设备');
    final parent = replyTo;
    final burn = seconds != 0;
    if (burn) _checkBurn(seconds);
    if (utf8.encode(text).length > 60000) {
      throw const FormatException('文字过长，请分次发送');
    }
    final entries = <Entry>[];
    GroupDelivery? audience() => room == null
        ? null
        : GroupDelivery(room.me, name, room.others.map((m) => m.id));
    final photoCount = burn || !mergePhotos
        ? 0
        : paths.where(isPhotoName).length;
    final group = photoCount >= PhotoGroup.minimum ? newId() : null;
    var photoIndex = 0;
    // Key is always a new app-owned file. A non-null value is its original
    // picker cache location, to be restored if the transaction fails.
    final owned = <File, File?>{};
    final folders = <Directory>[];
    final now = DateTime.now();
    DateTime nextTime() => now.add(Duration(microseconds: entries.length));
    try {
      if (text.isNotEmpty) {
        final id = room?.messageId() ?? newId();
        File? file;
        if (burn) {
          file = await _privateFile('.txt');
          owned[file] = null;
          await _storeText(id, file, text);
        }
        entries.add(
          Entry(
            id: id,
            mine: true,
            date: nextTime(),
            peerKey: key,
            group: audience(),
            replyTo: parent,
            text: burn ? null : text,
            path: file?.path,
            burnSeconds: seconds,
            delivery: Delivery.queued,
          ),
        );
      }
      for (final path in paths) {
        if (switching || chatKey != key) {
          throw const LanException('设备已切换，消息未发送');
        }
        final name = p.basename(path);
        final src = File(path);
        final stat = await src.stat();
        if (stat.type != FileSystemEntityType.file) {
          throw FormatException('无法读取「$name」，请移除或重新选择');
        }
        final id = room?.messageId() ?? newId();
        var file = src;
        var image = false;
        if (burn || !desktop || _editedDrafts.contains(src.path)) {
          if (burn) {
            image = await _validateBurnMedia(path);
            file = await _privateFile(p.extension(path).toLowerCase());
          } else {
            final folder = await Directory(p.join(home.path, 'outbox', id))
                .create(recursive: true);
            folders.add(folder);
            file = File(p.join(folder.path, name));
          }
          owned[file] = null;
          if ((!burn || vault == null) && _pickerFile(src, home)) {
            // Imported URIs and forwarded edits are already private copies.
            // Moving one into its final directory avoids another full read
            // and write, including large disappearing videos.
            try {
              await src.rename(file.path);
              owned[file] = src;
            } on FileSystemException {
              // Fall back to a copy on a different mount.
            }
          }
          if (burn && vault != null) {
            await PrivatePayload(vault!, id).sealFile(src, file);
          } else if (owned[file] == null) {
            await src.copy(file.path);
          }
        } else {
          // Detect locked or unreadable sources before committing any siblings.
          final handle = await src.open();
          await handle.close();
        }
        entries.add(
          Entry(
            id: id,
            mine: true,
            date: nextTime(),
            peerKey: key,
            group: audience(),
            replyTo: entries.isEmpty ? parent : null,
            path: file.path,
            fileName: burn ? null : name,
            photoGroup: group != null && isPhotoName(name)
                ? PhotoGroup(group, photoIndex++, photoCount)
                : null,
            size: burn ? stat.size : await file.length(),
            burnSeconds: seconds,
            imageOnly: image,
            videoOnly: burn && !image,
            delivery: Delivery.queued,
          ),
        );
      }
      await _queueAll(entries);
    } catch (_) {
      for (final pair in owned.entries) {
        try {
          final original = pair.value;
          if (original != null) {
            await pair.key.rename(original.path);
          } else {
            await pair.key.delete();
          }
        } on FileSystemException {
          // Keep the original failure and never delete a source on rollback.
        }
      }
      for (final folder in folders) {
        try {
          await folder.delete();
        } on FileSystemException {
          // Never recursively delete a directory that may still hold a draft.
        }
      }
      rethrow;
    }
    await discardPickerFiles(paths, home);
  }

  Future<void> _queueAll(List<Entry> entries) async {
    if (!hasChat) throw const LanException('请先配对设备');
    final room = currentGroup;
    if (room != null &&
        (entries.first.group?.author != room.me ||
            entries.first.group!.recipients.keys.any(
              (id) => room.member(id) == null,
            ))) {
      throw const LanException('群成员已变更，请核对后重新发送');
    }
    if (clearing || switching || entries.first.peerKey != chatKey || _closed) {
      throw const LanException('设备已切换，消息未发送');
    }
    final rows = messages;
    await library.saveBatch(entries);
    _seen.addAll(entries.map((m) => m.id));
    rows.addAll(entries);
    if (room != null) {
      if (link.groups.find(room.key) != room) {
        _trackGroupUpdate(_reconcileGroupQueues());
      }
      _drainGroups();
    }
    if (!identical(rows, messages) || _closed) return;
    if (replyTo == entries.first.replyTo) replyTo = null;
    _refresh();
    onNewEntry?.call(entries);
    if (room == null) unawaited(_drain());
  }
}
