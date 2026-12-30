import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart' show CryptoUtils, X509Utils;
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/ecc/api.dart' show ECPrivateKey, ECPublicKey;

import '../data/local_vault.dart';
import '../data/photo_group.dart';
import '../data/private_payload.dart';
import '../data/system_log.dart';

part 'identity.dart';
part 'discovery.dart';
part 'session.dart';
part 'transfer.dart';
part 'partial_files.dart';
part 'metadata.dart';
part 'groups.dart';
part 'group_transport.dart';

/// A message is acknowledged only after the receiving app has persisted it.
class LanMessage {
  const LanMessage({
    required this.id,
    this.text,
    this.name,
    this.path,
    this.size = 0,
    this.sentAt,
    this.burnSeconds = 0,
    this.replyTo,
    this.photoGroup,
    this.video = false,
  });
  final String id;
  final String? text;
  final String? name;
  final String? path;
  final int size;
  final DateTime? sentAt;
  final int burnSeconds;

  /// Only true for a negotiated private video transfer.
  final bool video;

  /// Opaque original message ID; no quoted text or attachment is sent.
  final String? replyTo;
  final PhotoGroup? photoGroup;
}

class LanDevice {
  const LanDevice(
    this.name,
    this.ip, {
    this.invited = false,
    this.desktop = false,
    this.inviteOnly = false,
  });
  final bool invited, desktop, inviteOnly;
  final String name;
  final String ip;
}

class LanException implements Exception {
  const LanException(this.message);
  final String message;
  @override
  String toString() => message;
}

class TransferDeclined extends LanException {
  const TransferDeclined() : super('对方取消了传输');
}

/// Publish the local service and return the latest resolved IPv4 addresses.
/// Port zero stops publication and browsing. Null means discovery unavailable.
typedef NearbyServices = Future<List<String>?> Function(int port);

/// One selected private session plus independent member-to-member group links.
/// Discovery is optional and is never used as a source of trust.
class LanLink {
  LanLink({
    required this.desktop,
    required String name,
    required Directory home,
    required this.inbox,
    required this.onChanged,
    required this.onMessage,
    required this.onProgress,
    LocalVault? vault,
    this.hasMessage,
    this.onReceipt,
    this.onGroupMessage,
    this.onGroupRead,
    this.onGroupProgress,
    this.onGroupsChanged,
    Uint8List? avatar,
    this.loopbackOnly = false,
    this.broadcastDiscovery = true,
    this.nearbyServices,
    this.loopbackPeerPort,
    bool enableNearby = true,
    this.interfaces,
    this.systemLog,
    this._port = 47871,
  }) : assert(loopbackOnly || loopbackPeerPort == null),
       _nearbyEnabled = enableNearby,
       _name = _displayName(name),
       _avatar = _thumbnail(avatar),
       _burn = Directory(p.join(home.path, 'burn')),
       _store = _Store(Directory(p.join(home.path, 'link')), vault);

  final bool desktop;
  final SystemLog? systemLog;
  final bool loopbackOnly;
  // Direct pairing and pinned reconnection do not require UDP broadcast.
  final bool broadcastDiscovery;
  final NearbyServices? nearbyServices;
  // Loopback fixtures share an address and therefore use distinct ports.
  final int? loopbackPeerPort;
  final Future<List<LanInterface>?> Function()? interfaces;
  final Directory inbox;
  final void Function() onChanged;
  final Future<void> Function(LanMessage message) onMessage;
  final void Function(String id, int bytes, int total) onProgress;
  final bool Function(String id)? hasMessage;
  final Future<void> Function(String id, String type, DateTime at)? onReceipt;
  final Future<void> Function(String group, String sender, LanMessage message)?
  onGroupMessage;
  final Future<void> Function(
    String group,
    String sender,
    String id,
    DateTime at,
  )?
  onGroupRead;
  final void Function(
    String group,
    String sender,
    String id,
    int bytes,
    int total,
  )?
  onGroupProgress;
  final void Function()? onGroupsChanged;
  late final groups = GroupLinks._(this);
  final Directory _burn;
  Uint8List? _avatar;
  final _Store _store;
  final int _port;
  String _name;
  _Peer? get _peer => _store.selected;
  final _finishing = <Future<void>>{};
  final _declined = <(String?, String)>{};
  bool _switching = false;
  Future<void> _selection = Future<void>.value();
  _Session? _session;
  _Identity? _identity;
  SecureServerSocket? _server;
  RawDatagramSocket? _discovery;
  int? _openingDiscovery;
  bool _nearbyEnabled;
  bool _servicesReady = false, _published = false;
  Object? _polling;
  List<String> _resolved = const [];
  bool get nearbyEnabled => _nearbyEnabled || paired || groups._active;
  bool get discoveryReady =>
      _discovery != null && (broadcastDiscovery || _servicesReady);
  // Both v1 peers store the listener's certificate pin. This captures the
  // direction independently for each saved pairing, including older clients.
  bool get _acceptsPair => _peer == null || _peer!.pin == _identity?.pin;
  bool get _shouldReconnect => paired && !_acceptsPair;
  int _destination(String ip) =>
      loopbackOnly ? (loopbackPeerPort ?? _nearby[ip]?.port ?? _port) : _port;
  Timer? _timer;
  String? _query;
  int _epoch = 0;
  int _attempt = 0;
  bool _dialing = false;
  SecureSocket? _crossed;
  bool _ready = false;
  String? _address;
  String? _error;
  List<String> _ips = const [];
  final _nearby = <String, _Candidate>{};
  List<LanInterface> _routes = const [];
  final _qrLifetime = Stopwatch();
  String? _qrTicket;
  bool get qrRequest => _session?.scanPending ?? false;
  bool get pendingApproval => code != null || qrRequest;
  String? get pairingQr {
    if (_server == null ||
        paired ||
        connecting ||
        !running ||
        _ips.isEmpty ||
        _qrTicket == null) {
      return null;
    }
    return 'airsub://pair/1/${_ips.first}/${_identity!.pin}/$_qrTicket';
  }

  int get port => _server?.port ?? _port;
  bool get running => _ready;
  bool get online => _session?.online ?? false;
  bool get paired => _peer != null;
  // During setup the chosen name helps identify the device. A paired
  // device publishes its full profile only inside an authenticated session.
  String get discoveryName => paired ? (desktop ? '已配对电脑' : '已配对手机') : _name;
  List<PairedDevice> get pairedDevices => _store.devices;
  bool get supportsReceipts => online && _session!._receipts;
  bool get supportsBurn => online && _session!._privateMessages;
  bool get supportsActions => online && _session!._actions;
  bool get supportsBurnVideo => online && _session!._privateVideo;
  String? get peerKey => _peer?.queueId;
  Uint8List? get peerAvatar => _peer?.avatar;
  bool get connecting => _dialing || (_session != null && !online);
  bool get busy {
    final s = _session;
    return groups.busy ||
        _switching ||
        connecting ||
        (s != null &&
            (s._in != null ||
                s._out != null ||
                s._receiving ||
                s._receiptBacklog != 0 ||
                s._receiptAcks.isNotEmpty));
  }

  String? get code => _session?.code;
  String? get peerName => _peer?.name ?? _session?.peerName;
  String? get peerIp =>
      online ? _session!.ip : _peer?.ip ?? _session?.ip ?? _address;
  String? get error => _error;
  List<String> get localIps => _ips;
  List<LanDevice> get devices => [
    for (final entry in _nearby.entries)
      LanDevice(
        entry.value.name,
        entry.key,
        invited: entry.value.invited,
        desktop: entry.value.desktop,
        inviteOnly: entry.value.pin == null,
      ),
  ];

  _Session get _active {
    final current = _session;
    if (current == null || !current.online) {
      throw const LanException('对方尚未连接');
    }
    return current;
  }

  Future<void> sendText(
    String id,
    String text, {
    DateTime? sentAt,
    int burnSeconds = 0,
    String? replyTo,
  }) async => _active.sendText(
    id,
    text,
    sentAt ?? DateTime.now(),
    burnSeconds,
    replyTo,
  );

  Future<void> sendFile(
    String id,
    String path, {
    String? name,
    DateTime? sentAt,
    int burnSeconds = 0,
    String? replyTo,
    PhotoGroup? photoGroup,
    bool video = false,
  }) async => _active.sendFile(
    id,
    File(path),
    name ?? p.basename(path),
    sentAt ?? DateTime.now(),
    burnSeconds,
    replyTo,
    video,
    photoGroup,
  );

  Future<void> sendReceipt(String id, String type, DateTime at) async =>
      _active.receipt(id, type, at);

  void setAvatar(Uint8List? avatar) => updateProfile(_name, avatar);

  void updateProfile(String name, Uint8List? avatar) {
    final label = _displayName(name);
    final photo = _thumbnail(avatar);
    if (label == _name && _equalBytes(photo, _avatar)) return;
    _name = label;
    _avatar = photo;
    _session?.syncProfile();
    groups._syncProfiles();
  }

  void cancel(String id) => _session?.cancel(id);
  Future<void> confirm() async => _session?.confirm();
  Future<void> reject() async {
    if (_dialing && _session == null) {
      _attempt++;
      _discardCrossed();
      _dialing = false;
      _address = null;
      onChanged();
      return;
    }
    await _session?.reject();
  }

  void rename(String name) => updateProfile(name, _avatar);

  Future<void> prepareStorage() async {
    await _store.upgrade();
    if (onGroupMessage != null) await groups._load();
  }

  static bool _storageFailure(Object error) =>
      error is FileSystemException || error is VaultUnavailable;

  Future<void> start() async {
    if (running) return;
    final epoch = ++_epoch;
    _error = null;
    try {
      await prepareStorage();
      await _store.loadPeers();
      await _cleanPartials();
      await _refreshIps(epoch);
      if (epoch != _epoch) return;
      _identity = await _store.identity();
      if (epoch != _epoch) return;
      final server = await _listenForPeer(epoch);
      if (epoch != _epoch) {
        await server.close();
        return;
      }
      _server = server;
      systemLog?.record(LogEvent.listen);
      server.listen(
        (socket) {
          if (epoch != _epoch) {
            socket.destroy();
          } else if (socket.selectedProtocol != null) {
            groups._accept(socket);
          } else if (_switching || !_acceptsPair) {
            socket.destroy();
          } else {
            _accept(socket);
          }
        },
        onError: (Object error) {
          // An individual failed handshake must not stop other connections.
          if (epoch == _epoch) {
            systemLog?.failure(
              LogEvent.incoming,
              error,
              warning: true,
              throttle: true,
            );
          }
        },
      );
      if (_useDatagrams) await _initDiscovery(epoch);
      if (epoch != _epoch) return;
      _ready = true;
      groups._start();
      _renewTicket();
      onChanged();
      discover();
      _timer = Timer.periodic(const Duration(seconds: 2), (t) {
        if (epoch != _epoch) return;
        if (t.tick % 3 == 0) unawaited(_refreshIps(epoch));
        if (!paired && !connecting && _qrLifetime.elapsed >= _ticketDuration) {
          refreshPairingQr();
        }
        discover();
      });
    } catch (e) {
      if (epoch != _epoch) return;
      systemLog?.failure(
        _storageFailure(e) ? LogEvent.storage : LogEvent.listen,
        e,
      );
      await stop();
      _error = e is SocketException
          ? '无法监听端口 $_port，请检查是否已开启另一个同频窗口'
          : '初始化连接失败，请检查应用数据目录';
      onChanged();
    }
  }

  void discover() {
    if (_useDatagrams &&
        running &&
        (!online || groups._active) &&
        !connecting &&
        _discovery == null) {
      unawaited(_initDiscovery(_epoch));
    }
    _syncServices();
    _probe();
  }

  void enableNearby() {
    _nearbyEnabled = true;
    if (!running) return;
    discover();
    onChanged();
  }

  bool invite(String ip) {
    final target = _nearby[ip];
    final udp = _discovery;
    if (!running ||
        connecting ||
        paired ||
        udp == null ||
        target == null ||
        !target.fresh) {
      return false;
    }
    try {
      final message = utf8.encode(
        jsonEncode({
          'airsub': 1,
          'query': target.query,
          'name': discoveryName,
          'desktop': desktop,
          'pin': _identity!.pin,
          'invite': true,
        }),
      );
      return udp.send(message, InternetAddress(ip), target.port) > 0;
    } on SocketException {
      return false;
    }
  }

  void refreshPairingQr() {
    if (!running || paired || connecting) return;
    _renewTicket();
    _error = null;
    onChanged();
  }

  Future<void> connectQr(String value) async {
    if (!running || paired || connecting) return;
    final qr = _parseQr(value);
    if (qr == null) {
      systemLog?.record(
        LogEvent.qr,
        code: LogCode.invalid,
        level: LogLevel.warning,
      );
      _error = '请扫描另一台设备上同频显示的配对二维码';
      onChanged();
      return;
    }
    // On a multi-homed desktop, favour its route discovered on this LAN.
    // The authenticated TLS endpoint must still match the scanned pin.
    final known = _nearby.entries
        .where((e) => e.value.pin == qr.pin && e.value.fresh)
        .firstOrNull;
    await _connect(known?.key ?? qr.address, scan: qr);
  }

  /// Use the same validation in the manual-entry form and before dialing.
  InternetAddress? parseAddress(String address) {
    final value = address.trim();
    final ip = InternetAddress.tryParse(value);
    if (ip == null ||
        ip.type != InternetAddressType.IPv4 ||
        ip.address != value ||
        ip.isMulticast ||
        ip.address == '0.0.0.0' ||
        ip.address == '255.255.255.255' ||
        (loopbackOnly
            ? !ip.isLoopback
            : ip.isLoopback || _ips.contains(value))) {
      return null;
    }
    return ip;
  }

  Future<void> connect(String address) => _connect(address);

  Future<void> _connect(String address, {_Scan? scan}) async {
    if (!running || _switching || connecting || online) return;
    final ip = parseAddress(address);
    if (ip == null) {
      _error = '请输入另一台设备的 IPv4 地址';
      onChanged();
      return;
    }
    if (paired && _acceptsPair) {
      // The original dialer validates our certificate, even when we are the
      // one asking to reconnect after a network change.
      _queryPeer(ip.address, reverse: true);
      return;
    }
    final epoch = _epoch;
    final attempt = ++_attempt;
    final expected = _peer;
    final expectedPin = scan?.pin ?? expected?.pin;
    final event = scan != null
        ? LogEvent.qr
        : expected != null
        ? LogEvent.reconnect
        : LogEvent.manual;
    final watch = Stopwatch()..start();
    final retry = event == LogEvent.reconnect;
    bool mismatch = false;
    systemLog?.record(event, code: LogCode.begin, throttle: retry);
    _dialing = true;
    _address = ip.address;
    _error = null;
    onChanged();
    try {
      final socket = await SecureSocket.connect(
        ip,
        _destination(ip.address),
        context: SecurityContext()
          ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2,
        // No QR ticket is sent unless this socket presents the scanned certificate.
        onBadCertificate: (cert) {
          mismatch = expectedPin != null && _pin(cert) != expectedPin;
          return !mismatch;
        },
        timeout: const Duration(seconds: 5),
      );
      if (epoch != _epoch || attempt != _attempt || expected != _peer) {
        socket.destroy();
        return;
      }
      final cert = socket.peerCertificate;
      if (cert == null || (expectedPin != null && _pin(cert) != expectedPin)) {
        socket.destroy();
        mismatch = true;
        throw const HandshakeException('证书不匹配');
      }
      final pin = _pin(cert);
      if (pin == _identity?.pin || (expected == null && _store.hasHost(pin))) {
        socket.destroy();
        systemLog?.record(event, code: LogCode.busy, level: LogLevel.warning);
        _error = pin == _identity?.pin ? '不能连接本机' : '这台设备已配对，请从已配对设备中选择';
        return;
      }
      systemLog?.record(event, elapsedMs: watch.elapsedMilliseconds);
      final crossed = _crossed;
      if (crossed != null && _preferIncoming(pin)) {
        _crossed = null;
        socket.destroy();
        _attach(crossed, _identity!.pin, incoming: true);
      } else {
        _discardCrossed();
        _attach(socket, pin, ticket: scan?.ticket, incoming: false);
      }
    } catch (e) {
      if (epoch == _epoch && attempt == _attempt) {
        final cause = mismatch ? LogCode.identity : LogCode.classify(e);
        systemLog?.failure(
          event,
          e,
          code: cause,
          elapsedMs: watch.elapsedMilliseconds,
          warning: retry,
          throttle: retry,
        );
        _error = switch (cause) {
          LogCode.identity =>
            scan == null ? '设备身份已变化，请核对设备并重新配对' : '与二维码中的设备不符，请重新扫码',
          LogCode.timeout => '连接超时。请确认双方在同一局域网，且允许同频访问网络。',
          LogCode.refused => '对方拒绝了连接。请在另一台设备上打开同频，确认正在等待配对。',
          LogCode.denied => '系统阻止了连接，请检查同频的局域网权限。',
          LogCode.unreachable => '无法到达对方设备，请检查两端是否在同一局域网，或是否开启了设备隔离。',
          LogCode.handshake => '安全连接未建立，请确认两端的同频版本并重试。',
          _ =>
            scan != null
                ? '已识别二维码，但对方没有响应。请检查两端的局域网权限，并保持同频打开。'
                : '未连接到同频，请确认两台设备在同一局域网',
        };
      }
    } finally {
      if (epoch == _epoch && attempt == _attempt) {
        _discardCrossed();
        _dialing = false;
        _address = null;
        onChanged();
      }
    }
  }

  void _discardCrossed() {
    _crossed?.destroy();
    _crossed = null;
  }

  // If both users tap at once, keep one socket by the same ordering at both
  // ends. This only selects a transport; both users must still confirm.
  bool _preferIncoming(String remotePin) =>
      _identity!.pin.compareTo(remotePin) < 0;

  void _accept(SecureSocket socket) {
    final remote = socket.remoteAddress.address;
    if (_dialing) {
      if (remote == _address && _crossed == null) {
        _crossed = socket;
      } else {
        socket.destroy();
      }
      return;
    }
    final active = _session;
    if (active != null) {
      if (active.incoming ||
          active._stage != _Stage.welcome ||
          active.ip != remote ||
          !_preferIncoming(active.pin)) {
        socket.destroy();
        return;
      }
      active.close();
    }
    _attach(socket, _identity!.pin, incoming: true);
  }

  void _attach(
    SecureSocket socket,
    String pin, {
    String? ticket,
    required bool incoming,
  }) {
    _error = null;
    if (incoming) systemLog?.record(LogEvent.incoming, throttle: true);
    final session = _Session(this, socket, pin, ticket, incoming: incoming);
    _session = session;
    onChanged();
    final work = session.run();
    _finishing.add(work);
    unawaited(work.whenComplete(() => _finishing.remove(work)));
  }

  void _detach(_Session session, String? error) {
    if (session != _session) return;
    _session = null;
    if (_qrTicket == null) _renewTicket();
    _error = error;
    onChanged();
  }

  /// Enter add-device mode with null. An incoming connection cannot select
  /// another pairing. Wait for callbacks using the old key before publishing
  /// the new one and allowing a new TLS session.
  Future<void> selectPeer(String? key) => _changeSelection(key, forget: false);

  Future<void> forget() => _changeSelection(null, forget: true);

  Future<void> _changeSelection(String? key, {required bool forget}) {
    final change = _selection.then((_) async {
      await _store.loadPeers();
      if (key != null && !_store.hasKey(key)) {
        throw const LanException('设备尚未配对');
      }
      if (key == peerKey && (key != null || !connecting)) return;
      _switching = true;
      _attempt++;
      _discardCrossed();
      _dialing = false;
      _address = null;
      _query = null;
      _qrTicket = null;
      _nearby.clear();
      _session?.close();
      try {
        await Future.wait(_finishing.toList());
        final retired = forget ? peerKey : null;
        if (retired != null) await groups._forget(retired);
        await _store.select(key, forget: forget);
        if (retired != null) {
          _declined.removeWhere((e) => e.$1 == retired);
          await _cleanPartials(forget: retired);
        }
        _error = null;
      } finally {
        _switching = false;
        _renewTicket();
        onChanged();
        discover();
      }
    });
    _selection = change.catchError((Object error) {
      if (_storageFailure(error)) {
        systemLog?.failure(LogEvent.storage, error, throttle: true);
      }
    });
    return change;
  }

  Future<void> stop() async {
    _epoch++;
    _ready = false;
    _qrTicket = null;
    _qrLifetime.stop();
    _query = null;
    _discardCrossed();
    _stopServices();
    _timer?.cancel();
    _timer = null;
    _discovery?.close();
    _discovery = null;
    _session?.close();
    await groups._stop();
    _dialing = false;
    _address = null;
    _nearby.clear();
    final server = _server;
    _server = null;
    await server?.close();
    await Future.wait(_finishing.toList());
  }
}

String _displayName(String value) {
  final clean = value.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '').trim();
  return clean.isEmpty ? '个人设备' : String.fromCharCodes(clean.runes.take(48));
}
