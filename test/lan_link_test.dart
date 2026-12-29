import 'dart:async';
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

  LanLink makeLink(bool host, {String? directory, int? port}) {
    final home = Directory(
      p.join(root.path, directory ?? (host ? 'pc' : 'phone')),
    );
    final received = host ? receivedDesktop : receivedPhone;
    return LanLink(
      host: host,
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
    final blocked = throwsA(isA<LanException>());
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
