import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'data/library.dart';
import 'data/local_vault.dart';
import 'data/message_alerts.dart';
import 'data/photo_group.dart';
import 'data/private_payload.dart';
import 'data/transfer_rate.dart';
import 'data/system_log.dart';
import 'data/update_preferences.dart';
import 'network/lan_link.dart';
// The analyzer and the three UI targets use Flutter. The standalone Dart
// runtime has dart:io but no dart:ui, so it can omit the whole renderer.
import 'runtime/flutter_host.dart'
    if (dart.library.ui) 'runtime/flutter_host.dart'
    if (dart.library.io) 'runtime/tray_host.dart';

part 'session/ephemeral.dart';
part 'session/outbox.dart';
part 'session/retention.dart';
part 'session/background.dart';
part 'session/message_actions.dart';
part 'session/groups.dart';

class TransferController extends SessionEvents {
  TransferController({
    required this.desktop,
    required this.home,
    required this.inbox,
    required this.library,
    this.vault,
    this.testPort,
    this.testPeerPort,
    this.loopback = false,
    SystemLog? systemLog,
    bool? ios,
  }) : systemLog = systemLog ?? SystemLog(home, memoryOnly: loopback),
       ios = !desktop && (ios ?? Platform.isIOS);
  final SystemLog systemLog;
  final bool desktop, loopback, ios;
  bool get supportsResident => !desktop && !ios;
  final int? testPort, testPeerPort;
  final Directory home, inbox;
  final Library library;
  final LocalVault? vault;
  late final LanLink link;
  late final frame = WindowFrame(desktop: desktop);
  final _threads = <String?, List<Entry>>{};
  final _drafts = <String, String>{};
  final _groupWorkers = <(String, String), Future<void>>{};
  final _groupTransfers = <(String, String), int>{};
  final _groupUpdates = <Future<void>>{};
  final _groupVersions = <String, int>{};
  void Function(String key)? onGroupRetired;
  bool _groupSelected = false;
  String? _chatKey;
  String? get chatKey => _chatKey ?? (ready ? link.peerKey : null);
  UpdatePreferences updatePreferences = const UpdatePreferences();
  int unreadCount(String key) => (_threads[key] ?? const <Entry>[])
      .where(
        (e) => !e.mine && e.readAt == null && (e.canReceipt || e.ephemeral),
      )
      .length;
  List<Entry> get messages => _thread(chatKey);
  List<Entry> _thread(String? key) =>
      _threads.putIfAbsent(key, () => <Entry>[]);
  Iterable<Entry> get _allMessages => _threads.values.expand((items) => items);
  List<Entry> _records(Entry e) => _threads[e.peerKey] ?? messages;
  bool switching = false;
  VoidCallback? onChatReset;
  VoidCallback? onLocalClear;
  bool Function()? canClearLocal;
  int clearEveryDays = 0;
  DateTime? nextClearAt, lastClearAt;
  Timer? _cleanupTimer;
  int _preparing = 0;
  Completer<void>? _outboxIdle;
  Future<void>? _closing;
  final _releasingVideo = <Entry, Future<void>>{};
  bool _sweepPending = false;
  Future<bool>? _cleanupTask;
  bool get clearing => _cleanupTask != null;
  bool get canHandOver =>
      ready &&
      _closing == null &&
      !_closed &&
      !starting &&
      !switching &&
      !clearing &&
      _preparing == 0 &&
      _draining == null &&
      _groupWorkers.isEmpty &&
      _groupUpdates.isEmpty &&
      !_flushing &&
      _sealing.isEmpty &&
      _removals.isEmpty &&
      _releasingVideo.isEmpty &&
      _playback.isEmpty &&
      incoming.isEmpty &&
      !link.busy;
  Future<void> Function(Entry)? releaseVideo;

  void _saveDraft() {
    final key = _chatKey;
    if (key == null) return;
    if (draft.isEmpty || burnMode) {
      _drafts.remove(key);
    } else {
      _drafts[key] = draft;
    }
  }

  void _activateChat(String? key, {bool group = false}) {
    if (_chatKey == key) return;
    _saveDraft();
    final legacy = !group && _chatKey == null && _drafts.isEmpty && !burnMode
        ? draft
        : '';
    _chatKey = key;
    _groupSelected = group;
    draft = key == null ? '' : _drafts[key] ?? legacy;
    replyTo = null;
    burnMode = false;
    if (!group && key != null && _threads[null]?.isNotEmpty == true) {
      final previous = _threads.remove(null)!;
      for (final entry in previous) {
        entry.peerKey = key;
        unawaited(library.save(entry));
      }
      messages.insertAll(0, previous);
    }
    onChatReset?.call();
    unawaited(syncBackground());
    unawaited(savePrefs());
  }

  Future<void> selectDevice(String? key) async {
    if (clearing || switching || (key == link.peerKey && !_groupSelected)) {
      return;
    }
    switching = true;
    _refresh();
    try {
      await savePrefs();
      await Future.wait(_sealing.values.toList());
      await link.selectPeer(key);
      _activateChat(link.peerKey);
    } finally {
      switching = false;
      _refresh();
      if (link.online) {
        unawaited(_drain());
        unawaited(_flushReceipts());
      }
    }
  }

  final _seen = <String>{};
  final _pending = <String, Receipt>{};
  final _opening = <String>{};
  final _playback = <Entry, File>{};
  final _abandoned = <Entry>{};
  final _sealing = <String, Future<void>>{};
  void Function(Entry)? onSealing;
  final _removals = <String, Future<void>>{};

  // Mark synchronously, before any file or database operation can yield.
  bool _live(Entry e) =>
      !_removals.containsKey(e.id) && _records(e).contains(e);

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
  bool burnMode = false;
  String? replyTo;

  Entry? referenced(String? id) => id == null
      ? null
      : messages.lastWhereOrNull((e) => e.id == id && e.peerKey == chatKey);

  void chooseReply(Entry? entry) {
    replyTo = entry?.id;
    _refresh();
  }

  void setBurnMode(bool value, String draftText) {
    if (value && _groupSelected) return;
    burnMode = value;
    draft = value ? '' : draftText;
    _refresh();
    unawaited(savePrefs());
  }

  Future<void> setDuration(int seconds) async {
    if (seconds < 5 || seconds > 60) throw const FormatException('请选择 5～60 秒');
    burnDuration = seconds;
    _refresh();
    await savePrefs();
  }

  String deviceName = '', nickname = '';
  Uint8List? _avatar;
  String? _encodedAvatar;
  Uint8List? get avatar => _avatar;
  set avatar(Uint8List? value) {
    _avatar = value == null
        ? null
        : Uint8List.fromList(value).asUnmodifiableView();
    _encodedAvatar = null;
  }

  Uint8List? get peerAvatar => link.peerAvatar;
  void Function(Entry entry, int index)? onRemoving;
  // An independent media window may still show a different conversation.
  // Invalidate it even for background or non-animated batch removals.
  void Function(Entry entry)? onMediaRemoved;

  void _refresh() {
    if (!_closed) notifyListeners();
  }

  bool _remove(Entry e) {
    final rows = _records(e);
    final idx = rows.indexOf(e);
    if (idx < 0) return false;
    if (replyTo == e.id) replyTo = null;
    rows.removeAt(idx);
    alerts.withdraw(e);
    if (!_closed && (e.picture || e.video)) onMediaRemoved?.call(e);
    if (!_closed && identical(rows, messages)) onRemoving?.call(e, idx);
    return true;
  }

  final _incoming = <String?, Map<String, (int, int)>>{};
  Map<String, (int, int)> get incoming =>
      _incoming.putIfAbsent(chatKey, () => {});
  bool ready = false,
      starting = false,
      paused = false,
      notifications = true,
      art = true,
      ctrlEnter = false;
  bool floating = true, blur = true, liquid = false, tilt = false;
  bool networkDenied = false;
  bool _wasOnline = false, _closed = false;
  Completer<void>? _draining;
  final _rates = <String, (Stopwatch, TransferRate)>{};
  final _largeTransfers = <String, Stopwatch>{};
  int transferRate(String id) => _rates[id]?.$2.bytesPerSecond ?? 0;
  String name = '', draft = '', issue = '';
  String? _lastPairCode;
  Appearance appearance = Appearance.system;
  Future<void> Function(List<String> paths)? onFiles;
  void Function(String text)? onText;
  void Function(String text)? onNotice;
  void Function(List<Entry>)? onNewEntry;
  bool foreground = true;
  bool notificationPreview = false;
  bool canScanPairingCode = true;
  bool _iosGuideCompleted = false;
  bool _iosNearbyEnabled = false;
  bool get permissionGuideCompleted =>
      ios ? _iosGuideCompleted : askedForBackground;
  bool askedForBackground = false,
      keepConnected = false,
      residentActive = false;
  (String?, bool)? _requestedBackground;
  Future<void> _residentUpdates = Future.value();
  bool Function()? showingNewest;
  bool Function()? privateVisible;
  late final alerts = MessageAlerts(
    visible: (key) =>
        !notifications ||
        _closed ||
        (key == chatKey && foreground && showingNewest?.call() == true),
    preview: () => notificationPreview,
    show: (alert) => unawaited(_notificationCall('notify', alert.toMap())),
    dismiss: (key) =>
        unawaited(_notificationCall('dismissNotification', {'peer': key})),
  );
  String get peer => currentGroup?.name ?? link.peerName ?? '其他设备';
  String get localIp => link.localIps.firstOrNull ?? '未连接网络';
  String get stateLabel {
    if (networkDenied) return '需要局域网权限';
    if (paused) return '已暂停连接';
    if (currentGroup case final group?) return groupStatus(group);
    if (link.online) return '局域网直连';
    if (!link.paired && link.qrRequest) return '请确认扫码配对';
    if (link.code != null) return '请核对配对码';
    if (link.connecting) return '正在连接';
    if (!link.running) return starting ? '正在启动' : '服务未启动';
    if (link.paired) return '设备离线 · 等待重连';
    return '等待设备配对';
  }

  Future<void> init() async {
    await systemLog.start();
    final profile = await library.prefs();
    updatePreferences = UpdatePreferences.read(profile['updates']);
    _loadRetention(profile);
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
        _encodedAvatar = photo;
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
    notificationPreview = profile['notificationPreview'] == true;
    askedForBackground = profile['askedForBackground'] == true;
    _iosGuideCompleted = profile['iosGuideCompleted'] == true;
    _iosNearbyEnabled = profile['iosNearbyEnabled'] == true;
    keepConnected =
        supportsResident &&
        askedForBackground &&
        profile['keepConnected'] == true;
    ctrlEnter = profile['ctrlEnter'] == true;
    _chatKey = profile['activePeer'] as String?;
    final drafts = profile['drafts'];
    if (drafts is Map) {
      for (final item in drafts.entries) {
        if (item.key is String && item.value is String) {
          _drafts[item.key as String] = item.value as String;
        }
      }
    }
    draft = _drafts[_chatKey] ?? profile['draft'] as String? ?? '';
    for (final e in await library.read()) {
      _thread(e.peerKey).add(e);
      _seen.add(e.id);
    }
    if (!profile.containsKey('activePeer') && _threads.length == 1) {
      _chatKey = _threads.keys.first;
    }
    link = LanLink(
      desktop: desktop,
      systemLog: systemLog,
      vault: vault,
      avatar: avatar,
      onReceipt: _handleReceipt,
      onGroupMessage: _receiveGroup,
      onGroupRead: _groupRead,
      onGroupProgress: _groupProgress,
      onGroupsChanged: _groupsChanged,
      name: name,
      home: home,
      inbox: inbox,
      loopbackOnly: loopback,
      interfaces: PlatformBridge.lanInterfaces,
      broadcastDiscovery: !ios,
      nearbyServices: loopback ? null : PlatformBridge.nearbyServices,
      enableNearby: !ios || _iosNearbyEnabled,
      port: loopback ? (testPort ?? 0) : 47871,
      loopbackPeerPort: testPeerPort,
      onChanged: _changed,
      onMessage: _receive,
      onProgress: _progress,
      hasMessage: _seen.contains,
    );
    await link.prepareStorage();
    _groupVersions.addEntries(groups.map((g) => MapEntry(g.key, g.revision)));
    _groupSelected = _groupVersions.containsKey(_chatKey);
    await checkRetention();
    await _restoreLifecycle();
    await _reconcileGroupQueues();
    ready = true;
  }

  Future<void> start({bool requestNetwork = false}) async {
    if (_closing != null || clearing || starting || link.running) return;
    starting = true;
    networkDenied = false;
    paused = false;
    issue = '';
    notifyListeners();
    try {
      if (Platform.isAndroid && !loopback) {
        // A skipped or denied guide must not immediately reopen system dialogs.
        if (requestNetwork) {
          await PlatformBridge.accepted('requestNetworkPermission');
        }
        final access = await PlatformBridge.permissionStatus();
        canScanPairingCode = access['cameraAvailable'] != false;
        if (access['network'] != true) {
          systemLog.record(
            LogEvent.networkPermission,
            level: LogLevel.warning,
            code: LogCode.denied,
            throttle: true,
          );
          networkDenied = true;
          return;
        }
        systemLog.record(LogEvent.networkPermission);
        if ((notifications || keepConnected) &&
            access['notifications'] != true) {
          notifications = false;
          if (keepConnected) onNotice?.call('系统通知未获允许，暂未开启常驻');
          keepConnected = false;
          await savePrefs();
        }
      }
      if (ios && !loopback) {
        // Do not block manual pairing if the optional camera check fails.
        try {
          final access = await PlatformBridge.permissionStatus();
          canScanPairingCode = access['cameraAvailable'] != false;
        } on MissingPluginException {
          // A host without a camera bridge still supports a manual address.
        } on PlatformException {
          // The scanner can report an unavailable camera when opened.
        } on FormatException {
          // Leave the manual address available.
        }
      }
      await link.start();
      await syncBackground();
      if (link.paired) unawaited(_drain());
    } catch (e) {
      systemLog.failure(LogEvent.listen, e);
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
    await syncBackground();
    notifyListeners();
  }

  Future<void> forget() async {
    if (_groupSelected) throw const LanException('请从设备列表选择要解除配对的设备');
    if (switching || clearing) return;
    switching = true;
    _refresh();
    try {
      if (chatKey case final key?) await link.groups.prepareUnpair(key);
      await _forgetDevice();
    } finally {
      switching = false;
      _refresh();
    }
  }

  Future<void> _forgetDevice() async {
    replyTo = null;
    burnMode = false;
    if (chatKey case final key?) alerts.clear(key);
    await pause();
    for (final e in messages.where((m) => m.active && !m.ephemeral).toList()) {
      e.delivery = Delivery.cancelled;
      await library.save(e);
    }
    for (final m in messages.where((e) => e.ephemeral).toList()) {
      await destroy(m, inform: false);
    }
    final retired = _pending.values.where((r) => r.peer == _chatKey).toList();
    for (final receipt in retired) {
      await library.completeReceipt(receipt);
      _pending.remove(receipt.id);
    }
    draft = '';
    _drafts.remove(_chatKey);
    await link.forget();
    _activateChat(link.peerKey);
    await start();
  }

  Future<void> savePrefs() async {
    if (clearing || _closed) return;
    _saveDraft();
    await library.writePrefs(_profile());
  }

  Map<String, Object?> _profile() => {
    'updates': updatePreferences.toMap(),
    'clearEveryDays': clearEveryDays,
    'nextClearAt': ?nextClearAt?.millisecondsSinceEpoch,
    'lastClearAt': ?lastClearAt?.millisecondsSinceEpoch,
    'sweepPending': _sweepPending,
    'activePeer': _chatKey,
    'drafts': Map.of(_drafts),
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
    'notificationPreview': notificationPreview,
    'askedForBackground': askedForBackground,
    if (ios) 'iosGuideCompleted': _iosGuideCompleted,
    if (ios) 'iosNearbyEnabled': _iosNearbyEnabled,
    'keepConnected': keepConnected,
    'nickname': nickname,
    'burnDuration': burnDuration,
    if (avatar != null) 'avatar': _encodedAvatar ??= base64Encode(avatar!),
    'draft': burnMode || _chatKey != null ? '' : draft,
  };

  void setAppearance(Appearance value) {
    appearance = value;
    notifyListeners();
    unawaited(savePrefs());
  }

  Future<void> setUpdatePreferences(UpdatePreferences value) async {
    if (clearing || _closed || _closing != null) {
      throw StateError('暂时无法保存更新偏好');
    }
    final previous = updatePreferences;
    updatePreferences = value;
    try {
      await savePrefs();
    } catch (_) {
      if (identical(updatePreferences, value)) updatePreferences = previous;
      rethrow;
    }
    _refresh();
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
    bool? previewNotifications,
  }) async {
    if (notify &&
        !notifications &&
        (Platform.isAndroid || (ios && !loopback))) {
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
    if (!notify || (notificationPreview && previewNotifications == false)) {
      alerts.clearAll();
      _clearTransferNotices();
      unawaited(_notificationCall('dismissAllNotifications', {}));
    }
    notifications = notify;
    notificationPreview = previewNotifications ?? notificationPreview;
    link.updateProfile(name, avatar);
    notifyListeners();
    await savePrefs();
  }

  /// A manual search is also an explicit request to use the local network.
  /// Persist this preference, never infer an OS grant from it.
  void findNearby() {
    if (ios && !_iosNearbyEnabled) {
      _iosNearbyEnabled = true;
      if (_iosGuideCompleted) unawaited(savePrefs());
    }
    link.enableNearby();
  }

  /// Completion is an app preference, never evidence of an OS grant.
  Future<void> completePermissionGuide(bool notify, bool keep) async {
    if (desktop || clearing || _closed) throw StateError('Setup unavailable');
    final previous = (
      notifications,
      _iosGuideCompleted,
      askedForBackground,
      keepConnected,
    );
    notifications = notify;
    try {
      if (ios) {
        _iosGuideCompleted = true;
        await savePrefs();
      } else {
        await chooseBackground(keep, requestPermission: false);
      }
    } catch (_) {
      notifications = previous.$1;
      _iosGuideCompleted = previous.$2;
      askedForBackground = previous.$3;
      keepConnected = previous.$4;
      rethrow;
    }
  }

  void _changed() {
    if (_closed) return;
    if (!_groupSelected && (link.running || link.paired)) {
      _activateChat(link.peerKey);
    }
    unawaited(syncBackground());
    if (!link.online && _wasOnline) {
      for (final key
          in _incoming.keys
              .where((k) => !_groupVersions.containsKey(k))
              .toList()) {
        for (final id in _incoming.remove(key)!.keys) {
          _rates.remove(id);
          _finishTransferNotice(id);
        }
      }
    }
    final request = link.qrRequest ? 'scan' : link.code;
    if (request != null && request != _lastPairCode && !foreground) {
      unawaited(
        _notify(
          '设备配对',
          link.qrRequest ? '对方已扫码，请在同频内确认配对。' : '请打开同频，核对两台设备上的配对码。',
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
    if (notifications) {
      await _notificationCall('notify', {'title': title, 'body': text});
    }
  }

  Future<void> _notificationCall(
    String method,
    Map<String, Object> args,
  ) async {
    if (loopback) return;
    try {
      await PlatformBridge.call(method, args);
    } on PlatformException {
      // Delivery remains independent of host notification permissions.
    } on MissingPluginException {
      // A client without native notifications still supports chat.
    }
  }

  Future<void> _receive(
    LanMessage raw, {
    LanGroup? room,
    GroupMember? author,
  }) async {
    if (clearing) throw const LanException('正在清理本机记录');
    if (_seen.contains(raw.id)) return;
    final now = DateTime.now();
    final key = room?.key ?? link.peerKey;
    final sender = room?.name ?? link.peerName ?? '其他设备';
    if (key == null) throw const LanException('未配对的设备');
    final burn = raw.burnSeconds > 0;
    final image = raw.path != null;
    String? local = raw.path;
    if (burn && !image) {
      final file = await _privateFile('.txt');
      try {
        await _storeText(raw.id, file, raw.text!);
      } catch (_) {
        await file.delete();
        rethrow;
      }
      local = file.path;
    }
    final m = Entry(
      id: raw.id,
      replyTo: raw.replyTo,
      photoGroup: !burn && raw.name != null && isPhotoName(raw.name!)
          ? raw.photoGroup
          : null,
      mine: false,
      date: raw.sentAt ?? now,
      storedAt: now,
      peerKey: key,
      group: author == null
          ? null
          : GroupDelivery(author.id, link.groups.nameOf(author), const []),
      canReceipt: room != null || link.supportsReceipts,
      burnSeconds: raw.burnSeconds,
      imageOnly: burn && image && !raw.video,
      videoOnly: burn && raw.video,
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
    _thread(key).add(m);
    if (!_closed && notifications && !loopback) alerts.receive(m, sender);
    if (_closed) return;
    _incoming[key]?.remove(m.id);
    notifyListeners();
    if (key == _chatKey) onNewEntry?.call([m]);
  }

  void _clearTransferNotices() {
    if (_largeTransfers.isEmpty) return;
    _largeTransfers.clear();
    unawaited(_notificationCall('transferProgress', {}));
  }

  void _finishTransferNotice(String id) {
    if (_largeTransfers.remove(id) != null) {
      unawaited(_notificationCall('transferProgress', {'id': id}));
    }
  }

  void _androidProgress(
    String id,
    int bytes,
    int total,
    bool sending,
    String? key,
  ) {
    if (!Platform.isAndroid ||
        loopback ||
        !notifications ||
        total < 8 * 1024 * 1024) {
      return;
    }
    if (bytes < 0 || bytes >= total) {
      _finishTransferNotice(id);
      return;
    }
    final first = !_largeTransfers.containsKey(id);
    final clock = _largeTransfers.putIfAbsent(id, () => Stopwatch()..start());
    if (!first && bytes > 0 && clock.elapsedMilliseconds < 850) return;
    clock.reset();
    final speed = transferRate(id);
    final percent = bytes * 100 ~/ total;
    final label = sending ? '发送' : '接收';
    unawaited(
      _notificationCall('transferProgress', {
        'id': id,
        'peer': key ?? '',
        'title': '同频 · 正在$label',
        'percent': percent,
        'detail':
            '$label $percent%${speed == 0 ? '' : ' · ${formatSize(speed)}/s'}',
      }),
    );
  }

  void _progress(String id, int bytes, int total, {String? room}) {
    if (_closed) return;
    final key = room ?? link.peerKey;
    final incoming = _incoming.putIfAbsent(key, () => {});
    final sending = _thread(key).lastWhereOrNull((m) => m.id == id && m.mine);
    if (sending != null) {
      sending.transferred = bytes;
    } else if (bytes < 0 || bytes >= total) {
      incoming.remove(id);
    } else {
      incoming[id] = (bytes, total);
    }
    if (bytes < 0 || bytes >= total) {
      _rates.remove(id);
    } else if (bytes == 0 || !_rates.containsKey(id)) {
      _rates[id] = (Stopwatch()..start(), TransferRate(initialBytes: bytes));
    } else if (_rates[id] case (final clock, final rate)) {
      rate.sample(bytes, clock.elapsedMicroseconds);
    }
    _androidProgress(id, bytes, total, sending != null, key);
    // The transport already limits samples per direction to one every 90 ms.
    notifyListeners();
  }

  Future<void> _drain() async {
    if (_closing != null || clearing || _draining != null || _closed) return;
    _draining = Completer<void>();
    try {
      while (link.online && _closing == null && !_closed && !switching) {
        final e = _thread(link.peerKey)
            .where(
              (m) =>
                  m.mine &&
                  m.group == null &&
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
          e.canReceipt = link.supportsReceipts;
          if (e.text != null || e.ephemeral && !e.imageOnly && !e.videoOnly) {
            final value = e.text ?? await _readPrivateText(e);
            if (!_live(e) ||
                e.delivery == Delivery.cancelled ||
                switching ||
                !link.online ||
                e.peerKey != link.peerKey) {
              if (e.delivery == Delivery.sending) e.delivery = Delivery.queued;
              continue;
            }
            await link.sendText(
              e.id,
              value,
              sentAt: e.date,
              replyTo: e.replyTo,
              burnSeconds: e.burnSeconds,
            );
          } else {
            if (!await File(e.path!).exists()) {
              throw const FileSystemException();
            }
            if (!_live(e) ||
                e.delivery == Delivery.cancelled ||
                switching ||
                !link.online ||
                e.peerKey != link.peerKey) {
              if (e.delivery == Delivery.sending) e.delivery = Delivery.queued;
              continue;
            }
            await link.sendFile(
              e.id,
              e.path!,
              name: e.ephemeral ? 'media${p.extension(e.path!)}' : e.fileName,
              video: e.videoOnly,
              photoGroup: e.photoGroup,
              sentAt: e.date,
              replyTo: e.replyTo,
              burnSeconds: e.burnSeconds,
            );
          }
          e.delivery = Delivery.sent;
          systemLog.record(LogEvent.send, throttle: true);
          // Sender previews use the private copy until the reader's timer expires.
        } catch (err) {
          if (e.delivery != Delivery.cancelled && e.readAt == null) {
            e.delivery = err is TransferDeclined
                ? Delivery.cancelled
                : link.online && !switching && link.peerKey == e.peerKey
                ? Delivery.failed
                : Delivery.queued;
            if (e.delivery == Delivery.failed) {
              systemLog.failure(
                LogEvent.send,
                err,
                prompt: true,
                throttle: true,
              );
            } else if (e.delivery == Delivery.queued) {
              systemLog.failure(
                LogEvent.send,
                err,
                warning: true,
                throttle: true,
              );
            }
            e.note = err is FileSystemException
                ? '文件不可用'
                : err is LanException
                ? err.message
                : '发送未完成';
          }
        } finally {
          _rates.remove(e.id);
          _finishTransferNotice(e.id);
          if (_live(e)) await library.save(e);
          if (!_closed) notifyListeners();
        }
      }
    } finally {
      _draining!.complete();
      _draining = null;
    }
  }

  Future<void> cancel(Entry e) async {
    if (e.ephemeral) {
      await destroy(e);
      return;
    }
    e.delivery = Delivery.cancelled;
    _cancelTransfer(e);
    notifyListeners();
    await library.save(e);
  }

  Future<void> retry(Entry e) async {
    if (e.group != null) return _retryGroup(e);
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
    if (e.ephemeral || !_live(e) || _sealing.containsKey(e.id)) return;
    e.star = !e.star;
    notifyListeners();
    await library.save(e);
  }

  List<Entry> get clipboardEntries => messages
      .where((e) => !e.ephemeral && e.text != null)
      .toList(growable: false);

  Future<void> favoriteBatch(List<Entry> confirmed, bool value) async {
    if (confirmed.any((e) => e.ephemeral)) return;
    final items = confirmed.toSet();
    final rows = messages
        .where(
          (m) =>
              items.contains(m) &&
              !m.ephemeral &&
              m.star != value &&
              !_removals.containsKey(m.id) &&
              !_sealing.containsKey(m.id),
        )
        .toList();
    if (rows.isEmpty) return;
    await library.setStars(rows.map((e) => e.id), value);
    for (final entry in rows) {
      entry.star = value;
    }
    _refresh();
  }

  Future<int> clearClipboard(List<Entry> confirmed) => deleteBatch(
    confirmed.where((e) => e.text != null && !e.ephemeral).toList(),
    animate: false,
  );

  Future<int> deleteBatch(
    List<Entry> confirmed, {
    bool forBoth = false,
    bool animate = true,
  }) async {
    final rows = messages;
    final permitted = confirmed.toSet();
    final targets = rows
        .where(
          (m) =>
              permitted.contains(m) &&
              !_removals.containsKey(m.id) &&
              !_sealing.containsKey(m.id),
        )
        .toSet();
    if (targets.isEmpty) return 0;
    final events = <Receipt>[];
    if (forBoth) {
      final now = DateTime.now();
      for (final e in targets) {
        final legacyBurn =
            e.ephemeral &&
            link.online &&
            link.supportsBurn &&
            !link.supportsActions;
        if (!legacyBurn) _requireActions(e);
        if (!belongsToPeer(e)) throw const LanException('设备已切换');
        events.add(
          Receipt(e.id, e.peerKey!, legacyBurn ? 'burned' : 'deleted', now),
        );
      }
    }
    final task = Future<void>.microtask(() async {
      for (final e in targets) {
        if (e.active) {
          e.delivery = Delivery.cancelled;
          _cancelTransfer(e);
        }
      }
      await library.removeEntries(targets.map((e) => e.id), events);
      for (final r in events) {
        _pending[r.id] = r;
      }
      if (events.isNotEmpty) unawaited(_flushReceipts());
      final current = identical(rows, messages);
      var kept = 0;
      for (final e in rows) {
        if (!targets.contains(e)) {
          kept++;
          continue;
        }
        _expiry.remove(e.id)?.cancel();
        if (current && replyTo == e.id) replyTo = null;
        alerts.withdraw(e);
        if (!_closed && (e.picture || e.video)) onMediaRemoved?.call(e);
        if (animate && current && !_closed) onRemoving?.call(e, kept);
      }
      rows.removeWhere(targets.contains);
      _refresh();
      for (final e in targets) {
        if (e.path != null) await _removeOwnedCopy(e);
      }
    });
    for (final e in targets) {
      _removals[e.id] = task;
    }
    try {
      await task;
      return targets.length;
    } finally {
      for (final e in targets) {
        _removals.remove(e.id);
      }
    }
  }

  bool belongsToPeer(Entry e) =>
      link.paired && e.peerKey != null && e.peerKey == link.peerKey;

  void _requireActions(Entry e) {
    if (!belongsToPeer(e)) {
      throw const LanException('这条消息不属于当前配对的设备');
    }
    if (link.online && !link.supportsActions) {
      throw const LanException('请将另一台设备更新到新版同频');
    }
  }

  Future<void> delete(Entry e, {bool forBoth = false}) {
    final pending = _sealing[e.id];
    if (pending != null) {
      return pending.then((_) async {
        final current = referenced(e.id);
        if (current != null) await delete(current, forBoth: forBoth);
      });
    }
    if (!_records(e).contains(e)) return Future.value();
    if (forBoth) {
      if (e.ephemeral &&
          link.online &&
          !link.supportsActions &&
          link.supportsBurn) {
        return destroy(e);
      }
      _requireActions(e);
    }
    return _removeOnce(e, () => _deleteRecord(e, forBoth));
  }

  Future<void> _deleteRecord(Entry e, bool forBoth) async {
    _expiry.remove(e.id)?.cancel();
    if (e.active) {
      e.delivery = Delivery.cancelled;
      _cancelTransfer(e);
    }
    if (forBoth) {
      final r = Receipt(e.id, e.peerKey!, 'deleted', DateTime.now());
      await library.changeWithReceipt(e, r, remove: true);
      _pending[e.id] = r;
      unawaited(_flushReceipts());
    } else {
      await library.remove(e);
    }
    _remove(e);
    _refresh();
    await _removeOwnedCopy(e);
  }

  Future<void> _removeOwnedCopy(Entry e) async {
    if (e.ephemeral) {
      try {
        await _discardPayload(e);
      } on FileSystemException {
        onNotice?.call('应用内临时文件将在下次启动时清理');
      }
      return;
    }
    if (_ownsOutboxCopy(e, home, desktop)) {
      try {
        await File(e.path!).delete();
      } on FileSystemException {
        /* Already removed. */
      }
    }
  }

  Future<void> shutdown() =>
      _closing ??= Future<void>.microtask(_shutdown)
          .whenComplete(systemLog.close);

  Future<void> _shutdown() async {
    foreground = false;
    await _cleanupTask;
    _cleanupTimer?.cancel();
    await _outboxIdle?.future;
    if (desktop && _editedDrafts.isNotEmpty) {
      await discardPickerFiles(_editedDrafts.toList(), home);
    }
    for (final e in _playback.keys.toList()) {
      await closeVideo(e);
    }
    for (final e
        in _allMessages
            .where((e) => e.ephemeral && !e.mine && e.readAt != null)
            .toList()) {
      await destroy(e);
    }
    await Future.wait(_sealing.values.toList());
    await Future.wait(_removals.values.toList());
    _closed = true;
    await syncBackground(force: true);
    alerts.clearAll();
    _clearTransferNotices();
    _retryReceipt?.cancel();
    for (final t in _expiry.values) {
      t.cancel();
    }
    _saveDraft();
    await library.writePrefs(_profile());
    await link.stop();
    await Future.wait(_groupWorkers.values.toList());
    await Future.wait(_groupUpdates.toList());
    await Future.wait(_releasingVideo.values.toList());
    // An ACK or disconnect can finish while the last outbox update is pending.
    await _draining?.future;
    await library.close();
    vault?.dispose();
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
