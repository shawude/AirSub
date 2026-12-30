import 'dart:io';

import 'package:airsub/src/network/lan_link.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _until(bool Function() check, String reason) async {
  final elapsed = Stopwatch()..start();
  while (!check()) {
    if (elapsed.elapsed > const Duration(seconds: 10)) fail(reason);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late Directory root;
  late List<LanLink> nodes;
  late List<(String, String, String, LanMessage)> received;
  late List<(String, String, String)> read;
  const ip = '127.0.0.1';

  Future<LanLink> device(
    String name, {
    int? peer,
    int port = 0,
    bool privateOnly = false,
  }) async {
    final dir = Directory('${root.path}/$name');
    final link = LanLink(
      desktop: name == 'A',
      home: dir,
      inbox: Directory('${dir.path}/files'),
      name: name,
      port: port,
      loopbackPeerPort: peer,
      loopbackOnly: true,
      onChanged: () {},
      onProgress: (_, _, _) {},
      onMessage: (m) async => received.add((name, 'private', '', m)),
      onGroupMessage: privateOnly
          ? null
          : (room, sender, m) async => received.add((name, room, sender, m)),
      onGroupRead: (room, sender, id, at) async => read.add((room, sender, id)),
    );
    nodes.add(link);
    await link.start();
    expect(link.running, isTrue, reason: link.error);
    return link;
  }

  Future<void> pair(LanLink host, LanLink guest) async {
    await guest.connect(ip);
    await _until(() => host.code != null && guest.code != null, '配对码');
    expect(host.code, guest.code);
    await Future.wait([host.confirm(), guest.confirm()]);
    await _until(() => host.online && guest.online, '建立私聊');
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('airsub-groups-');
    received = [];
    read = [];
    nodes = [];
  });
  tearDown(() async {
    await Future.wait(nodes.map((node) => node.stop()));
    await root.delete(recursive: true);
  });

  test('已配对设备自动入群，群主离线后两名未配对的成员可重连并互传', () async {
    final a = await device('A');
    var b = await device('B', peer: a.port);
    await pair(a, b);
    await a.selectPeer(null);
    final c = await device('C', peer: a.port);
    await pair(a, c);
    final keys = a.pairedDevices.map((d) => d.key).toList();
    expect(a.pairedDevices.every((d) => d.supportsGroups), isTrue);
    final group = await a.groups.create('家庭', keys);
    final key = group.key;
    await _until(
      () => b.groups.find(key) != null && c.groups.find(key) != null,
      '自动入群',
    );
    final bg = b.groups.find(key)!;
    final cg = c.groups.find(key)!;
    await _until(
      () =>
          a.groups.onlineCount(group) == 2 &&
          b.groups.onlineCount(bg) == 2 &&
          c.groups.onlineCount(cg) == 2,
      '三方直连',
    );
    expect(b.pairedDevices, hasLength(1));
    expect(c.pairedDevices, hasLength(1));
    expect(a.peerKey, c.peerKey);
    await a.sendText('original', '仍在私聊');
    expect(received.single.$2, 'private');
    expect(received.single.$1, 'C');
    await a.stop();
    final port = b.port;
    await b.stop();
    b = await device('B', port: port, peer: a.port);
    await _until(
      () => b.groups.online(key, cg.me) && c.groups.online(key, bg.me),
      '无群主重连',
    );
    expect(b.groups.onlineCount(bg), 1);
    final id = bg.messageId();
    await b.groups.sendText(key, cg.me, id, '独立发送', DateTime.now(), null);
    final (_, room, from, raw) = received.last;
    expect(room, key);
    expect(from, bg.me);
    expect(raw.text, '独立发送');
    await c.groups.markRead(key, bg.me, id, DateTime.now());
    expect(read.single, (key, cg.me, id));
    final file = await File('${root.path}/sample.txt').writeAsString('直接送给 B');
    await c.groups.sendFile(
      key,
      bg.me,
      cg.messageId(),
      file.path,
      '清单.txt',
      DateTime.now(),
      id,
      null,
    );
    expect(received.last.$1, 'B');
    expect(received.last.$3, cg.me);
    expect(received.last.$4.replyTo, id);
    expect(await File(received.last.$4.path!).readAsString(), '直接送给 B');
    expect(received, hasLength(3));
  });

  test('群主分别作为发起端和监听端配对，私聊切换不改变群聊路由', () async {
    final b = await device('B');
    final a = await device('A', peer: b.port);
    await pair(b, a);
    final original = a.peerKey!;
    await a.selectPeer(null);
    final c = await device('C', peer: a.port);
    await pair(a, c);
    final other = a.peerKey!;
    final group = await a.groups.create('混合方向', [original, other]);
    await _until(
      () =>
          b.groups.list.isNotEmpty &&
          c.groups.list.isNotEmpty &&
          nodes.every((d) => d.groups.onlineCount(d.groups.list.single) == 2),
      '混合配对方向下三端直连',
    );
    final bg = b.groups.list.single;
    final cg = c.groups.list.single;
    await a.selectPeer(original);
    await _until(() => a.online && b.online && !c.online, '切回首个配对');
    expect(a.groups.onlineCount(group), 2);
    await c.groups.sendText(
      group.key,
      group.me,
      cg.messageId(),
      '独立会话',
      DateTime.now(),
      null,
    );
    await a.sendText('private', '私聊测试');
    expect(received.first.$1, 'A');
    expect(received.first.$2, group.key);
    expect(received.last.$1, 'B');
    expect(received.last.$2, 'private');
    b.rename('平板');
    await _until(() => c.groups.nameOf(cg.member(bg.me)!) == '平板', '同步成员昵称');
    await a.groups.edit(group.key, remove: cg.me);
    await _until(
      () => c.groups.list.isEmpty && b.groups.list.single.members.length == 2,
      '撤销被移除成员的连接',
    );
    expect(b.groups.online(group.key, cg.me), isFalse);
    expect(a.online && b.online, isTrue);
    await a.groups.leave(group.key);
    await _until(() => b.groups.list.isEmpty, '群主解散');
    expect(a.pairedDevices, hasLength(2));
  });

  test('仅私聊客户端保持原有传输，升级重连后无需重新配对即可入群', () async {
    final a = await device('A');
    final b = await device('B', peer: a.port, privateOnly: true);
    await pair(a, b);
    final oldKey = b.peerKey!;
    expect(a.pairedDevices.single.supportsGroups, isFalse);
    await a.sendText('private-only', '保持私聊');
    expect(received.single.$4.text, '保持私聊');
    await a.selectPeer(null);
    final c = await device('C', peer: a.port);
    await pair(a, c);
    final keys = [oldKey, c.peerKey!];
    await expectLater(
      a.groups.create('待升级', keys),
      throwsA(isA<LanException>()),
    );
    final port = b.port;
    await b.stop();
    await a.selectPeer(oldKey);
    final upgraded = await device('B', port: port, peer: a.port);
    await _until(() => a.online && upgraded.online, '旧版已配对设备直接重连');
    expect(upgraded.peerKey, oldKey);
    expect(a.pairedDevices.every((d) => d.supportsGroups), isTrue);
    final room = await a.groups.create('已升级', keys);
    await _until(
      () =>
          upgraded.groups.find(room.key) != null &&
          c.groups.find(room.key) != null,
      '使用原配对入群',
    );
    expect(upgraded.pendingApproval, isFalse);
  });

  test('发起群聊需要两台不同的已配对设备，非法输入不写入名单', () async {
    final a = await device('A');
    final b = await device('B', peer: a.port);
    await pair(a, b);
    final first = a.peerKey!;
    await expectLater(
      a.groups.create('重复', [first, first]),
      throwsA(isA<LanException>()),
    );
    await expectLater(
      a.groups.create('陌生设备', [first, 'unknown']),
      throwsA(isA<LanException>()),
    );
    await expectLater(
      a.groups.create('   ', [first]),
      throwsA(isA<LanException>()),
    );
    expect(a.groups.list, isEmpty);
    expect(b.groups.list, isEmpty);
    expect(a.online && b.online, isTrue);
  });
}
