import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:airsub/src/network/lan_link.dart';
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
    int? port,
    Uint8List? avatar,
    bool withReceipts = true,
  }) {
    final home = Directory(
      p.join(root.path, directory ?? (host ? 'pc' : 'phone')),
    );
    final received = host ? receivedDesktop : receivedPhone;
    return LanLink(
      host: host,
      avatar: avatar,
      onReceipt: withReceipts
          ? (id, type, time) async {
              await saveReceipt?.call(id, type, time);
              receipts.add((host, id, type, time.microsecondsSinceEpoch));
            }
          : null,
      loopbackOnly: true,
      port: port ?? (host ? 0 : desktop.port),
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
    expect(phone.peerKey, desktop.peerKey);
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
      await expectLater(link.sendReceipt('k', 'read', at), blocked);
      await expectLater(link.sendText('k', '机密', burnSeconds: 10), blocked);
      await expectLater(
        link.sendFile('f', 'not-opened.png', burnSeconds: 10),
        blocked,
      );
    }
    expect(receivedDesktop, isEmpty);
    expect(receivedPhone, isEmpty);
    await desktop.sendText('ok', '普通消息');
    expect(receivedPhone.single.text, '普通消息');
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

  test('阅后图片仅保存在私有目录，文件时间与原文件名可还原', () async {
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
      expect(entry.name, '照片.PNG');
      expect(entry.sentAt!.isAtSameMomentAs(at), isTrue);
      expect(p.dirname(entry.path!), p.join(root.path, folder, 'burn'));
      expect(p.basename(entry.path!), isNot(entry.name));
      expect(await File(entry.path!).readAsBytes(), orderedEquals(png));
    }
    expect(await desktop.inbox.exists(), isFalse);
    expect(await phone.inbox.exists(), isFalse);
    await desktop.sendFile('ordinary', source.path, sentAt: at);
    expect(p.dirname(receivedPhone.last.path!), phone.inbox.path);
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
