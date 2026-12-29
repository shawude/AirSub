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

part 'identity.dart';
part 'session.dart';
part 'transfer.dart';
part 'metadata.dart';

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
  });
  final String id;
  final String? text;
  final String? name;
  final String? path;
  final int size;
  final DateTime? sentAt;
  final int burnSeconds;
}

class LanDevice {
  const LanDevice(this.name, this.ip);
  final String name;
  final String ip;
}

class LanException implements Exception {
  const LanException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One paired desktop and handset. The desktop listens, the handset dials.
/// Discovery is optional and is never used as a source of trust.
class LanLink {
  LanLink({
    required this.host,
    required String name,
    required Directory home,
    required this.inbox,
    required this.onChanged,
    required this.onMessage,
    required this.onProgress,
    this.hasMessage,
    this.onReceipt,
    Uint8List? avatar,
    this.loopbackOnly = false,
    this._port = 47871,
  }) : _name = _displayName(name),
       _avatar = _thumbnail(avatar),
       _burn = Directory(p.join(home.path, 'burn')),
       _store = _Store(Directory(p.join(home.path, 'link')));

  final bool host;
  final bool loopbackOnly;
  final Directory inbox;
  final void Function() onChanged;
  final Future<void> Function(LanMessage message) onMessage;
  final void Function(String id, int bytes, int total) onProgress;
  final bool Function(String id)? hasMessage;
  final Future<void> Function(String id, String type, DateTime at)? onReceipt;
  final Directory _burn;
  Uint8List? _avatar;
  final _Store _store;
  final int _port;
  String _name;
  _Peer? _peer;
  _Session? _session;
  _Identity? _identity;
  SecureServerSocket? _server;
  RawDatagramSocket? _discovery;
  Timer? _timer;
  String? _query;
  int _epoch = 0;
  bool _dialing = false;
  bool _ready = false;
  String? _address;
  String? _error;
  List<String> _ips = const [];
  final _nearby = <String, ({String name, DateTime seen})>{};

  int get port => _server?.port ?? _port;
  bool get running => _ready;
  bool get online => _session?.online ?? false;
  bool get paired => _peer != null;
  bool get supportsReceipts => online && _session!._receipts;
  bool get supportsBurn => online && _session!._privateMessages;
  String? get peerKey => _peer?.queueId;
  Uint8List? get peerAvatar => _peer?.avatar;
  bool get connecting => _dialing || (_session != null && !online);
  String? get code => _session?.code;
  String? get peerName => _session?.peerName ?? _peer?.name;
  String? get peerIp => _session?.ip ?? _address ?? _peer?.ip;
  String? get error => _error;
  List<String> get localIps => _ips;
  List<LanDevice> get devices => [
    for (final entry in _nearby.entries) LanDevice(entry.value.name, entry.key),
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
  }) async => _active.sendText(id, text, sentAt ?? DateTime.now(), burnSeconds);

  Future<void> sendFile(
    String id,
    String path, {
    String? name,
    DateTime? sentAt,
    int burnSeconds = 0,
  }) async => _active.sendFile(
    id,
    File(path),
    name ?? p.basename(path),
    sentAt ?? DateTime.now(),
    burnSeconds,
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
  }

  void cancel(String id) => _session?.cancel(id);
  Future<void> confirm() async => _session?.confirm();
  Future<void> reject() async => _session?.reject();

  void rename(String name) => updateProfile(name, _avatar);

  Future<void> start() async {
    if (running) return;
    final epoch = ++_epoch;
    _error = null;
    try {
      await _store.folder.create(recursive: true);
      _peer = await _store.loadPeer();
      await _refreshIps(epoch);
      if (epoch != _epoch) return;
      if (host) {
        _identity = await _store.identity();
        if (epoch != _epoch) return;
        final server = await SecureServerSocket.bind(
          loopbackOnly ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4,
          _port,
          _identity!.context,
        );
        if (epoch != _epoch) {
          await server.close();
          return;
        }
        _server = server;
        server.listen(
          (socket) {
            if (epoch != _epoch || _session != null) {
              socket.destroy();
              return;
            }
            _attach(socket, _identity!.pin);
          },
          onError: (Object _) {
            // Ignore failed TLS handshakes. Other connections remain usable.
          },
        );
      }
      await _initDiscovery(epoch);
      if (epoch != _epoch) return;
      _ready = true;
      onChanged();
      discover();
      _timer = Timer.periodic(const Duration(seconds: 6), (_) {
        if (epoch != _epoch) return;
        unawaited(_refreshIps(epoch));
        discover();
      });
    } catch (e) {
      if (epoch != _epoch) return;
      await stop();
      _error = e is SocketException
          ? '无法监听端口 $_port，请检查是否已开启另一个同频窗口'
          : '初始化连接失败，请检查应用数据目录';
      onChanged();
    }
  }

  Future<void> _refreshIps(int epoch) async {
    try {
      final ips = loopbackOnly
          ? ['127.0.0.1']
          : (await NetworkInterface.list(type: InternetAddressType.IPv4))
                .expand((i) => i.addresses)
                .map((a) => a.address)
                .toSet()
                .toList();
      if (epoch != _epoch || ips.join(',') == _ips.join(',')) return;
      _ips = List.unmodifiable(ips);
      if (running) onChanged();
    } on SocketException {
      // The next poll will retry after a network change.
    }
  }

  Future<void> _initDiscovery(int epoch) async {
    try {
      final socket = await RawDatagramSocket.bind(
        loopbackOnly ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4,
        host ? port : 0,
      );
      if (epoch != _epoch) {
        socket.close();
        return;
      }
      _discovery = socket;
      if (!host && !loopbackOnly) socket.broadcastEnabled = true;
      socket.listen((event) {
        if (event != RawSocketEvent.read || epoch != _epoch) return;
        Datagram? data;
        while ((data = socket.receive()) != null) {
          _onDiscovery(socket, data!);
        }
      }, onError: (Object _) {});
    } on SocketException {
      // Direct IP and a known peer work without UDP.
    }
  }

  void _onDiscovery(RawDatagramSocket udp, Datagram packet) {
    if (packet.data.length > 512 || !running) return;
    try {
      final data = jsonDecode(utf8.decode(packet.data));
      if (data is! Map || data['airsub'] != 1) return;
      final nonce = data['query'];
      if (nonce is! String || nonce.length != 16) return;
      if (host && data['name'] == null) {
        final reply = {
          'airsub': 1,
          'query': nonce,
          'name': _name,
          'pin': _identity!.pin,
        };
        udp.send(utf8.encode(jsonEncode(reply)), packet.address, packet.port);
      } else if (!host && nonce == _query && data['name'] is String) {
        final ip = packet.address.address;
        final name = _displayName(data['name'] as String);
        final known = _nearby[ip]?.name == name;
        if (_nearby.length >= 64 && !known) return;
        _nearby[ip] = (name: name, seen: DateTime.now());
        if (!known) onChanged();
        if (_peer?.pin == data['pin'] && paired && !online && !connecting) {
          unawaited(connect(ip));
        }
      }
    } on Object {
      // Invalid replies and broadcast failures must not block manual pairing.
    }
  }

  void discover() {
    if (!running || host || online || connecting) return;
    final now = DateTime.now();
    final count = _nearby.length;
    _nearby.removeWhere((_, d) => now.difference(d.seen).inSeconds > 18);
    if (count != _nearby.length) onChanged();
    final udp = _discovery;
    if (udp != null) {
      _query = _random(12);
      try {
        udp.send(
          utf8.encode(jsonEncode({'airsub': 1, 'query': _query})),
          loopbackOnly
              ? InternetAddress.loopbackIPv4
              : InternetAddress('255.255.255.255'),
          port,
        );
      } on SocketException {
        /* Direct IP remains available. */
      }
    }
    if (paired) {
      final epoch = _epoch;
      Timer(const Duration(milliseconds: 550), () {
        if (epoch == _epoch && running && paired && !connecting && !online) {
          unawaited(connect(_peer!.ip));
        }
      });
    }
  }

  Future<void> connect(String address) async {
    if (host || !running || connecting || online) return;
    final ip = InternetAddress.tryParse(address.trim());
    if (ip == null ||
        ip.type != InternetAddressType.IPv4 ||
        ip.isMulticast ||
        ip.address == '0.0.0.0' ||
        ip.address == '255.255.255.255' ||
        (loopbackOnly && !ip.isLoopback)) {
      _error = '请输入电脑的 IPv4 地址';
      onChanged();
      return;
    }
    final epoch = _epoch;
    final expected = _peer;
    _dialing = true;
    _address = ip.address;
    _error = null;
    onChanged();
    try {
      final socket = await SecureSocket.connect(
        ip,
        port,
        context: SecurityContext(),
        // The unpaired TLS connection can exchange the pairing handshake
        // only. No user data is accepted before both users confirm the code.
        onBadCertificate: (cert) =>
            expected == null || _pin(cert) == expected.pin,
        timeout: const Duration(seconds: 5),
      );
      if (epoch != _epoch || expected != _peer) {
        socket.destroy();
        return;
      }
      final cert = socket.peerCertificate;
      if (cert == null || (expected != null && _pin(cert) != expected.pin)) {
        socket.destroy();
        throw const HandshakeException('证书不匹配');
      }
      _attach(socket, _pin(cert));
    } catch (e) {
      if (epoch == _epoch) {
        _error = e is HandshakeException
            ? '设备身份已变化，请核对电脑并重新配对'
            : '未连接到电脑，请检查网络和地址';
      }
    } finally {
      if (epoch == _epoch) {
        _dialing = false;
        _address = null;
        onChanged();
      }
    }
  }

  void _attach(SecureSocket socket, String pin) {
    _error = null;
    final session = _Session(this, socket, pin);
    _session = session;
    onChanged();
    unawaited(session.run());
  }

  void _detach(_Session session, String? error) {
    if (session != _session) return;
    _session = null;
    _error = error;
    onChanged();
  }

  Future<void> forget() async {
    _session?.close();
    _peer = null;
    _error = null;
    await _store.clearPeer();
    onChanged();
  }

  Future<void> stop() async {
    _epoch++;
    _ready = false;
    _timer?.cancel();
    _timer = null;
    _discovery?.close();
    _discovery = null;
    _session?.close();
    _dialing = false;
    _address = null;
    _nearby.clear();
    final server = _server;
    _server = null;
    await server?.close();
  }
}

String _displayName(String value) {
  final clean = value.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '').trim();
  return clean.isEmpty ? '个人设备' : String.fromCharCodes(clean.runes.take(48));
}
