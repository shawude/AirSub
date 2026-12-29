import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'data/library.dart';
import 'data/platform_bridge.dart';
import 'data/window_frame.dart';
import 'network/lan_link.dart';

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
  final incoming = <String, (int, int)>{};
  bool ready = false,
      starting = false,
      paused = false,
      notifications = true,
      art = true,
      ctrlEnter = false;
  bool floating = true, blur = true, liquid = true, tilt = true;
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
  String get localIp => link.localIps.firstWhere(
    (ip) => ip.startsWith('192.168.'),
    orElse: () => link.localIps.firstOrNull ?? '未连接网络',
  );
  String get stateLabel {
    if (paused) return '已暂停连接';
    if (link.online) return '局域网直连';
    if (link.code != null) return '请核对配对码';
    if (link.connecting) return '正在连接';
    if (!link.running) return starting ? '正在启动' : '服务未启动';
    if (link.paired) return '设备离线 · 等待重连';
    return desktop ? '等待手机配对' : '尚未配对';
  }

  Future<void> init() async {
    final profile = await library.prefs();
    name = profile['name'] as String? ?? (desktop ? '我的电脑' : '我的手机');
    appearance = Appearance.values.byName(
      profile['theme'] as String? ?? 'system',
    );
    frame.restorePreference(profile['customTitleBar'] != false);
    art = profile['art'] != false;
    floating = profile['floating'] != false;
    blur = profile['blur'] != false;
    liquid = profile['liquid'] != false;
    tilt = profile['tilt'] != false;
    notifications = profile['notifications'] != false;
    ctrlEnter = profile['ctrlEnter'] == true;
    draft = profile['draft'] as String? ?? '';
    messages.addAll(await library.read());
    _seen.addAll(messages.map((e) => e.id));
    link = LanLink(
      host: desktop,
      name: name,
      home: home,
      inbox: inbox,
      loopbackOnly: loopback,
      port: testPort ?? 47871,
      onChanged: _changed,
      onMessage: _receive,
      onProgress: _progress,
      hasMessage: _seen.contains,
    );
    ready = true;
  }

  Future<void> start() async {
    if (starting || link.running) return;
    starting = true;
    paused = false;
    issue = '';
    notifyListeners();
    try {
      if (Platform.isAndroid && !loopback) {
        if (!await PlatformBridge.accepted('requestNetworkPermission')) {
          issue = '请在系统设置中允许同频访问局域网，然后重试。';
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

  Future<void> pause() async {
    paused = true;
    await link.stop();
    notifyListeners();
  }

  Future<void> forget() async {
    await pause();
    for (final e in messages.where((m) => m.active)) {
      e.delivery = Delivery.cancelled;
      await library.save(e);
    }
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
      'liquid': liquid,
      'tilt': tilt,
      'ctrlEnter': ctrlEnter,
      'notifications': notifications,
      'name': name,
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
    required bool picture,
    required bool useCtrl,
    required bool notify,
    required bool useFloating,
    required bool useBlur,
    required bool useGlass,
    required bool useTilt,
    bool? customTitleBar,
  }) async {
    if (deviceName.trim().isEmpty) return;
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
    name = deviceName.trim();
    art = picture;
    ctrlEnter = useCtrl;
    floating = useFloating;
    blur = useBlur;
    liquid = useGlass;
    tilt = useTilt;
    notifications = notify;
    link.rename(name);
    notifyListeners();
    await savePrefs();
  }

  void _changed() {
    if (_closed) return;
    if (!link.online) incoming.clear();
    if (link.code != null && link.code != _lastPairCode && !foreground) {
      unawaited(_notify('设备配对', '请打开同频，核对两台设备上的配对码。'));
    }
    _lastPairCode = link.code;
    final shouldDrain = link.online && !_wasOnline;
    _wasOnline = link.online;
    notifyListeners();
    if (shouldDrain) unawaited(_drain());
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
    final m = Entry(
      id: raw.id,
      mine: false,
      date: DateTime.now(),
      text: raw.text,
      path: raw.path,
      fileName: raw.name,
      size: raw.size,
    );
    await library.save(m);
    _seen.add(m.id);
    messages.add(m);
    incoming.remove(m.id);
    notifyListeners();
    onNewEntry?.call();
    if (desktop || !foreground) {
      unawaited(
        _notify(peer, m.fileName == null ? '收到一条新消息' : '收到文件  ${m.fileName}'),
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
        fileName: name,
        size: await File(sendPath).length(),
        delivery: Delivery.queued,
      ),
    );
  }

  Future<void> _queue(Entry m) async {
    if (!link.paired) throw const LanException('请先配对设备');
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
            .where((m) => m.mine && m.delivery == Delivery.queued)
            .firstOrNull;
        if (e == null) break;
        e.delivery = Delivery.sending;
        e.transferred = 0;
        e.note = null;
        notifyListeners();
        try {
          if (e.text != null) {
            await link.sendText(e.id, e.text!);
          } else {
            if (!await File(e.path!).exists()) {
              throw const FileSystemException();
            }
            if (e.delivery == Delivery.cancelled) continue;
            await link.sendFile(e.id, e.path!, name: e.fileName);
          }
          e.delivery = Delivery.sent;
        } catch (err) {
          if (e.delivery != Delivery.cancelled) {
            e.delivery = link.online ? Delivery.failed : Delivery.queued;
            e.note = err is FileSystemException ? '文件不可用' : '发送未完成';
          }
        } finally {
          if (messages.contains(e)) await library.save(e);
          if (!_closed) notifyListeners();
        }
      }
    } finally {
      _draining = false;
    }
  }

  Future<void> cancel(Entry e) async {
    e.delivery = Delivery.cancelled;
    link.cancel(e.id);
    notifyListeners();
    await library.save(e);
  }

  Future<void> retry(Entry e) async {
    if (!link.paired) return;
    e.delivery = Delivery.queued;
    e.note = null;
    notifyListeners();
    await library.save(e);
    unawaited(_drain());
  }

  Future<void> favorite(Entry e) async {
    e.star = !e.star;
    notifyListeners();
    await library.save(e);
  }

  Future<void> delete(Entry e) async {
    if (e.active) await cancel(e);
    await library.remove(e);
    messages.remove(e);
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
    _closed = true;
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
