import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/local_vault.dart';
import 'package:airsub/src/network/lan_link.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Future<void> _until(bool Function() done, String note) async {
  final timer = Stopwatch()..start();
  while (!done()) {
    if (timer.elapsed > const Duration(seconds: 12)) fail('超时：$note');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late Directory root;
  late TransferController a, b, c;
  late Map<String, Uint8List> materials;
  late Map<String, int> ports;
  late List<TransferController> clients;
  Future<TransferController> open(String label) async {
    final dir = Directory(p.join(root.path, label));
    final vault = await LocalVault.open(
      dir,
      wrap: (raw) async {
        materials[label] = Uint8List.fromList(raw);
        return Uint8List(48);
      },
      unwrap: (_) async => Uint8List.fromList(materials[label]!),
    );
    final app = TransferController(
      desktop: label == 'A',
      home: dir,
      inbox: Directory(p.join(dir.path, 'inbox')),
      vault: vault,
      library: await Library.open(dir, vault: vault),
      loopback: true,
      testPort: ports[label] ?? 0,
      testPeerPort: label == 'A' ? null : ports['A'],
    );
    clients.add(app);
    await app.init();
    await app.start();
    expect(app.link.running, isTrue, reason: app.issue);
    ports[label] = app.link.port;
    app.name = app.nickname = '设备$label';
    app.link.rename(app.name);
    return app;
  }

  Future<void> pair(TransferController device) async {
    await device.link.connect('127.0.0.1');
    await _until(() => a.link.code != null && device.link.code != null, '配对');
    await a.link.confirm();
    await device.link.confirm();
    await _until(() => a.link.online && device.link.online, '私聊上线');
    await _until(
      () => a.link.pairedDevices.any(
        (d) => d.name == device.name && d.supportsGroups,
      ),
      '同步设备信息',
    );
  }

  late String key;
  late List<String> devices;
  Future<void> create() async {
    final group = await a.createGroup('茶水间', devices);
    key = group.key;
    await _until(
      () =>
          b.groups.isNotEmpty &&
          c.groups.isNotEmpty &&
          [
            a,
            b,
            c,
          ].every((app) => app.link.groups.onlineCount(app.groups.single) == 2),
      '全员直连',
    );
  }

  setUp(() async {
    materials = {};
    ports = {};
    clients = [];
    root = await Directory.systemTemp.createTemp('airsub-chat-');
    a = await open('A');
    b = await open('B');
    await pair(b);
    await a.selectDevice(null);
    c = await open('C');
    await pair(c);
    devices = a.link.pairedDevices.map((d) => d.key).toList();
  });
  tearDown(() async {
    await Future.wait(clients.map((app) => app.shutdown()));
    await root.delete(recursive: true);
  });

  test('群聊草稿、未读、引用、已读回执及后台私聊均独立，群资料加密持久化', () async {
    a.draft = '不发到群里';
    final privateKey = a.chatKey;
    await create();
    expect(a.currentGroup!.isOwner, isTrue);
    expect(b.currentGroup, isNull);
    expect(a.draft, isEmpty);
    a.draft = '群聊草稿';
    await a.enqueueText('午餐吃什么');
    await _until(
      () =>
          b.unreadCount(key) == 1 &&
          c.unreadCount(key) == 1 &&
          a.messages.single.delivery == Delivery.sent,
      '全员送达',
    );
    expect(b.messages, isEmpty);
    expect(c.messages, isEmpty);
    await c.enqueueText('私聊内容');
    await _until(() => a.unreadCount(privateKey!) == 1, '群聊时收到私聊');
    final sent = a.messages.single;
    expect(sent.group!.delivered, 2);
    expect(sent.readAt, isNull);
    await b.selectChat(key);
    expect(b.authorOf(b.messages.single), '设备A');
    await b.markVisible(b.messages.single);
    await _until(() => sent.group!.read == 1, '部分已读');
    expect(sent.readAt, isNull);
    await c.selectChat(key);
    await c.markVisible(c.messages.single);
    await _until(() => sent.readAt != null, '全员已读');
    expect(sent.status, '全部已读');
    b.chooseReply(b.messages.single);
    await b.enqueueText('三明治');
    await _until(() => a.messages.length == 2 && c.messages.length == 2, '回复');
    expect(c.referenced(c.messages.last.replyTo)?.text, '午餐吃什么');
    expect(c.authorOf(c.messages.last), '设备B');
    expect(a.canSeal(sent), isFalse);
    expect(() => a.enqueueBurnText('仅私聊'), throwsA(isA<LanException>()));
    await a.selectChat(privateKey);
    expect(a.draft, '不发到群里');
    expect(a.messages.single.text, '私聊内容');
    await a.selectChat(key);
    expect(a.draft, '群聊草稿');
    await a.favorite(a.messages.last);
    await a.shutdown();
    final folder = p.join(root.path, 'A', 'link');
    expect(File(p.join(folder, 'groups.json')).existsSync(), isFalse);
    expect(
      utf8.decode(
        await File(p.join(folder, 'groups.vault')).readAsBytes(),
        allowMalformed: true,
      ),
      isNot(contains('茶水间')),
    );
    a = await open('A');
    expect(a.currentGroup?.key, key);
    expect(a.draft, '群聊草稿');
    expect(a.messages.last.star, isTrue);
    expect(a.messages.first.group!.read, 2);
    expect(a.messages.last.group!.authorName, '设备B');
    expect(a.groups.single.name, '茶水间');
  });

  test('群主退出应用时成员可以互发，按接收人补发，消息与文件不重复', () async {
    await create();
    await b.selectChat(key);
    await c.selectChat(key);
    await a.shutdown();
    await _until(() => b.link.groups.onlineCount(b.currentGroup!) == 1, '群主离线');
    final file = await File(p.join(root.path, '附件.txt')).writeAsString('本机回环');
    await b.enqueueBatch('群主稍后收取', [file.path]);
    await _until(
      () =>
          c.messages.length == 2 &&
          b.messages.every((m) => m.group!.delivered == 1),
      '在线成员先收到',
    );
    expect(await File(c.messages.last.path!).readAsString(), '本机回环');
    await c.markVisible(c.messages.first);
    await _until(() => b.messages.first.group!.read == 1, '群主离线时直接已读');
    await b.shutdown();
    b = await open('B');
    expect(b.messages.every((m) => m.group!.delivered == 1), isTrue);
    expect(b.messages.first.group!.read, 1);
    await _until(
      () => b.link.groups.onlineCount(b.currentGroup!) == 1,
      '重启后直连',
    );
    await c.enqueueText('收到');
    await _until(() => b.messages.length == 3, '群主离线时双向互传');
    a = await open('A');
    await _until(
      () =>
          a.messages.length == 3 &&
          b.messages.every((m) => m.delivery == Delivery.sent),
      '群主补收',
    );
    expect(a.messages.map((e) => e.text), containsAll(['收到', '群主稍后收取']));
    expect(
      await File(a.messages.firstWhere((m) => m.path != null).path!)
          .readAsString(),
      '本机回环',
    );
    expect(c.messages, hasLength(3));
    expect(c.inbox.listSync().whereType<File>(), hasLength(1));
    expect(b.messages.first.group!.delivered, 2);
    expect(b.messages.first.group!.read, 1);
  });

  test('群主改名、移除、重新邀请和解散，不向新成员补发旧内容', () async {
    await create();
    await b.selectChat(key);
    await c.selectChat(key);
    await expectLater(
      b.editGroup(key, name: '越权'),
      throwsA(isA<LanException>()),
    );
    await a.editGroup(key, name: '周末');
    await _until(() => b.peer == '周末' && c.peer == '周末', '改名');
    final old = c.currentGroup!.me;
    await c.shutdown();
    await _until(() => a.link.groups.onlineCount(a.currentGroup!) == 1, '成员离线');
    await a.enqueueText('原成员可见');
    await _until(() => b.messages.length == 1, '在线成员已收到');
    await a.editGroup(key, remove: old);
    await _until(() => b.currentGroup!.members.length == 2, '移除成员');
    expect(a.messages.first.group!.recipients[old], MemberDelivery.left);
    await a.enqueueText('移除期间');
    await _until(() => b.messages.length == 2, '其余成员可互发');
    c = await open('C');
    await _until(() => c.groups.isEmpty, '离线期间被移除');
    await a.editGroup(key, invite: [c.link.peerKey!]);
    await _until(
      () =>
          c.groups.isNotEmpty &&
          c.link.groups.onlineCount(c.groups.single) == 2,
      '再次邀请',
    );
    expect(c.groups.single.me, isNot(old));
    await c.selectChat(key);
    await a.enqueueText('重新入群后');
    await _until(
      () => c.messages.isNotEmpty && b.messages.length == 3,
      '新成员可收信',
    );
    expect(c.messages.single.text, '重新入群后');
    await c.leaveGroup(key);
    await _until(
      () =>
          a.currentGroup!.members.length == 2 &&
          b.currentGroup!.members.length == 2,
      '退出同步',
    );
    expect(c.currentGroup, isNull);
    expect(c.link.paired, isTrue);
    await a.leaveGroup(key);
    await _until(() => b.groups.isEmpty, '解散同步');
    expect(a.groups, isEmpty);
    expect(b.link.paired, isTrue);
  });

  test('离线邀请跨重启生效，多个群聊与配对会话保持独立', () async {
    await b.shutdown();
    final room = await a.createGroup('第一个群', devices);
    final second = await a.createGroup('第二个群', devices);
    await a.enqueueText('只发给第二个群');
    await _until(() => c.unreadCount(second.key) == 1, '当前在线设备');
    await a.shutdown();
    b = await open('B');
    a = await open('A');
    await _until(
      () => b.groups.length == 2 && b.unreadCount(second.key) == 1,
      '未上线成员接收离线邀请',
    );
    expect(b.unreadCount(room.key), 0);
    await b.selectChat(room.key);
    expect(b.messages, isEmpty);
    await b.enqueueText('发给第一个群');
    await _until(
      () => a.unreadCount(room.key) == 1 && c.unreadCount(room.key) == 1,
      '另一群聊收信',
    );
    expect(a.currentGroup?.key, second.key);
    expect(a.messages.single.text, '只发给第二个群');
    await b.selectChat(second.key);
    expect(b.messages.single.text, '只发给第二个群');
  });

  test('三方同时发言保持每名发送人的顺序，已读和本地删除按群隔离', () async {
    await create();
    await b.selectChat(key);
    await c.selectChat(key);
    final group = [a, b, c];
    await Future.wait([
      for (final app in group)
        () async {
          for (var i = 0; i < 7; i++) {
            await app.enqueueText('${app.name}-$i');
          }
        }(),
    ]);
    await _until(
      () => group.every(
        (app) =>
            app.messages.length == 21 &&
            app.messages.every((e) => e.delivery == Delivery.sent),
      ),
      '三方并发完成',
    );
    for (final app in group) {
      expect(app.messages.map((e) => e.id).toSet(), hasLength(21));
      expect(app.unreadCount(key), 14);
      for (final author in group) {
        final bySender = app.messages.where(
          (e) => e.group!.author == author.currentGroup!.me,
        );
        expect(bySender.map((e) => e.text), [
          for (var i = 0; i < 7; i++) '${author.name}-$i',
        ]);
      }
      await Future.wait(
        app.messages.where((e) => e.unread).map(app.markVisible),
      );
    }
    await _until(
      () => group.every((app) => app.messages.every((e) => e.readAt != null)),
      '每人完整回执',
    );
    final own = a.messages.firstWhere((e) => e.mine);
    await expectLater(
      () => a.delete(own, forBoth: true),
      throwsA(isA<LanException>()),
    );
    await a.delete(own);
    expect(a.messages, hasLength(20));
    expect(b.messages, hasLength(21));
    expect(c.messages, hasLength(21));
    expect(a.unreadCount(key), 0);
  });

  test('离线成员不会收到已取消或已删除的排队内容，重试只补给未送达者', () async {
    await create();
    await b.selectChat(key);
    await c.shutdown();
    await _until(() => a.link.groups.onlineCount(a.currentGroup!) == 1, '部分离线');
    await a.enqueueText('稍后重试');
    await a.enqueueText('只在在线时发送');
    await a.enqueueText('删除待发消息');
    await _until(
      () =>
          a.messages.every((e) => e.group!.delivered == 1) &&
          b.messages.length == 3,
      '一人已送达',
    );
    final first = a.messages.first;
    await a.cancel(first);
    await a.cancel(a.messages[1]);
    await a.delete(a.messages.last);
    expect(first.delivery, Delivery.cancelled);
    await a.retry(first);
    expect(first.group!.delivered, 1);
    c = await open('C');
    await c.selectChat(key);
    await _until(
      () => first.delivery == Delivery.sent && c.messages.isNotEmpty,
      '补发',
    );
    expect(c.messages.single.text, '稍后重试');
    expect(a.messages[1].delivery, Delivery.cancelled);
    expect(b.messages, hasLength(3));
  });

  test('群主不在线时成员主动退出，重启后不会自动重新入群', () async {
    await create();
    await b.selectChat(key);
    await c.selectChat(key);
    await a.shutdown();
    await b.leaveGroup(key);
    await b.shutdown();
    b = await open('B');
    expect(b.groups, isEmpty);
    await c.enqueueText('不用等我');
    a = await open('A');
    await _until(
      () =>
          a.currentGroup!.members.length == 2 &&
          c.currentGroup!.members.length == 2,
      '同步退群',
    );
    await _until(
      () =>
          a.messages.length == 1 && c.messages.single.delivery == Delivery.sent,
      '剩余成员送达',
    );
    expect(c.messages.single.group!.total, 1);
    expect(b.groups, isEmpty);
    expect(b.link.paired, isTrue);
  });

  for (final creatorUnlinks in [true, false]) {
    test('在线解除配对同步移除成员，保留其他配对与群关系，群主操作=$creatorUnlinks', () async {
      await create();
      final id = c.groups.single.me;
      if (creatorUnlinks) {
        await a.selectDevice(c.link.peerKey);
        await a.forget();
      } else {
        await c.forget();
      }
      await _until(
        () =>
            c.groups.isEmpty &&
            a.groups.single.member(id) == null &&
            b.groups.single.member(id) == null,
        '解除配对后名单同步',
      );
      expect(a.groups.single.members.length, 2);
      expect(b.link.pairedDevices, hasLength(1));
      expect(a.link.pairedDevices, hasLength(creatorUnlinks ? 1 : 2));
      // Forgetting a pairing is local. The roster update reaches both sides.
      expect(c.link.paired, creatorUnlinks);
    });
  }

  test('定期清空群消息、草稿和回执，保留加入资格', () async {
    await create();
    await b.selectChat(key);
    await a.enqueueText('清空前');
    await _until(() => b.messages.length == 1, '首条');
    b.draft = '待清空';
    await b.savePrefs();
    final now = DateTime.now();
    await b.setClearInterval(1, now: now);
    await _until(() => !b.link.groups.busy, '群同步已停');
    await b.shutdown();
    b = await open('B');
    await _until(() => !b.link.groups.busy && b.canHandOver, '可清空');
    expect(
      await b.checkRetention(now: now.add(const Duration(days: 2))),
      isTrue,
    );
    expect(b.currentGroup?.key, key);
    expect(b.draft, isEmpty);
    expect(b.messages, isEmpty);
    expect(await b.library.pendingReceipts(), isEmpty);
    expect(a.messages.single.text, '清空前');
    await a.enqueueText('清空后');
    await _until(() => b.messages.isNotEmpty, '清空后重连');
    expect(b.messages.single.text, '清空后');
  });

  test('大文件单端中断保留断点，另一端照常收完，重启后续传不重复', () async {
    await create();
    await b.selectChat(key);
    await c.selectChat(key);
    final file = File(p.join(root.path, '资料.bin'));
    final payload = Uint8List(12 * 1024 * 1024);
    for (var i = 0; i < payload.length; i += 239) {
      payload[i] = i % 251;
    }
    await file.writeAsBytes(payload);
    final partials = Directory(p.join(b.home.path, 'partial'));
    await a.enqueueFile(file.path);
    final elapsed = Stopwatch()..start();
    while (elapsed.elapsed < const Duration(seconds: 8)) {
      if (partials.existsSync() &&
          partials
              .listSync(recursive: true)
              .whereType<File>()
              .any((f) => f.lengthSync() > 0)) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }
    await b.pause();
    final held = partials
        .listSync(recursive: true)
        .whereType<File>()
        .single
        .lengthSync();
    expect(held, inExclusiveRange(0, payload.length));
    await _until(
      () => c.messages.isNotEmpty && a.messages.single.group!.delivered == 1,
      '其余成员收完文件',
    );
    expect(b.messages, isEmpty);
    await b.shutdown();
    b = await open('B');
    int? offset;
    b.addListener(() {
      if (b.incoming.isNotEmpty) offset ??= b.incoming.values.first.$1;
    });
    await _until(
      () =>
          a.messages.single.delivery == Delivery.sent && b.messages.isNotEmpty,
      '恢复传输',
    );
    expect(offset, held);
    final digest = sha256.convert(payload);
    for (final app in [b, c]) {
      expect(app.messages, hasLength(1));
      final path = app.messages.single.path!;
      expect(await File(path).length(), payload.length);
      expect(await sha256.bind(File(path).openRead()).first, digest);
      expect(app.inbox.listSync().whereType<File>(), hasLength(1));
    }
  });
}
