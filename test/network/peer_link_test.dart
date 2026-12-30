import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:airsub/src/network/lan_link.dart';
import 'package:flutter_test/flutter_test.dart';

enum _Platform { windows, android, ios }

Future<void> _until(bool Function() done) async {
  final timer = Stopwatch()..start();
  while (!done()) {
    if (timer.elapsed > const Duration(seconds: 8)) {
      fail('Timed out waiting for peer state');
    }
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
}

void main() {
  const ip = '127.0.0.1';
  late Directory root;
  late List<LanLink> clients;
  late Map<String, List<LanMessage>> received;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('airsub-peers-');
    clients = [];
    received = {};
  });
  tearDown(() async {
    for (final client in clients.reversed) {
      await client.stop();
    }
    await root.delete(recursive: true);
  });

  Future<LanLink> start(
    String name,
    _Platform platform, {
    int? peerPort,
    int listenPort = 0,
    NearbyServices? services,
    bool enableNearby = true,
  }) async {
    final home = Directory('${root.path}/$name');
    final link = LanLink(
      desktop: platform == _Platform.windows,
      name: name,
      home: home,
      inbox: Directory('${home.path}/received'),
      loopbackOnly: true,
      port: listenPort,
      loopbackPeerPort: peerPort,
      broadcastDiscovery: platform != _Platform.ios,
      enableNearby: enableNearby,
      nearbyServices:
          services ??
          (platform == _Platform.ios
              ? (port) async => port == 0 ? [] : [ip]
              : null),
      onChanged: () {},
      onProgress: (_, _, _) {},
      onMessage: (m) async {
        (received[name] ??= []).add(m);
      },
    );
    clients.add(link);
    await link.start();
    expect(link.running, isTrue, reason: link.error);
    return link;
  }

  Future<void> pair(LanLink a, LanLink b, {bool scan = false}) async {
    if (scan) {
      await b.connectQr(a.pairingQr!);
      await _until(() => a.qrRequest);
      expect(b.pendingApproval, isFalse);
    } else {
      await b.connect(a.localIps.single);
      await _until(() => a.pendingApproval && b.pendingApproval);
      expect(a.code, b.code);
      expect(a.code, isNotNull);
      await b.confirm();
      expect(a.online || b.online, isFalse);
    }
    await a.confirm();
    await _until(() => a.online && b.online);
    expect(a.peerKey, b.peerKey);
  }

  for (final first in _Platform.values) {
    for (final second in _Platform.values) {
      test('${second.name} 主动连接 ${first.name}，双方可被发现、互传并在重启后按原方向重连', () async {
        var a = await start('A', first);
        var b = await start('B', second, peerPort: a.port);
        await _until(() => a.devices.isNotEmpty && b.devices.isNotEmpty);
        expect(a.devices.single.name, 'B');
        expect(b.devices.single.name, 'A');
        expect(a.devices.single.desktop, second == _Platform.windows);
        expect(b.devices.single.desktop, first == _Platform.windows);
        expect(
          a.devices.single.inviteOnly || b.devices.single.inviteOnly,
          isFalse,
        );
        expect(a.pairingQr, isNotNull);
        expect(b.pairingQr, isNotNull);
        await pair(a, b);
        final id = a.peerKey, port = a.port;
        await a.sendText('hello-a', '甲');
        await b.sendText('hello-b', '乙');
        expect(received['B']!.single.text, '甲');
        expect(received['A']!.single.text, '乙');
        await b.stop();
        await a.stop();
        a = await start('A', first, listenPort: port);
        b = await start('B', second, peerPort: port);
        await _until(() => a.online && b.online);
        expect(a.peerKey, id);
        expect(b.peerKey, id);
        expect(a.pairedDevices, hasLength(1));
        expect(b.pairedDevices, hasLength(1));
        expect(a.pendingApproval || b.pendingApproval, isFalse);
        final file = await File('${root.path}/sample.txt')
            .writeAsString('reconnected');
        await b.sendFile('after-restart', file.path);
        expect(
          await File(received['A']!.last.path!).readAsString(),
          'reconnected',
        );
      });
    }
  }
  test('一台手机先接收电脑配对再主动连接另一台手机，重选后各自按原方向重连', () async {
    var hub = await start('A', _Platform.android);
    final hubPort = hub.port;
    var pc = await start('B', _Platform.windows, peerPort: hubPort);
    await pair(hub, pc);
    final pcKey = hub.peerKey!;
    await pc.stop();
    await hub.selectPeer(null);
    final phone = await start('C', _Platform.ios, peerPort: hubPort);
    await _until(() => hub.devices.any((d) => d.name == 'C'));
    await pair(phone, hub);
    final phoneKey = hub.peerKey!;
    expect(phoneKey, isNot(pcKey));
    expect(hub.pairedDevices, hasLength(2));
    await hub.selectPeer(pcKey);
    await _until(() => !phone.online);
    pc = await start('B', _Platform.windows, peerPort: hubPort);
    await _until(() => pc.online && hub.online);
    expect(hub.peerKey, pcKey);
    expect(phone.online, isFalse);
    await hub.sendText('pc', '给电脑');
    expect(received['B']!.single.text, '给电脑');
    expect(received['C'], isNull);
    await hub.stop();
    await pc.stop();
    hub = await start(
      'A',
      _Platform.android,
      listenPort: hubPort,
      peerPort: phone.port,
    );
    await hub.selectPeer(phoneKey);
    await _until(() => phone.online && hub.online);
    expect(hub.peerKey, phoneKey);
    expect(hub.pairedDevices, hasLength(2));
    await hub.sendText('phone', '给手机');
    expect(received['C']!.single.text, '给手机');
    expect(received['B'], hasLength(1));
  });

  test('手机展示二维码，另一台手机扫码，拒绝后可重新扫码', () async {
    final a = await start('A', _Platform.ios);
    final b = await start('B', _Platform.android, peerPort: a.port);
    final first = a.pairingQr!;
    await b.connectQr(first);
    await _until(() => a.qrRequest);
    await a.reject();
    await _until(() => !a.connecting && !b.connecting);
    expect(a.pairingQr, isNot(first));
    await pair(a, b, scan: true);
  });

  test('同时发起只产生一个待确认会话，仍需两端确认', () async {
    final a = await start('A', _Platform.windows);
    final b = await start('B', _Platform.windows, peerPort: a.port);
    await _until(() => a.devices.isNotEmpty && b.devices.isNotEmpty);
    await Future.wait([a.connect(ip), b.connect(ip)]);
    await _until(() => a.code != null && b.code != null);
    expect(a.code, b.code);
    expect(a.online || b.online, isFalse);
    await a.confirm();
    await b.confirm();
    await _until(() => a.online && b.online);
    expect(a.pairedDevices.single.key, b.pairedDevices.single.key);
  });

  test('旧版手机只有发现端口时仍可收到邀请，不把它当作新客户端直接连接', () async {
    final host = await start('A', _Platform.windows);
    final legacy = await RawDatagramSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(legacy.close);
    const query = 'abcdefghijklmnop';
    final replies = <Map<String, dynamic>>[];
    legacy.listen((event) {
      if (event != RawSocketEvent.read) return;
      final packet = legacy.receive();
      if (packet == null) return;
      replies.add(jsonDecode(utf8.decode(packet.data)) as Map<String, dynamic>);
    });
    legacy.send(
      utf8.encode(jsonEncode({'airsub': 1, 'query': query, 'handset': '旧手机'})),
      InternetAddress.loopbackIPv4,
      host.port,
    );
    await _until(() => host.devices.isNotEmpty && replies.isNotEmpty);
    expect(host.devices.single.inviteOnly, isTrue);
    expect(host.devices.single.name, '旧手机');
    expect(host.invite(ip), isTrue);
    await _until(() => replies.any((r) => r['invite'] == true));
    final invite = replies.firstWhere((r) => r['invite'] == true);
    expect(invite['query'], query);
    expect(invite['name'], 'A');
    expect(invite['pin'], replies.first['pin']);
    expect(host.connecting || host.paired, isFalse);
  });

  test('跳过引导时不主动访问 Bonjour，点击查找后使用单播发现，停止时释放服务', () async {
    final calls = <int>[];
    final a = await start('A', _Platform.windows);
    final b = await start(
      'B',
      _Platform.ios,
      peerPort: a.port,
      enableNearby: false,
      services: (port) async {
        calls.add(port);
        return [ip];
      },
    );
    expect(calls, isEmpty);
    expect(b.nearbyEnabled, isFalse);
    expect(b.pairingQr, isNotNull);
    b.enableNearby();
    await _until(() => a.devices.isNotEmpty && b.devices.isNotEmpty);
    expect(b.broadcastDiscovery, isFalse);
    expect(b.discoveryReady, isTrue);
    await b.stop();
    expect(calls.last, 0);
    expect(b.devices, isEmpty);
  });

  test('Bonjour 不可用仍可手动配对，关闭后忽略过期的发现结果', () async {
    final response = Completer<List<String>?>();
    final a = await start('A', _Platform.android);
    final b = await start(
      'B',
      _Platform.ios,
      peerPort: a.port,
      services: (port) => port == 0 ? Future.value([]) : response.future,
    );
    expect(b.discoveryReady, isFalse);
    await pair(a, b);
    response.complete([ip]);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(b.online, isTrue);
    expect(b.devices, isEmpty);
  });
}
