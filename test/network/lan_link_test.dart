import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:airsub/src/data/system_log.dart';
import 'package:airsub/src/network/lan_link.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Future<void> _until(bool Function() ready, {String? reason}) async {
  final watch = Stopwatch()..start();
  while (!ready()) {
    if (watch.elapsed > const Duration(seconds: 8)) {
      fail(reason ?? 'Timed out waiting for connection state');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late Directory root;
  late LanLink desktop, phone;
  late List<LanMessage> receivedDesktop, receivedPhone;
  Future<void> Function(LanMessage message)? beforeSave;
  void Function(String id, int bytes, int total)? sentProgress;
  final receipts = <(bool, String, String, int)>[];
  Future<void> Function(String, String, DateTime)? saveReceipt;
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  final at = DateTime.utc(2026, 3, 10, 2, 7, 25, 356, 711);
  final blocked = throwsA(isA<LanException>());

  LanLink makeLink(
    bool host, {
    String? directory,
    SystemLog? systemLog,
    int? port,
    Uint8List? avatar,
    bool withReceipts = true,
    bool broadcast = true,
  }) {
    final home = Directory(
      p.join(root.path, directory ?? (host ? 'pc' : 'phone')),
    );
    final received = host ? receivedDesktop : receivedPhone;
    return LanLink(
      desktop: host,
      systemLog: systemLog,
      avatar: avatar,
      onReceipt: withReceipts
          ? (id, type, time) async {
              await saveReceipt?.call(id, type, time);
              receipts.add((host, id, type, time.microsecondsSinceEpoch));
            }
          : null,
      loopbackOnly: true,
      broadcastDiscovery: broadcast,
      port: host ? port ?? 0 : 0,
      loopbackPeerPort: host ? null : (port ?? desktop.port),
      name: host ? '我的电脑' : '我的手机',
      home: home,
      inbox: Directory(p.join(home.path, 'inbox')),
      onChanged: () {},
      onProgress: (id, bytes, total) {
        if (host) sentProgress?.call(id, bytes, total);
      },
      onMessage: (m) async {
        if (host) await beforeSave?.call(m);
        received.add(m);
      },
      hasMessage: (id) => received.any((entry) => entry.id == id),
    );
  }

  Future<void> dial() async {
    await phone.connect('127.0.0.1');
    expect(phone.error, isNull);
    await _until(() => desktop.code != null && phone.code != null);
    expect(desktop.code, matches(RegExp(r'^\d{6}$')));
    expect(desktop.code, phone.code);
    expect(desktop.online, isFalse);
    expect(phone.online, isFalse);
  }

  Future<void> pair() async {
    await dial();
    await desktop.confirm();
    await phone.confirm();
    await _until(() => desktop.online && phone.online);
  }

  void expectPairedOnce() {
    expect(desktop.peerKey, isNotNull);
    for (final link in [desktop, phone]) {
      expect(link.paired && link.online, isTrue);
      expect(
        link.connecting || link.pendingApproval || link.qrRequest,
        isFalse,
      );
      expect(link.code, isNull);
      expect(link.error, isNull);
      expect(link.peerKey, desktop.peerKey);
      expect(link.pairedDevices.single.key, desktop.peerKey);
    }
  }

  setUp(() async {
    beforeSave = null;
    saveReceipt = null;
    receipts.clear();
    sentProgress = null;
    receivedDesktop = [];
    receivedPhone = [];
    root = await Directory.systemTemp.createTemp('airsub-loopback-');
    desktop = makeLink(true);
    await desktop.start();
    phone = makeLink(false);
    expect(desktop.running, isTrue, reason: desktop.error);
    await phone.start();
    expect(phone.running, isTrue, reason: phone.error);
  });

  tearDown(() async {
    await phone.stop();
    await desktop.stop();
    await root.delete(recursive: true);
  });

  test('扫码连接已关闭的本机监听，日志区分失败阶段且不包含配对票据', () async {
    final qr = desktop.pairingQr!;
    final port = desktop.port;
    await phone.stop();
    await desktop.stop();
    final log = SystemLog(root, memoryOnly: true);
    phone = makeLink(false, broadcast: false, port: port, systemLog: log);
    await phone.start();
    await phone.connectQr(qr);
    expect(phone.online, isFalse);
    expect(phone.error, isNotNull);
    final rows = await log.snapshot();
    final operation = rows.where((r) => r.event == LogEvent.qr).toList();
    expect(operation.first.code, LogCode.begin);
    expect(operation.last.level, LogLevel.error);
    expect(operation.last.code, anyOf(LogCode.refused, LogCode.timeout));
    expect(operation.last.elapsedMs, isNotNull);
    expect(jsonEncode(rows), isNot(contains(qr.split('/').last)));
    expect(jsonEncode(rows), isNot(contains('127.0.0.1')));
    await log.close();
  });

  test('不启用广播仍支持扫码和保存配对后的自动重连', () async {
    await phone.stop();
    phone = makeLink(false, broadcast: false);
    await phone.start();
    phone.discover();
    expect(phone.discoveryReady, isFalse);
    expect(phone.devices, isEmpty);
    await phone.connectQr(desktop.pairingQr!);
    await _until(() => desktop.qrRequest);
    await desktop.confirm();
    await _until(() => phone.online && desktop.online);
    final pairedKey = phone.peerKey;
    await phone.stop();
    await _until(() => !desktop.online);
    phone = makeLink(false, broadcast: false);
    await phone.start();
    await _until(() => phone.online && desktop.online);
    expect(phone.peerKey, pairedKey);
    expect(phone.discoveryReady, isFalse);
    expect(phone.devices, isEmpty);
  });

  test('配对写入失败只记录本机存储错误，不重复记录会话中断', () async {
    await phone.stop();
    final log = SystemLog(root, memoryOnly: true);
    phone = makeLink(false, broadcast: false, systemLog: log);
    await phone.start();
    await dial();
    // Block the file rename after negotiation without changing permissions.
    await Directory(p.join(root.path, 'phone', 'link', 'paired.json')).create();
    await desktop.confirm();
    await phone.confirm();
    await _until(() => phone.error != null);
    expect(phone.paired, isFalse);
    final rows = await log.snapshot();
    final error = rows.where((r) => r.event == LogEvent.storage).single;
    expect(error.level, LogLevel.error);
    expect(error.native, isNotNull);
    expect(rows.where((r) => r.event == LogEvent.session), isEmpty);
    expect(jsonEncode(rows), isNot(contains('paired.json')));
    await log.close();
  });

  test('不启用广播的手动配对仍需双向核对', () async {
    await phone.stop();
    phone = makeLink(false, broadcast: false);
    await phone.start();
    await pair();
    expect(phone.discoveryReady, isFalse);
    expect(phone.paired, isTrue);
  });

  for (final phoneFirst in [true, false]) {
    test('手动配对由${phoneFirst ? '手机' : '电脑'}先确认，另一端仍可核对，双方同意后才上线', () async {
      await dial();
      final first = phoneFirst ? phone : desktop;
      final second = phoneFirst ? desktop : phone;
      final comparison = first.code;
      expect(first.pendingApproval && second.pendingApproval, isTrue);
      expect(desktop.pairingQr, isNull);
      await first.confirm();
      expect(first.code, isNull);
      expect(first.pendingApproval, isFalse);
      expect(second.pendingApproval, isTrue);
      expect(second.code, comparison);
      for (final link in [first, second]) {
        expect(link.connecting, isTrue);
        expect(link.paired || link.online || link.qrRequest, isFalse);
        expect(link.pairedDevices, isEmpty);
      }
      await second.confirm();
      await _until(() => desktop.online && phone.online);
      expectPairedOnce();
      await desktop.sendText('to-phone', '电脑已就绪');
      await phone.sendText('to-desktop', '手机已就绪');
      expect(receivedPhone.single.text, '电脑已就绪');
      expect(receivedDesktop.single.text, '手机已就绪');
    });
  }

  test('电脑先同意、手机拒绝，重启两端后没有残留配对，重新核对后正常连接', () async {
    await dial();
    await desktop.confirm();
    await phone.reject();
    await _until(() => !desktop.connecting && !phone.connecting);
    for (final link in [desktop, phone]) {
      expect(link.pendingApproval || link.online || link.paired, isFalse);
      expect(link.peerKey, isNull);
      expect(link.pairedDevices, isEmpty);
    }
    final port = desktop.port;
    await phone.stop();
    await desktop.stop();
    desktop = makeLink(true, port: port);
    await desktop.start();
    phone = makeLink(false);
    await phone.start();
    expect(desktop.pairingQr, isNotNull);
    expect(desktop.pairedDevices, isEmpty);
    expect(phone.pairedDevices, isEmpty);
    await pair();
    expectPairedOnce();
  });

  test('仅通过本机 UDP 回环发现在线电脑，不触碰外部网络', () async {
    await _until(() => phone.devices.isNotEmpty);
    expect(phone.devices.single.ip, '127.0.0.1');
    expect(phone.devices.single.name, '我的电脑');
    expect(phone.paired, isFalse);
    desktop.rename('书房');
    phone.discover();
    await _until(() => phone.devices.single.name == '书房');
    expect(phone.online, isFalse);
  });

  test('本机 UDP 暂时不可用时仍可监听 TCP，端口释放后能恢复附近发现', () async {
    final port = desktop.port;
    await phone.stop();
    await desktop.stop();
    final held = await RawDatagramSocket.bind(
      InternetAddress.loopbackIPv4,
      port,
      reuseAddress: false,
    );
    desktop = makeLink(true, port: port);
    try {
      await desktop.start();
      expect(desktop.running, isTrue);
      expect(desktop.discoveryReady, isFalse);
      expect(desktop.pairingQr, isNotNull);
      expect(desktop.port, port);
    } finally {
      held.close();
    }
    desktop.discover();
    await _until(() => desktop.discoveryReady);
    phone = makeLink(false, port: port);
    await phone.start();
    await _until(() => phone.devices.isNotEmpty && desktop.devices.isNotEmpty);
    expect(phone.devices.single.name, desktop.discoveryName);
  });

  test('已配对端使用通用发现名称，认证后才同步实际昵称', () async {
    desktop.rename('工作室台式机');
    phone.rename('外出手机');
    expect(desktop.discoveryName, '工作室台式机');
    await pair();
    expect(desktop.discoveryName, '已配对电脑');
    expect(phone.discoveryName, '已配对手机');
    expect(phone.peerName, '工作室台式机');
    expect(desktop.peerName, '外出手机');
    await phone.stop();
    await _until(() => !desktop.online);
    desktop.rename('更名后工作站');
    await phone.start();
    await phone.connect('127.0.0.1');
    await _until(() => phone.online && desktop.online);
    expect(phone.peerName, '更名后工作站');
    expect(desktop.discoveryName, '已配对电脑');
  });

  test('按系统选择首选网卡，保留有效备用地址并按实际掩码计算广播地址', () {
    final routes = LanInterface.ranked(const [
      LanInterface('169.254.0.7', 16),
      LanInterface('127.0.0.1', 8),
      LanInterface('192.168.77.4', 24),
      LanInterface('10.7.19.85', 20, preferred: true),
      LanInterface('10.7.19.85', 20),
    ]);
    expect(routes.map((r) => r.ip), ['10.7.19.85', '192.168.77.4']);
    expect(routes.first.broadcast, '10.7.31.255');
    expect(routes.last.broadcast, '192.168.77.255');
    expect(const LanInterface('192.168.1.9', 32).broadcast, isNull);
  });

  test('附近设备双向发现，邀请不会直接配对', () async {
    await _until(() => phone.devices.isNotEmpty && desktop.devices.isNotEmpty);
    expect(desktop.devices.single.name, '我的手机');
    expect(desktop.invite(desktop.devices.single.ip), isTrue);
    await _until(() => phone.devices.single.invited);
    expect(phone.paired || desktop.paired || phone.connecting, isFalse);
    await pair();
    expect(phone.devices, isEmpty);
    expect(desktop.devices, isEmpty);
  });

  test('扫码固定目标并由电脑确认一次，确认前双方均不能传输', () async {
    final qr = desktop.pairingQr!;
    expect(qr, startsWith('airsub://pair/1/127.0.0.1/'));
    await phone.connectQr(qr);
    await _until(() => desktop.qrRequest);
    expect(desktop.peerName, '我的手机');
    expect(desktop.pendingApproval, isTrue);
    expect(phone.pendingApproval, isFalse);
    expect(phone.code, isNull);
    expect(phone.online || desktop.online, isFalse);
    await expectLater(phone.sendText('pre', '未确认'), blocked);
    await desktop.confirm();
    await _until(() => phone.online && desktop.online);
    expectPairedOnce();
    final key = desktop.peerKey;
    expect(phone.supportsActions && desktop.supportsActions, isTrue);
    expect(desktop.pairingQr, isNull);
    await phone.sendText('post', '已扫码');
    expect(receivedDesktop.single.text, '已扫码');
    final samePort = desktop.port;
    await phone.stop();
    await desktop.stop();
    desktop = makeLink(true, port: samePort);
    await desktop.start();
    await phone.start();
    await _until(() => phone.online && desktop.online);
    expectPairedOnce();
    expect(desktop.peerKey, key);
  });

  test('扫码等待电脑同意时手机取消，双方回到待配对状态，再扫新码即可连接', () async {
    final first = desktop.pairingQr!;
    await phone.connectQr(first);
    await _until(() => desktop.qrRequest);
    expect(desktop.pairingQr, isNull);
    expect(phone.connecting, isTrue);
    expect(phone.pendingApproval, isFalse);
    await phone.reject();
    await _until(() => !desktop.connecting && !phone.connecting);
    for (final link in [desktop, phone]) {
      expect(link.pendingApproval || link.paired || link.online, isFalse);
      expect(link.pairedDevices, isEmpty);
    }
    final next = desktop.pairingQr!;
    expect(next, isNot(first));
    await phone.connectQr(next);
    await _until(() => desktop.qrRequest);
    expect(desktop.code, isNull);
    expect(phone.code, isNull);
    await desktop.confirm();
    await _until(() => phone.online && desktop.online);
    expectPairedOnce();
  });

  test('拒绝、刷新后二维码立即失效，手动配对仍可用', () async {
    var old = desktop.pairingQr!;
    await phone.connectQr(old);
    await _until(() => desktop.qrRequest);
    await desktop.reject();
    await _until(() => !phone.connecting && !desktop.connecting);
    expect(desktop.pairingQr, isNot(old));
    for (var i = 0; i < 2; i++) {
      if (i == 1) {
        old = desktop.pairingQr!;
        desktop.refreshPairingQr();
        expect(desktop.pairingQr, isNot(old));
      }
      await phone.connectQr(old);
      await _until(() => !phone.connecting && !desktop.connecting);
      expect(
        phone.paired || desktop.paired || desktop.pendingApproval,
        isFalse,
      );
      expect(phone.error, contains('失效'));
    }
    await pair();
  });

  test('扫码拒绝错误证书、非本应用内容和无效目标', () async {
    final qr = desktop.pairingQr!;
    for (final bad in [
      'https://example.net',
      qr.replaceFirst('127.0.0.1', '0.0.0.0'),
      '$qr?name=bad',
      qr.substring(1),
    ]) {
      await phone.connectQr(bad);
      expect(phone.error, contains('二维码'));
      expect(phone.connecting, isFalse);
    }
    await phone.connectQr(qr.replaceFirst(RegExp(r'[a-f\d]{64}'), '0' * 64));
    expect(phone.error, contains('不符'));
    expect(desktop.pendingApproval || desktop.paired || phone.paired, isFalse);
  });

  test('已配对的手机拒绝同一地址上更换过身份的电脑', () async {
    await pair();
    final port = desktop.port;
    await phone.stop();
    await desktop.stop();
    desktop = makeLink(true, directory: 'second-pc', port: port);
    await desktop.start();
    await phone.start();
    await phone.connect('127.0.0.1');
    expect(phone.online, isFalse);
    expect(desktop.online, isFalse);
    expect(phone.error, contains('设备身份'));
    expect(phone.paired, isTrue);
  });

  test('双方确认前不收发数据，拒绝后可重试，解除配对后不能自动恢复', () async {
    await dial();
    await phone.confirm();
    await expectLater(phone.sendText('before', '未授权'), blocked);
    await expectLater(desktop.sendFile('blocked', 'never-opened'), blocked);
    expect(receivedDesktop, isEmpty);
    expect(receivedPhone, isEmpty);
    expect(phone.paired, isFalse);
    await desktop.reject();
    await _until(() => !desktop.connecting && !phone.connecting);
    await pair();
    expect(desktop.peerName, '我的手机');
    expect(phone.peerName, '我的电脑');
    await desktop.forget();
    await _until(() => !phone.online);
    expect(desktop.paired, isFalse);
    await phone.connect('127.0.0.1');
    await _until(() => !phone.connecting);
    expect(desktop.online, isFalse);
    expect(phone.online, isFalse);
    expect(desktop.code, isNull);
    await phone.forget();
    await pair();
  });

  test('自定义头像在双方确认后才传，含昵称与队列标识的配对记录可恢复和清除', () async {
    await phone.stop();
    final source = Uint8List.fromList(png);
    phone = makeLink(false, avatar: source);
    source.fillRange(0, source.length, 0);
    await phone.start();
    desktop.setAvatar(png);
    await dial();
    expect(desktop.peerAvatar, isNull);
    expect(phone.peerAvatar, isNull);
    expect(phone.peerKey, isNull);
    await desktop.confirm();
    expect(phone.peerAvatar, isNull);
    await phone.confirm();
    await _until(() => desktop.online && phone.online);
    expect(desktop.peerAvatar, orderedEquals(png));
    expect(phone.peerAvatar, orderedEquals(png));
    final key = desktop.peerKey;
    expect(key, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(phone.peerKey, key);
    phone.rename('随身手机');
    await phone.sendText('profile-flush', '同步头像');
    expect(desktop.peerName, '随身手机');
    expect(desktop.peerKey, key);
    desktop.setAvatar(null);
    await _until(() => phone.peerAvatar == null);
    desktop.setAvatar(png);
    await _until(() => phone.peerAvatar != null);
    desktop.setAvatar(Uint8List.fromList([0, 1, 2]));
    await _until(() => phone.peerAvatar == null);
    desktop.setAvatar(png);
    await _until(() => phone.peerAvatar != null);
    desktop.setAvatar(Uint8List(256 * 1024 + 1)..setAll(0, png));
    await _until(() => phone.peerAvatar == null);
    final port = desktop.port;
    await phone.stop();
    await _until(() => !desktop.online);
    await desktop.stop();
    desktop = makeLink(true, port: port);
    await desktop.start();
    expect(desktop.peerAvatar, orderedEquals(png));
    expect(desktop.peerName, '随身手机');
    expect(desktop.peerKey, key);
    phone = makeLink(false);
    await phone.start();
    await _until(() => desktop.online && phone.online);
    expect(desktop.peerAvatar, isNull);
    expect(desktop.peerKey, key);
    phone.setAvatar(png);
    await _until(() => desktop.peerAvatar != null);
    await desktop.forget();
    await phone.forget();
    expect(desktop.peerAvatar, isNull);
    expect(desktop.peerKey, isNull);
    await pair();
    expect(desktop.peerKey, isNot(key));
  });

  test('双端发送时间精确到微秒，阅后时长接受 5 至 60，异常值不会降级', () async {
    await pair();
    expect(phone.supportsReceipts, isTrue);
    expect(desktop.supportsBurn, isTrue);
    await phone.sendText('normal', '普通消息', sentAt: at);
    expect(receivedDesktop.single.sentAt!.isAtSameMomentAs(at), isTrue);
    expect(receivedDesktop.single.burnSeconds, 0);
    for (final seconds in [5, 6, 10, 29, 60]) {
      await Future.wait([
        desktop.sendText(
          'pc-$seconds',
          '电脑消息',
          sentAt: at,
          burnSeconds: seconds,
        ),
        phone.sendText(
          'phone-$seconds',
          '手机消息',
          sentAt: at,
          burnSeconds: seconds,
        ),
      ]);
      expect(receivedDesktop.last.burnSeconds, seconds);
      expect(receivedPhone.last.burnSeconds, seconds);
      expect(receivedPhone.last.sentAt!.isAtSameMomentAs(at), isTrue);
    }
    for (final seconds in [-1, 1, 4, 61, 1000]) {
      await expectLater(
        phone.sendText('rejected', '禁止降级', burnSeconds: seconds),
        blocked,
      );
      await expectLater(
        desktop.sendFile('rejected', 'not-opened.png', burnSeconds: seconds),
        blocked,
      );
    }
    expect(receivedDesktop, hasLength(6));
    expect(receivedPhone, hasLength(5));
    expect(desktop.online, isTrue);
  });

  test('缺少回执能力的一端只能收发普通消息，双方都不能传送阅后载荷', () async {
    await phone.stop();
    phone = makeLink(false, withReceipts: false);
    await phone.start();
    await pair();
    for (final link in [desktop, phone]) {
      expect(link.supportsReceipts, isFalse);
      expect(link.supportsBurn, isFalse);
      expect(link.supportsActions, isFalse);
      expect(link.supportsBurnVideo, isFalse);
      await expectLater(
        link.sendFile(
          'no-video',
          'not-opened.mp4',
          burnSeconds: 10,
          video: true,
        ),
        blocked,
      );
      await expectLater(link.sendReceipt('k', 'deleted', at), blocked);
      await expectLater(link.sendReceipt('k', 'seal:5', at), blocked);
      await expectLater(link.sendReceipt('k', 'read', at), blocked);
      await expectLater(link.sendText('k', '机密', burnSeconds: 10), blocked);
      await expectLater(
        link.sendFile('f', 'not-opened.png', burnSeconds: 10),
        blocked,
      );
    }
    expect(receivedDesktop, isEmpty);
    expect(receivedPhone, isEmpty);
    await desktop.sendText('ok', '普通消息', replyTo: 'parent');
    expect(receivedPhone.single.text, '普通消息');
    expect(receivedPhone.single.replyTo, isNull);
    final sample = await File(p.join(root.path, '普通.txt'))
        .writeAsString('普通文件');
    await phone.sendFile('legacy-file', sample.path, replyTo: 'ok');
    expect(receivedDesktop.single.replyTo, isNull);
    expect(await File(receivedDesktop.single.path!).readAsString(), '普通文件');
  });

  test('回复只引用原消息编号，双向文字文件都保留引用，非法引用忽略', () async {
    await pair();
    expect(desktop.supportsActions && phone.supportsActions, isTrue);
    await desktop.sendText('original', '只留在原消息中的内容');
    await phone.sendText('answer', '收到', replyTo: 'original', sentAt: at);
    expect(receivedDesktop.single.replyTo, 'original');
    expect(receivedDesktop.single.text, '收到');
    expect(receivedDesktop.single.sentAt!.isAtSameMomentAs(at), isTrue);
    final image = await File(p.join(root.path, '示例.png')).writeAsBytes(png);
    await desktop.sendFile('pic', image.path, replyTo: 'answer');
    expect(receivedPhone.last.replyTo, 'answer');
    expect(receivedPhone.last.text, isNull);
    expect(
      await File(receivedPhone.last.path!).readAsBytes(),
      orderedEquals(png),
    );
    await phone.sendText('self', '不能引用自己', replyTo: 'self');
    expect(receivedDesktop.last.replyTo, isNull);
    await phone.sendText('long', '太长的引用', replyTo: 'x' * 129);
    expect(receivedDesktop.last.replyTo, isNull);
    await phone.sendText('empty', '无引用');
    expect(receivedDesktop.last.replyTo, isNull);
  });

  test('双端删除和转阅后操作串行落库，ACK 独立、同一时间戳重试去重', () async {
    await pair();
    final entered = Completer<void>(), gate = Completer<void>();
    final order = <String>[];
    saveReceipt = (id, type, stamp) async {
      order.add(type);
      if (type == 'seal:5') {
        entered.complete();
        await gate.future;
      }
    };
    var acknowledged = false;
    final first = desktop.sendReceipt('same', 'seal:5', at).then((_) {
      acknowledged = true;
    });
    await entered.future.timeout(const Duration(seconds: 4));
    final duplicate = desktop.sendReceipt('same', 'seal:5', at);
    final last = desktop.sendReceipt('same', 'deleted', at);
    await desktop
        .sendText('same', '独立 ACK')
        .timeout(const Duration(seconds: 4));
    expect(acknowledged, isFalse);
    expect(order, ['seal:5']);
    gate.complete();
    await Future.wait([first, duplicate, last]);
    expect(order, ['seal:5', 'deleted']);
    await desktop.sendReceipt('same', 'deleted', at);
    expect(receipts, [
      (false, 'same', 'seal:5', at.microsecondsSinceEpoch),
      (false, 'same', 'deleted', at.microsecondsSinceEpoch),
    ]);
    saveReceipt = (_, _, _) async {
      throw const FileSystemException('未保存');
    };
    await expectLater(phone.sendReceipt('reverse', 'seal:60', at), blocked);
    saveReceipt = null;
    await phone.sendReceipt('reverse', 'seal:60', at);
    expect(receipts.last, (
      true,
      'reverse',
      'seal:60',
      at.microsecondsSinceEpoch,
    ));
    await phone.stop();
    await _until(() => !desktop.online);
    expect(desktop.supportsActions, isFalse);
    await phone.start();
    await _until(() => desktop.online && phone.online);
    expect(desktop.supportsActions && phone.supportsActions, isTrue);
    await phone.sendReceipt('reverse', 'deleted', at);
    expect(receipts.last.$3, 'deleted');
  });

  test('转阅后仅接受规范的 5 到 60 秒整数，拒绝无效或混淆操作', () async {
    await pair();
    for (final type in [
      'seal',
      'seal:',
      'seal:0',
      'seal:4',
      'seal:61',
      'seal:05',
      'seal:1e1',
      'seal:5.0',
      'seal:+5',
      'seal: 5',
      'seal:5 ',
      'delete',
      'deleted:',
    ]) {
      await expectLater(phone.sendReceipt('k', type, at), blocked);
    }
    expect(receipts, isEmpty);
    for (var n = 5; n <= 60; n++) {
      await phone.sendReceipt('k', 'seal:$n', at);
    }
    expect(receipts, hasLength(56));
    expect(phone.online && desktop.online, isTrue);
  });

  test('回执落库后才确认，可幂等重试，等待中不影响相同编号的消息 ACK', () async {
    await pair();
    final entered = Completer<void>();
    final gate = Completer<void>();
    var acknowledged = false;
    saveReceipt = (_, _, _) async {
      entered.complete();
      await gate.future;
    };
    final pending = phone.sendReceipt('m', 'read', at).then((_) {
      acknowledged = true;
    });
    await entered.future.timeout(const Duration(seconds: 3));
    await phone.sendText('m', '独立消息').timeout(const Duration(seconds: 3));
    expect(acknowledged, isFalse);
    gate.complete();
    await pending;
    expect(receipts.single, (true, 'm', 'read', at.microsecondsSinceEpoch));
    await phone.sendReceipt('m', 'read', at);
    expect(receipts, hasLength(1));
    saveReceipt = (_, _, _) async {
      throw const FileSystemException('保存失败');
    };
    await expectLater(desktop.sendReceipt('q', 'opened', at), blocked);
    saveReceipt = null;
    await desktop.sendReceipt('q', 'opened', at);
    await desktop.sendReceipt('q', 'burned', at);
    expect(receipts.skip(1).map((r) => r.$3), ['opened', 'burned']);
    await expectLater(desktop.sendReceipt('q', 'unknown', at), blocked);
    expect(phone.online, isTrue);
  });

  test('回执等待时断开不会产生假成功，重连后允许重发', () async {
    await pair();
    final entered = Completer<void>(), gate = Completer<void>();
    saveReceipt = (_, _, _) async {
      entered.complete();
      await gate.future;
    };
    final outcome = expectLater(
      phone.sendReceipt('pending', 'read', at),
      blocked,
    );
    await entered.future.timeout(const Duration(seconds: 3));
    await phone.stop();
    await outcome;
    gate.complete();
    saveReceipt = null;
    await _until(() => !desktop.online);
    await phone.start();
    await _until(() => desktop.online && phone.online);
    await phone.sendReceipt('pending', 'read', at);
    expect(receipts.last, (true, 'pending', 'read', at.microsecondsSinceEpoch));
  });

  test('阅后图片仅保存在私有目录，文件时间可还原且不向对端暴露原文件名', () async {
    await pair();
    final source = await File(p.join(root.path, '照片.PNG')).writeAsBytes(png);
    await Future.wait([
      phone.sendFile('pic1', source.path, sentAt: at, burnSeconds: 5),
      desktop.sendFile('pic2', source.path, sentAt: at, burnSeconds: 60),
    ]);
    for (final (entry, folder, seconds) in [
      (receivedDesktop.single, 'pc', 5),
      (receivedPhone.single, 'phone', 60),
    ]) {
      expect(entry.burnSeconds, seconds);
      expect(entry.name, 'image.png');
      expect(entry.video, isFalse);
      expect(entry.sentAt!.isAtSameMomentAs(at), isTrue);
      expect(p.dirname(entry.path!), p.join(root.path, folder, 'burn'));
      expect(p.basename(entry.path!), isNot(entry.name));
      expect(await File(entry.path!).readAsBytes(), orderedEquals(png));
    }
    expect(await desktop.inbox.exists(), isFalse);
    expect(await phone.inbox.exists(), isFalse);
    await desktop.sendFile('ordinary', source.path, sentAt: at);
    expect(p.dirname(receivedPhone.last.path!), phone.inbox.path);
    expect(receivedPhone.last.name, '照片.PNG');
    expect(receivedPhone.last.sentAt!.isAtSameMomentAs(at), isTrue);
    expect(receivedPhone.last.burnSeconds, 0);
  });

  test('阅后图片发送限制、回调失败和主动取消均不遗留私密文件', () async {
    await pair();
    final source = await File(p.join(root.path, '照片.png')).writeAsBytes(png);
    final other = await File(p.join(root.path, '无效.png'))
        .writeAsString('非图片字节');
    await expectLater(
      phone.sendFile('bad', source.path, name: 'a.pdf', burnSeconds: 5),
      blocked,
    );
    await expectLater(
      phone.sendFile('bad', other.path, burnSeconds: 60),
      blocked,
    );
    final oversized = await File(p.join(root.path, 'large.png'))
        .writeAsBytes(png);
    final stream = await oversized.open(mode: FileMode.append);
    await stream.truncate(32 * 1024 * 1024 + 1);
    await stream.close();
    await expectLater(
      phone.sendFile('big', oversized.path, burnSeconds: 10),
      blocked,
    );
    final private = Directory(p.join(root.path, 'pc', 'burn'));
    beforeSave = (_) async {
      throw const FileSystemException('接收记录保存失败');
    };
    await expectLater(
      phone.sendFile('private', source.path, burnSeconds: 10),
      blocked,
    );
    expect(await private.list().length, 0);
    beforeSave = null;
    sentProgress = (id, bytes, total) {
      if (id == 'cancel' && bytes == 0) desktop.cancel(id);
    };
    await expectLater(
      phone.sendFile('cancel', source.path, burnSeconds: 60),
      blocked,
    );
    await phone.sendText('flush', '后续消息');
    expect(await private.list().length, 0);
    expect(receivedDesktop.single.text, '后续消息');
    expect(await desktop.inbox.exists(), isFalse);
  });

  // Header fixtures exercise transport and admission, not decoder support.
  Uint8List videoBytes(String ext, {int size = 128}) {
    final bytes = Uint8List(size);
    if (ext == 'webm' || ext == 'mkv') {
      final docType = ext == 'webm' ? 'webm' : 'matroska';
      bytes.setAll(0, [
        0x1a,
        0x45,
        0xdf,
        0xa3,
        0x83 + docType.length,
        0x42,
        0x82,
        0x80 + docType.length,
        ...ascii.encode(docType),
      ]);
    } else {
      final brand = switch (ext) {
        'mov' => 'qt  ',
        'm4v' => 'M4V ',
        _ => 'isom',
      };
      bytes.setAll(0, [
        0,
        0,
        0,
        24,
        ...ascii.encode('ftyp$brand'),
        0,
        0,
        0,
        0,
        ...ascii.encode('isommp42'),
      ]);
    }
    return bytes;
  }

  test('双方协商私密视频，流式接收五种容器、匿名文件名和回复编号', () async {
    await pair();
    expect(desktop.supportsBurnVideo && phone.supportsBurnVideo, isTrue);
    var index = 0;
    for (final ext in ['mp4', 'mov', 'm4v', 'webm', 'mkv']) {
      final bytes = videoBytes(ext, size: 333333);
      final source = await File(p.join(root.path, '行程草稿.$ext'))
          .writeAsBytes(bytes);
      expect(await isBurnVideoFile(source.path), isTrue);
      expect(await isBurnImageFile(source.path), isFalse);
      final fromPhone = index++ % 2 == 0;
      final sender = fromPhone ? phone : desktop;
      final seconds = fromPhone ? 5 : 60;
      await sender.sendFile(
        'movie$index',
        source.path,
        video: true,
        sentAt: at,
        burnSeconds: seconds,
        replyTo: 'earlier',
      );
      final got = (fromPhone ? receivedDesktop : receivedPhone).last;
      expect(got.video, isTrue);
      expect(got.burnSeconds, seconds);
      expect(got.replyTo, 'earlier');
      expect(got.name, 'video.$ext');
      expect(got.sentAt!.isAtSameMomentAs(at), isTrue);
      expect(got.size, bytes.length);
      expect(
        p.dirname(got.path!),
        p.join(root.path, fromPhone ? 'pc' : 'phone', 'burn'),
      );
      expect(got.path, isNot(contains('行程草稿')));
      expect(await File(got.path!).readAsBytes(), orderedEquals(bytes));
    }
    expect(await phone.inbox.exists(), isFalse);
    expect(await desktop.inbox.exists(), isFalse);
    final original = File(p.join(root.path, '行程草稿.mp4'));
    await phone.sendFile('ordinary-video', original.path);
    expect(receivedDesktop.last.name, '行程草稿.mp4');
    expect(receivedDesktop.last.video, isFalse);
    expect(receivedDesktop.last.burnSeconds, 0);
    expect(p.dirname(receivedDesktop.last.path!), desktop.inbox.path);
  });

  test('不允许视频降级、改名冒充、超过 512 MiB 或伪装成私密图片', () async {
    await pair();
    final source = await File(p.join(root.path, '视频.mp4'))
        .writeAsBytes(videoBytes('mp4'));
    final mismatch = await File(p.join(root.path, '改名.mp4')).writeAsBytes(png);
    expect(await isBurnVideoFile(mismatch.path), isFalse);
    expect(await isBurnImageFile(mismatch.path, name: '照片.png'), isTrue);
    expect(await isBurnVideoFile(source.path, name: '错误.webm'), isFalse);
    await expectLater(
      phone.sendFile('downgrade', source.path, video: true),
      blocked,
    );
    await expectLater(
      phone.sendFile('as-image', source.path, burnSeconds: 5),
      blocked,
    );
    await expectLater(
      phone.sendFile('wrong', mismatch.path, video: true, burnSeconds: 10),
      blocked,
    );
    await expectLater(
      phone.sendFile(
        'pdf',
        source.path,
        name: '秘密.pdf',
        video: true,
        burnSeconds: 10,
      ),
      blocked,
    );
    final file = await source.open(mode: FileMode.append);
    try {
      await file.truncate(512 * 1024 * 1024);
      expect(await isBurnVideoFile(source.path), isTrue);
      await file.truncate(512 * 1024 * 1024 + 1);
      expect(await isBurnVideoFile(source.path), isFalse);
    } finally {
      await file.close();
    }
    await expectLater(
      phone.sendFile('oversize', source.path, video: true, burnSeconds: 60),
      blocked,
    );
    expect(receivedDesktop, isEmpty);
    expect(await desktop.inbox.exists(), isFalse);
    expect(desktop.online, isTrue);
  });

  test('取消私密视频或接收记录未落库时不留下文件', () async {
    await pair();
    final source = await File(p.join(root.path, 'private.webm'))
        .writeAsBytes(videoBytes('webm', size: 300000));
    final folder = Directory(p.join(root.path, 'pc', 'burn'));
    beforeSave = (_) async {
      throw const FileSystemException('保存失败');
    };
    await expectLater(
      phone.sendFile('save', source.path, video: true, burnSeconds: 10),
      blocked,
    );
    expect(await folder.list().length, 0);
    beforeSave = null;
    sentProgress = (id, bytes, total) {
      if (id == 'cancel-video' && bytes == 0) desktop.cancel(id);
    };
    await expectLater(
      phone.sendFile('cancel-video', source.path, video: true, burnSeconds: 10),
      blocked,
    );
    await phone.sendText('flush-video', '后续消息');
    expect(await folder.list().length, 0);
    expect(receivedDesktop.single.text, '后续消息');
    expect(await desktop.inbox.exists(), isFalse);
    expect(await source.exists(), isTrue);
  });

  test('ACK 等待接收回调，失败可重试，重复消息不再次落库', () async {
    await pair();
    final entered = Completer<void>();
    final gate = Completer<void>();
    beforeSave = (_) async {
      entered.complete();
      await gate.future;
    };
    var acknowledged = false;
    final first = phone.sendText('msg1', '手机 → 电脑\n第二行').then((_) {
      acknowledged = true;
    });
    await entered.future.timeout(const Duration(seconds: 5));
    expect(acknowledged, isFalse);
    gate.complete();
    await first;
    expect(acknowledged, isTrue);
    await phone.sendText('msg1', '手机 → 电脑\n第二行');
    expect(receivedDesktop.single.text, '手机 → 电脑\n第二行');
    beforeSave = (_) async {
      throw const FileSystemException('磁盘错误');
    };
    await expectLater(
      phone.sendText('msg2', '待重试'),
      throwsA(isA<LanException>()),
    );
    beforeSave = null;
    await phone.sendText('msg2', '已重试');
    await desktop.sendText('msg3', '电脑 → 手机');
    expect(receivedDesktop.last.text, '已重试');
    expect(receivedPhone.single.text, '电脑 → 手机');
    expect(desktop.online, isTrue);
  });

  test('接收目录被占用时记录系统码，重复失败仅提示一次，恢复后可重试', () async {
    await phone.stop();
    final log = SystemLog(root, memoryOnly: true);
    final notices = <LogEntry>[];
    log.onProblem = notices.add;
    phone = makeLink(false, broadcast: false, systemLog: log);
    await phone.start();
    await pair();
    final source = await File(p.join(root.path, 'secret.bin')).create();
    final obstruction = await File(phone.inbox.path).create();
    for (var i = 0; i < 2; ++i) {
      await expectLater(desktop.sendFile('retry', source.path), blocked);
    }
    expect(receivedPhone, isEmpty);
    expect(notices.single.event, LogEvent.receive);
    await obstruction.delete();
    await desktop.sendFile('retry', source.path);
    expect(receivedPhone.single.name, 'secret.bin');
    final rows = (await log.snapshot())
        .where((r) => r.event == LogEvent.receive)
        .toList();
    expect(rows.map((r) => r.level), [LogLevel.error, LogLevel.info]);
    expect(rows.first.native, isNotNull);
    expect(rows.last.code, LogCode.ok);
    expect(jsonEncode(rows), isNot(contains('secret.bin')));
    await log.close();
  });

  test('双向流式文件传输，重名、空文件、路径分隔符和重复投递', () async {
    await pair();
    final bytes = Uint8List.fromList(
      List.generate(1024 * 1024 + 23, (i) => i % 251),
    );
    final sample = await File(p.join(root.path, '样本.bin')).writeAsBytes(bytes);
    final empty = await File(p.join(root.path, '空.txt')).create();
    await Future.wait([
      desktop.sendFile('big', sample.path, name: r'..\../文件.bin'),
      phone.sendFile('empty', empty.path),
    ]);
    final saved = receivedPhone.single;
    expect(saved.name, '文件.bin');
    expect(saved.size, bytes.length);
    expect(saved.path, p.join(phone.inbox.path, '文件.bin'));
    expect(await File(saved.path!).readAsBytes(), orderedEquals(bytes));
    expect(await File(receivedDesktop.single.path!).length(), 0);
    await desktop.sendFile('big', sample.path, name: '文件.bin');
    expect(receivedPhone, hasLength(1));
    await desktop.sendFile('duplicate', empty.path, name: '文件.bin');
    expect(receivedPhone.last.name, '文件 (1).bin');
    expect(await File(saved.path!).length(), bytes.length);
    expect(await phone.inbox.list().length, 2);
  });

  test('并行双向发送跨分块边界的多批文件，落盘内容和末尾长度保持一致', () async {
    await pair();
    const batch = 512 * 1024;
    for (final delta in [-1, 0, 1, 131071]) {
      Future<File> sample(String name, int length, int seed) async {
        final payload = Uint8List(length);
        for (var i = 0; i < length; i++) {
          payload[i] = (i * 17 + (i >> 15) * 19 + seed) & 255;
        }
        return File(p.join(root.path, name)).writeAsBytes(payload);
      }

      final pcFile = await sample('pc$delta.bin', batch * 3 + delta, 2);
      final mobileFile = await sample('phone$delta.bin', batch * 2 - delta, 59);
      await Future.wait([
        desktop.sendFile('a$delta', pcFile.path),
        phone.sendFile('b$delta', mobileFile.path),
      ]);
      for (final (file, item) in [
        (pcFile, receivedPhone.last),
        (mobileFile, receivedDesktop.last),
      ]) {
        expect(item.size, await file.length());
        expect(
          await sha256.bind(File(item.path!).openRead()).first,
          await sha256.bind(file.openRead()).first,
        );
      }
    }
  });

  for (final changed in [false, true]) {
    test('普通大文件断线后保留进度，校验前缀并重连，替换同样大小源文件=$changed', () async {
      await pair();
      const size = 20 * 1024 * 1024 + 321;
      const id = 'resume';
      final temp = Directory(p.join(root.path, 'phone', 'partial'));
      final source = await File(p.join(root.path, 'resumable.zip'))
          .writeAsBytes(
            Uint8List(size)
              ..[0] = 66
              ..[size - 1] = 120,
          );
      final disconnected = Completer<void>();
      Timer? cut;
      sentProgress = (key, bytes, total) {
        if (key != id || bytes != 0 || cut != null) return;
        cut = Timer.periodic(const Duration(milliseconds: 3), (timer) {
          if (!temp.existsSync()) return;
          final parts = temp.listSync(recursive: true).whereType<File>();
          if (parts.isEmpty || parts.first.lengthSync() < 1024 * 1024) return;
          timer.cancel();
          unawaited(phone.stop().whenComplete(disconnected.complete));
        });
      };
      try {
        await expectLater(
          desktop.sendFile(id, source.path),
          throwsA(isA<LanException>()),
        );
        await disconnected.future.timeout(const Duration(seconds: 4));
      } finally {
        cut?.cancel();
      }
      expect(receivedPhone, isEmpty);
      final partial = temp.listSync(recursive: true).whereType<File>().single;
      final retained = await partial.length();
      expect(retained, inExclusiveRange(0, size));
      expect(await phone.inbox.list().length, 0);
      if (changed) {
        await source.writeAsBytes(
          Uint8List(size)
            ..[0] = 71
            ..[size - 1] = 33,
        );
      }
      phone = makeLink(false);
      await phone.start();
      await phone.connect('127.0.0.1');
      await _until(() => phone.online && desktop.online);
      int? initial;
      sentProgress = (key, bytes, total) {
        initial ??= bytes;
      };
      await desktop.sendFile(id, source.path);
      expect(initial, changed ? 0 : retained);
      expect(receivedPhone, hasLength(1));
      final copy = File(receivedPhone.single.path!);
      expect(await copy.length(), size);
      expect(
        await sha256.bind(copy.openRead()).first,
        await sha256.bind(source.openRead()).first,
      );
      expect(await partial.exists(), isFalse);
    });
  }

  test('主动取消大文件丢弃断点，重新发送从零开始', () async {
    await pair();
    final file = await File(p.join(root.path, 'stop.bin'))
        .writeAsBytes(Uint8List(8 * 1024 * 1024 + 1));
    sentProgress = (id, bytes, total) {
      if (bytes == 0) desktop.cancel(id);
    };
    await expectLater(
      phone.sendFile('cancel-in', file.path),
      throwsA(isA<TransferDeclined>()),
    );
    await phone.sendText('after-decline', '确认取消');
    final temp = Directory(p.join(root.path, 'pc', 'partial'));
    expect(temp.listSync(recursive: true).whereType<File>(), isEmpty);
    expect(receivedDesktop, hasLength(1));
    int? initial;
    sentProgress = (id, bytes, total) {
      initial ??= bytes;
    };
    await phone.sendFile('cancel-in', file.path);
    expect(initial, 0);
    expect(receivedDesktop.last.size, await file.length());
  });

  test('接收方取消后清理临时文件，发送端得到失败结果', () async {
    await pair();
    final source = await File(p.join(root.path, '取消.bin'))
        .writeAsBytes(Uint8List(600000));
    final aborted = Completer<void>();
    sentProgress = (id, bytes, total) {
      if (id == 'inbound' && bytes == 0) desktop.cancel(id);
      if (id == 'inbound' && bytes < 0 && !aborted.isCompleted) {
        aborted.complete();
      }
    };
    await expectLater(
      phone.sendFile('inbound', source.path),
      throwsA(isA<LanException>()),
    );
    await aborted.future.timeout(const Duration(seconds: 5));
    await phone.sendText('after', '手机发送取消后的消息');
    expect(receivedDesktop.single.text, '手机发送取消后的消息');
    expect(await desktop.inbox.list().length, 0);
  });

  test('发送取消后不留半文件，重试可成功', () async {
    await pair();
    final sample = await File(p.join(root.path, 'a.bin'))
        .writeAsBytes(Uint8List(300000));
    sentProgress = (id, bytes, total) {
      if (id == 'retry' && bytes == 0) desktop.cancel(id);
    };
    await expectLater(
      desktop.sendFile('retry', sample.path),
      throwsA(isA<LanException>()),
    );
    await desktop.sendText('end', '之后的消息正常送达');
    expect(receivedPhone.single.text, '之后的消息正常送达');
    expect(await phone.inbox.list().length, 0);
    sentProgress = null;
    await desktop.sendFile('retry', sample.path);
    expect(receivedPhone.last.size, 300000);
  });

  test('重启后自动验证并重连，陌生手机不能取代已配对设备', () async {
    await pair();
    final port = desktop.port;
    await phone.stop();
    await _until(() => !desktop.online);
    final stranger = makeLink(false, directory: 'other');
    try {
      await stranger.start();
      await stranger.connect('127.0.0.1');
      await _until(() => !stranger.connecting);
      expect(stranger.online, isFalse);
      expect(desktop.online, isFalse);
      expect(desktop.code, isNull);
    } finally {
      await stranger.stop();
    }
    await desktop.stop();
    desktop = makeLink(true, port: port);
    await desktop.start();
    expect(desktop.paired, isTrue);
    phone = makeLink(false);
    await phone.start();
    await _until(() => phone.online && desktop.online);
    expect(phone.code, isNull);
    await phone.sendText('again', '会话已恢复');
    expect(receivedDesktop.single.text, '会话已恢复');
  });
}
