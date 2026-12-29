import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'data/library.dart';
import 'data/platform_bridge.dart';
import 'data/window_frame.dart';
import 'network/lan_link.dart';

part 'ephemeral.dart';

class TransferController extends ChangeNotifier {
  TransferController({
    required this.desktop,
    required this.home,
    required this.inbox,
    required this.library,
    this.testPort,
    this.loopback = false,
  });
  final bool desktop, loopback;
  final int? testPort;
  final Directory home, inbox;
  final Library library;
  late final LanLink link;
  late final frame = WindowFrame(desktop: desktop);
  final messages = <Entry>[];
  final _seen = <String>{};
  final _pending = <String, Receipt>{};
  final _opening = <String>{};
  final _removals = <String, Future<void>>{};

  // Mark synchronously, before any file or database operation can yield.
  bool _live(Entry e) => !_removals.containsKey(e.id) && messages.contains(e);

  Future<void> _removeOnce(Entry e, Future<void> Function() remove) {
    return _removals.putIfAbsent(
      e.id,
      () => Future<void>.microtask(remove).whenComplete(() {
        _removals.remove(e.id);
      }),
    );
  }

  final _expiry = <String, Timer>{};
  Timer? _retryReceipt;
  bool _flushing = false;
  int burnDuration = 10;
  String deviceName = '', nickname = '';
  Uint8List? avatar;
  Uint8List? get peerAvatar => link.peerAvatar;
  void Function(Entry entry, int index)? onRemoving;

  void _refresh() {
    if (!_closed) notifyListeners();
  }

  bool _remove(Entry e) {
    final idx = messages.indexOf(e);
    if (idx < 0) return false;
    messages.removeAt(idx);
    if (!_closed) onRemoving?.call(e, idx);
    return true;
  }

  final incoming = <String, (int, int)>{};
  bool ready = false,
      starting = false,
      paused = false,
      notifications = true,
      art = true,
      ctrlEnter = false;
  bool floating = true, blur = true, liquid = false, tilt = false;
  bool networkDenied = false;
  bool _draining = false, _wasOnline = false, _closed = false;
  int lastProgress = 0;
  String name = '', draft = '', issue = '';
  String? _lastPairCode;
  Appearance appearance = Appearance.system;
  Future<void> Function(List<String> paths)? onFiles;
  void Function(String text)? onText;
  void Function(String text)? onNotice;
  void Function()? onNewEntry;
  bool foreground = true;
  String get peer => link.peerName ?? (desktop ? '我的手机' : '我的电脑');
  String get localIp => link.localIps.firstOrNull ?? '未连接网络';
  String get stateLabel {
    if (networkDenied) return '需要局域网权限';
    if (paused) return '已暂停连接';
    if (link.online) return '局域网直连';
    if (!link.paired && link.qrRequest) return '请确认扫码配对';
    if (link.code != null) return '请核对配对码';
    if (link.connecting) return '正在连接';
    if (!link.running) return starting ? '正在启动' : '服务未启动';
    if (link.paired) return '设备离线 · 等待重连';
    return desktop ? '等待手机配对' : '尚未配对';
  }

  Future<void> init() async {
    final profile = await library.prefs();
    deviceName = await PlatformBridge.deviceName(
      desktop: desktop,
      localOnly: loopback,
    );
    final oldName = profile['name'] as String?;
    nickname =
        profile['nickname'] as String? ??
        ((oldName == null || oldName == (desktop ? '我的电脑' : '我的手机'))
            ? ''
            : oldName);
    name = nickname.trim().isEmpty ? deviceName : nickname;
    final photo = profile['avatar'];
    if (photo is String && photo.isNotEmpty && photo.length < 350000) {
      try {
        avatar = base64Decode(photo);
      } on FormatException {
        avatar = null;
      }
    }
    final seconds = profile['burnDuration'];
    if (seconds is int && seconds >= 5 && seconds <= 60) burnDuration = seconds;
    appearance = Appearance.values.byName(
      profile['theme'] as String? ?? 'system',
    );
    frame.restorePreference(profile['customTitleBar'] != false);
    art = profile['art'] != false;
    floating = profile['floating'] != false;
    blur = profile['blur'] != false;
    // Older versions saved enabled flags even when settings were never opened.
    // Move once to opt-in effects, then keep subsequent explicit selections.
    liquid = profile['glassOptIn'] == true && profile['liquid'] == true;
    tilt = profile['glassOptIn'] == true && profile['tilt'] == true;
    notifications = profile['notifications'] != false;
    ctrlEnter = profile['ctrlEnter'] == true;
    draft = profile['draft'] as String? ?? '';
    messages.addAll(await library.read());
    _seen.addAll(messages.map((e) => e.id));
    link = LanLink(
      host: desktop,
      avatar: avatar,
      onReceipt: _handleReceipt,
      name: name,
      home: home,
      inbox: inbox,
      loopbackOnly: loopback,
      interfaces: PlatformBridge.lanInterfaces,
      port: testPort ?? 47871,
      onChanged: _changed,
      onMessage: _receive,
      onProgress: _progress,
      hasMessage: _seen.contains,
    );
    await _restoreLifecycle();
    ready = true;
  }

  Future<void> start() async {
    if (starting || link.running) return;
    starting = true;
    networkDenied = false;
    paused = false;
    issue = '';
    notifyListeners();
    try {
      if (Platform.isAndroid && !loopback) {
        if (!await PlatformBridge.accepted('requestNetworkPermission')) {
          networkDenied = true;
          return;
        }
        if (notifications) {
          notifications = await PlatformBridge.accepted('requestPermission');
        }
      }
      await link.start();
      if (link.paired) unawaited(_drain());
    } catch (e) {
      issue = '无法启动局域网服务，请检查权限后重试。';
    } finally {
      starting = false;
      notifyListeners();
    }
  }

  Future<void> resumeIfAllowed() async {
    if (!networkDenied ||
        _closed ||
        starting ||
        paused ||
        !Platform.isAndroid) {
      return;
    }
    try {
      if (await PlatformBridge.accepted('networkAllowed') &&
          !_closed &&
          !paused) {
        await start();
      }
    } on PlatformException {
      // The explicit retry stays available.
    }
  }

  Future<void> pause() async {
    paused = true;
    await link.stop();
    notifyListeners();
  }

  Future<void> forget() async {
    await pause();
    for (final e in messages.where((m) => m.active && !m.ephemeral).toList()) {
      e.delivery = Delivery.cancelled;
      await library.save(e);
    }
    for (final m in messages.where((e) => e.ephemeral).toList()) {
      await destroy(m, inform: false);
    }
    _pending.clear();
    await library.clearReceipts();
    await link.forget();
    await start();
  }

  Future<void> savePrefs() async {
    await library.writePrefs({
      'theme': appearance.name,
      if (frame.available) 'customTitleBar': frame.custom,
      'art': art,
      'floating': floating,
      'blur': blur,
      'glassOptIn': true,
      'liquid': liquid,
      'tilt': tilt,
      'ctrlEnter': ctrlEnter,
      'notifications': notifications,
      'nickname': nickname,
      'burnDuration': burnDuration,
      if (avatar != null) 'avatar': base64Encode(avatar!),
      'draft': draft,
    });
  }

  void setAppearance(Appearance value) {
    appearance = value;
    notifyListeners();
    unawaited(savePrefs());
  }

  Future<void> configure({
    required String deviceName,
    required Uint8List? avatarBytes,
    required bool picture,
    required bool useCtrl,
    required bool notify,
    required bool useFloating,
    required bool useBlur,
    required bool useGlass,
    required bool useTilt,
    bool? customTitleBar,
  }) async {
    if (notify && !notifications && Platform.isAndroid) {
      notify = await PlatformBridge.accepted('requestPermission');
      if (!notify) onNotice?.call('请先在系统设置中允许通知');
    }
    if (frame.available &&
        customTitleBar != null &&
        customTitleBar != frame.custom) {
      if (!await frame.change(customTitleBar)) {
        onNotice?.call('标题栏切换失败，已保留之前的样式');
      }
    }
    nickname = deviceName.trim();
    name = nickname.isEmpty ? this.deviceName : nickname;
    avatar = avatarBytes;
    art = picture;
    ctrlEnter = useCtrl;
    floating = useFloating;
    blur = useBlur;
    liquid = useGlass;
    tilt = useTilt;
    notifications = notify;
    link.updateProfile(name, avatar);
    notifyListeners();
    await savePrefs();
  }

  void _changed() {
    if (_closed) return;
    if (!link.online) incoming.clear();
    final request = link.qrRequest ? 'scan' : link.code;
    if (request != null && request != _lastPairCode && !foreground) {
      unawaited(
        _notify(
          '设备配对',
          link.qrRequest ? '手机已扫码，请在同频内确认配对。' : '请打开同频，核对两台设备上的配对码。',
        ),
      );
    }
    _lastPairCode = request;
    final shouldDrain = link.online && !_wasOnline;
    _wasOnline = link.online;
    notifyListeners();
    if (shouldDrain) {
      unawaited(_flushReceipts());
      unawaited(_drain());
    }
  }

  Future<void> _notify(String title, String text) async {
    if (!notifications || loopback) return;
    try {
      await PlatformBridge.call('notify', {'title': title, 'body': text});
    } on PlatformException {
      /* A disabled system notification never affects delivery. */
    }
  }

  Future<void> _receive(LanMessage raw) async {
    if (_seen.contains(raw.id)) return;
    final now = DateTime.now();
    final burn = raw.burnSeconds > 0;
    final image = raw.path != null;
    String? local = raw.path;
    if (burn && !image) {
      final file = await _privateFile('.txt');
      try {
        await file.writeAsString(raw.text!, flush: true);
      } catch (_) {
        await file.delete();
        rethrow;
      }
      local = file.path;
    }
    final m = Entry(
      id: raw.id,
      mine: false,
      date: raw.sentAt ?? now,
      storedAt: now,
      peerKey: link.peerKey,
      canReceipt: link.supportsReceipts,
      burnSeconds: raw.burnSeconds,
      imageOnly: burn && image,
      text: burn ? null : raw.text,
      path: local,
      fileName: burn ? null : raw.name,
      size: raw.size,
    );
    try {
      await library.save(m);
    } catch (_) {
      if (burn && !image) await _discardPayload(m);
      rethrow;
    }
    _seen.add(m.id);
    messages.add(m);
    incoming.remove(m.id);
    notifyListeners();
    onNewEntry?.call();
    if (desktop || !foreground) {
      unawaited(
        _notify(
          peer,
          burn
              ? '收到一条阅后即焚消息'
              : m.fileName == null
              ? '收到一条新消息'
              : '收到文件  ${m.fileName}',
        ),
      );
    }
  }

  void _progress(String id, int bytes, int total) {
    if (_closed) return;
    final sending = messages.lastWhereOrNull((m) => m.id == id && m.mine);
    if (sending != null) {
      sending.transferred = bytes;
    } else if (bytes < 0 || bytes >= total) {
      incoming.remove(id);
    } else {
      incoming[id] = (bytes, total);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - lastProgress > 90 || bytes >= total || bytes < 0) {
      lastProgress = now;
      notifyListeners();
    }
  }

  Future<void> enqueueText(String text) async {
    final v = text.trim();
    if (v.isEmpty) return;
    if (utf8.encode(v).length > 60000) {
      throw const FormatException('文字过长，请改用文件发送。');
    }
    await _queue(
      Entry(
        id: newId(),
        mine: true,
        date: DateTime.now(),
        text: v,
        peerKey: link.peerKey,
        delivery: Delivery.queued,
      ),
    );
  }

  Future<void> enqueueFile(String filePath) async {
    final src = File(filePath);
    final name = p.basename(filePath);
    if (!await src.exists()) throw const FileSystemException('文件已移动或无法读取');
    final id = newId();
    // The system picker on Android grants temporary access. Keep a private
    // copy in the durable outbox until the user removes the corresponding item.
    String sendPath = filePath;
    if (!desktop) {
      final folder = await Directory(p.join(home.path, 'outbox', id))
          .create(recursive: true);
      sendPath = (await src.copy(p.join(folder.path, name))).path;
      if (p.split(filePath).contains('airsub-picks') &&
          p.isWithin(Directory.systemTemp.path, filePath)) {
        try {
          await src.delete();
        } on FileSystemException {
          /* Android also clears caches. */
        }
      }
    }
    await _queue(
      Entry(
        id: id,
        mine: true,
        date: DateTime.now(),
        path: sendPath,
        peerKey: link.peerKey,
        fileName: name,
        size: await File(sendPath).length(),
        delivery: Delivery.queued,
      ),
    );
  }

  Future<void> _queue(Entry m) async {
    if (!link.paired || m.peerKey != link.peerKey) {
      throw const LanException('请先配对设备');
    }
    await library.save(m);
    _seen.add(m.id);
    messages.add(m);
    notifyListeners();
    onNewEntry?.call();
    unawaited(_drain());
  }

  Future<void> _drain() async {
    if (_draining || _closed) return;
    _draining = true;
    try {
      while (link.online && !_closed) {
        final e = messages
            .where(
              (m) =>
                  m.mine &&
                  m.delivery == Delivery.queued &&
                  !_removals.containsKey(m.id),
            )
            .firstOrNull;
        if (e == null) break;
        e.delivery = Delivery.sending;
        e.transferred = 0;
        e.note = null;
        notifyListeners();
        try {
          if (e.peerKey != null && e.peerKey != link.peerKey) {
            throw const LanException('配对已变更，未发送');
          }
          if (e.ephemeral && !link.supportsBurn) {
            throw const LanException('请先更新对方的同频');
          }
          if (e.text != null || e.ephemeral && !e.imageOnly) {
            final value = e.text ?? await File(e.path!).readAsString();
            if (!_live(e) || e.delivery == Delivery.cancelled) {
              continue;
            }
            await link.sendText(
              e.id,
              value,
              sentAt: e.date,
              burnSeconds: e.burnSeconds,
            );
          } else {
            if (!await File(e.path!).exists()) {
              throw const FileSystemException();
            }
            if (!_live(e) || e.delivery == Delivery.cancelled) {
              continue;
            }
            await link.sendFile(
              e.id,
              e.path!,
              name: e.ephemeral ? 'image.png' : e.fileName,
              sentAt: e.date,
              burnSeconds: e.burnSeconds,
            );
          }
          e.delivery = Delivery.sent;
          if (e.ephemeral) {
            try {
              await _discardPayload(e);
            } on FileSystemException {
              onNotice?.call('待发副本将在重启时清理');
            }
          }
        } catch (err) {
          if (e.delivery != Delivery.cancelled && e.readAt == null) {
            e.delivery = link.online ? Delivery.failed : Delivery.queued;
            e.note = err is FileSystemException
                ? '文件不可用'
                : err is LanException
                ? err.message
                : '发送未完成';
          }
        } finally {
          if (_live(e)) await library.save(e);
          if (!_closed) notifyListeners();
        }
      }
    } finally {
      _draining = false;
    }
  }

  Future<void> cancel(Entry e) async {
    if (e.ephemeral) {
      await destroy(e);
      return;
    }
    e.delivery = Delivery.cancelled;
    link.cancel(e.id);
    notifyListeners();
    await library.save(e);
  }

  Future<void> retry(Entry e) async {
    if (!link.paired || !_live(e)) return;
    if (e.peerKey != null && e.peerKey != link.peerKey) {
      onNotice?.call('配对已变更，请重新发送。');
      return;
    }
    e.delivery = Delivery.queued;
    e.note = null;
    notifyListeners();
    await library.save(e);
    unawaited(_drain());
  }

  Future<void> favorite(Entry e) async {
    if (e.ephemeral || !_live(e)) return;
    e.star = !e.star;
    notifyListeners();
    await library.save(e);
  }

  Future<void> delete(Entry e) {
    if (e.ephemeral) return destroy(e);
    if (!messages.contains(e)) return Future.value();
    return _removeOnce(e, () => _deleteLocal(e));
  }

  Future<void> _deleteLocal(Entry e) async {
    if (e.active) {
      e.delivery = Delivery.cancelled;
      link.cancel(e.id);
    }
    await library.remove(e);
    _remove(e);
    notifyListeners();
    if (!desktop &&
        e.mine &&
        e.path != null &&
        p.isWithin(p.join(home.path, 'outbox', e.id), e.path!)) {
      try {
        await File(e.path!).delete();
      } on FileSystemException {
        /* Already removed. */
      }
    }
  }

  Future<void> shutdown() async {
    for (final e
        in messages
            .where((e) => e.ephemeral && !e.mine && e.readAt != null)
            .toList()) {
      await destroy(e);
    }
    await Future.wait(_removals.values.toList());
    _closed = true;
    _retryReceipt?.cancel();
    for (final t in _expiry.values) {
      t.cancel();
    }
    await savePrefs();
    await link.stop();
    await library.close();
  }
}

extension _ReverseLookup<T> on List<T> {
  T? lastWhereOrNull(bool Function(T e) test) {
    for (int i = length - 1; i >= 0; i--) {
      if (test(this[i])) return this[i];
    }
    return null;
  }
}
