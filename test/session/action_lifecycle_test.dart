import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/network/lan_link.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Future<void> eventually(
  FutureOr<bool> Function() condition,
  String label,
) async {
  final clock = Stopwatch()..start();
  while (!await condition()) {
    if (clock.elapsed > const Duration(seconds: 12)) fail(label);
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

void main() {
  late Directory root;
  late TransferController pc, a;
  final clients = <TransferController>{};
  Future<TransferController> open(
    String name, {
    bool desktop = false,
    int? port,
  }) async {
    final folder = Directory(p.join(root.path, name));
    final c = TransferController(
      home: folder,
      desktop: desktop,
      inbox: Directory(p.join(folder.path, 'inbox')),
      library: await Library.open(folder),
      loopback: true,
      testPort: desktop ? port : null,
      testPeerPort: desktop ? null : (port ?? pc.link.port),
    );
    await c.init();
    clients.add(c);
    await c.start();
    c.link.rename(name);
    return c;
  }

  Future<void> close(TransferController c) async {
    if (clients.remove(c)) {
      await c.shutdown().timeout(const Duration(seconds: 12));
    }
  }

  Future<void> connect(TransferController mobile) async {
    await eventually(
      () =>
          pc.link.online &&
          mobile.link.online &&
          pc.chatKey == mobile.chatKey &&
          pc.chatKey != null,
      '未连接 ${pc.link.error} / ${mobile.link.error}',
    );
    expect(pc.link.supportsActions, isTrue);
    expect(pc.link.supportsBurnVideo, isTrue);
  }

  Future<void> pair(TransferController mobile) async {
    await mobile.link.connect('127.0.0.1');
    await eventually(
      () => pc.link.code != null && mobile.link.code != null,
      '等待配对',
    );
    expect(pc.link.code, mobile.link.code);
    await pc.link.confirm();
    await mobile.link.confirm();
    await connect(mobile);
  }

  Future<void> sent(TransferController from, TransferController to) async {
    final e = from.messages.last;
    await eventually(
      () => e.delivery == Delivery.sent && to.messages.any((m) => m.id == e.id),
      '消息未投递',
    );
  }

  Future<void> sync(TransferController c) async {
    await eventually(
      () async => (await c.library.pendingReceipts()).isEmpty,
      '等待操作回执',
    );
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('airsub-actions-');
    pc = await open('电脑', desktop: true);
    a = await open('手机甲');
    await pair(a);
  });
  tearDown(() async {
    for (final c in clients.toList().reversed) {
      await close(c);
    }
    await root.delete(recursive: true);
  });

  test('回复只传原消息 ID，普通消息转为阅后时旧回复、旧已读和收藏失效', () async {
    await pc.enqueueText('不应出现在引用副本');
    await sent(pc, a);
    final old = pc.messages.single;
    final received = a.messages.single;
    await a.markVisible(received);
    await sync(a);
    expect(old.readAt, isNotNull);
    await a.favorite(received);
    await pc.favorite(old);
    a.chooseReply(received);
    await a.enqueueText('引用回复');
    await sent(a, pc);
    expect(a.replyTo, isNull);
    expect(pc.messages.last.replyTo, old.id);
    expect(pc.messages.last.toMap().toString(), isNot(contains('不应出现在引用副本')));
    expect(a.canSeal(received), isFalse);
    expect(() => a.seal(received, 10), throwsA(isA<LanException>()));
    await pc.seal(old, 8);
    await sync(pc);
    for (final client in [pc, a]) {
      final message = client.messages.first;
      expect(message.ephemeral, isTrue);
      expect(message.star, isFalse);
      expect(message.readAt, isNull);
      expect(message.burnSeconds, 8);
      expect(client.referenced(client.messages.last.replyTo)?.preview, '阅后即焚');
      expect((await client.library.read()).first.text, isNull);
    }
    expect(utf8.decode((await pc.previewOwn(pc.messages.first))!), '不应出现在引用副本');
    expect(pc.messages.first.readAt, isNull);
    expect(utf8.decode((await a.openOnce(a.messages.first))!), '不应出现在引用副本');
    await sync(a);
    expect(pc.messages.first.readAt, isNotNull);
    await a.destroy(a.messages.first);
    await sync(a);
    for (final client in [pc, a]) {
      expect(client.messages.single.text, '引用回复');
      expect(client.referenced(old.id), isNull);
      expect((await client.library.read()).single.replyTo, old.id);
    }
  });

  test('区分本机删除和双端删除，离线双删重启后补发', () async {
    await a.enqueueText('本机删除');
    await sent(a, pc);
    await pc.delete(pc.messages.first);
    expect(pc.messages, isEmpty);
    expect(a.messages.single.text, '本机删除');
    await pc.enqueueText('离线双端删除');
    await sent(pc, a);
    await a.pause();
    await eventually(() => !pc.link.online, '等待手机离线');
    await a.delete(a.messages.last, forBoth: true);
    expect((await a.library.pendingReceipts()).single.type, 'deleted');
    await close(a);
    a = await open('手机甲');
    await connect(a);
    await sync(a);
    expect(pc.messages, isEmpty);
    expect(a.messages.single.text, '本机删除');
    await a.enqueueText('在线双端删除');
    await sent(a, pc);
    await a.delete(a.messages.last, forBoth: true);
    await sync(a);
    expect(pc.messages, isEmpty);
    expect((await pc.library.read()), isEmpty);
  });

  test('同批三张照片起折叠，跨端、重启和单张删除保持分组，普通文件和阅后除外', () async {
    final originals = <String>[];
    for (int i = 0; i < 6; i++) {
      originals.add(
        (await File('assets/avatar.png').copy(p.join(root.path, '图 $i.PNG')))
            .path,
      );
    }
    final file = await File(p.join(root.path, '资料.7z')).writeAsString('file');
    await pc.enqueueBatch('说明', [
      originals.first,
      file.path,
      ...originals.skip(1).take(2),
    ]);
    await sent(pc, a);
    expect(a.messages, hasLength(5));
    expect(a.messages.first.photoGroup, isNull);
    expect(a.messages[2].photoGroup, isNull);
    final group = pc.messages[1].photoGroup!.id;
    for (final client in [pc, a]) {
      final photos = client.messages.where((e) => e.picture).toList();
      expect(photos.map((e) => e.photoGroup?.index), orderedEquals([0, 1, 2]));
      expect(
        photos.every(
          (e) => e.photoGroup!.id == group && e.photoGroup!.count == 3,
        ),
        isTrue,
      );
      final persisted = await client.library.read();
      expect(persisted[1].photoGroup?.id, group);
    }
    await pc.enqueueBatch('', originals.take(2).toList());
    await sent(pc, a);
    expect(a.messages.sublist(5).every((e) => e.photoGroup == null), isTrue);
    await pc.enqueueBatch('', originals, mergePhotos: false);
    await sent(pc, a);
    expect(a.messages.sublist(7).every((e) => e.photoGroup == null), isTrue);
    await pc.enqueueBatch('', originals);
    await sent(pc, a);
    final next = a.messages.last.photoGroup!;
    expect(next.id, isNot(group));
    expect(next.count, 6);
    await pc.delete(pc.messages.last, forBoth: true);
    await sync(pc);
    await eventually(
      () => a.messages.where((m) => m.photoGroup?.id == next.id).length == 5,
      '只删一张',
    );
    pc.setBurnMode(true, '');
    await pc.enqueueBatch('', originals.take(3).toList());
    await sent(pc, a);
    expect(
      a.messages.reversed
          .take(3)
          .every((e) => e.imageOnly && e.photoGroup == null),
      isTrue,
    );
  });

  test('对方主动取消后本机为已取消，重新连接不会自动重发', () async {
    final source = await File(p.join(root.path, 'cancel-large.bin'))
        .writeAsBytes(Uint8List(9 * 1024 * 1024));
    void decline() {
      if (a.incoming.isNotEmpty) a.link.cancel(a.incoming.keys.first);
    }

    a.addListener(decline);
    await pc.enqueueFile(source.path);
    await eventually(
      () => pc.messages.last.delivery == Delivery.cancelled,
      '接收端取消',
    );
    a.removeListener(decline);
    await a.pause();
    await a.start();
    await a.link.connect('127.0.0.1');
    await connect(a);
    await pc.enqueueText('取消后仍能发消息');
    await sent(pc, a);
    expect(a.messages, hasLength(1));
    expect(a.messages.single.text, '取消后仍能发消息');
    expect(pc.messages.first.delivery, Delivery.cancelled);
  });

  test('周期清理保留配对身份和对方记录，重连无需重新配对', () async {
    await pc.enqueueText('仅本机清理');
    await sent(pc, a);
    final key = pc.chatKey;
    final roster = pc.link.pairedDevices.map((d) => d.key).toList();
    await pc.setClearInterval(7);
    final end = pc.nextClearAt!;
    await eventually(
      () async => pc.messages.isEmpty || await pc.checkRetention(now: end),
      '到期未清理',
    );
    expect(pc.link.pairedDevices.map((d) => d.key), orderedEquals(roster));
    expect(pc.chatKey, key);
    expect(pc.messages, isEmpty);
    expect(a.messages.single.text, '仅本机清理');
    await close(a);
    a = await open('手机甲');
    await a.link.connect('127.0.0.1');
    await connect(a);
    await a.enqueueText('继续使用原配对');
    await sent(a, pc);
    expect(pc.messages.single.text, '继续使用原配对');
    expect(pc.chatKey, key);
  });

  test('重复退出只关闭一次，等待已提交的批次和输入草稿写入再释放数据库', () async {
    await pc.pause();
    final name = pc.chatKey;
    final sample = File(p.join(root.path, 'exit-sample.txt'))
      ..writeAsStringSync('own file');
    final send = pc.enqueueBatch('退出前发送', [sample.path]);
    pc.draft = '尚未发送的草稿';
    final stop = pc.shutdown();
    expect(identical(stop, pc.shutdown()), isTrue);
    await Future.wait([stop, send]);
    clients.remove(pc);
    final after = await Library.open(pc.home);
    final saved = await after.read();
    expect(saved, hasLength(2));
    expect(saved.every((m) => m.delivery == Delivery.queued), isTrue);
    final prefs = await after.prefs();
    expect((prefs['drafts'] as Map)[name], '尚未发送的草稿');
    await after.close();
    expect(await sample.readAsString(), 'own file');
  });

  test('批量先检查文件，失败不发出半批，重试按顺序入库且保留原件', () async {
    final first = await File(p.join(root.path, '第一份.txt')).writeAsString('one');
    final second = File(p.join(root.path, '第二份.txt'));
    for (final (from, to) in [(pc, a), (a, pc)]) {
      if (await second.exists()) await second.delete();
      final count = from.messages.length;
      await expectLater(
        from.enqueueBatch('说明', [first.path, second.path]),
        throwsA(isA<FormatException>()),
      );
      expect(from.messages, hasLength(count));
      expect(await from.library.read(), hasLength(count));
      expect(to.messages, hasLength(count));
      expect(await first.readAsString(), 'one');
      await second.writeAsString('two');
      await from.enqueueBatch('说明', [first.path, second.path]);
      await sent(from, to);
      final ordered = from.messages.skip(count).map((m) => m.id);
      expect(ordered, hasLength(3));
      expect(to.messages.skip(count).map((m) => m.id), orderedEquals(ordered));
      expect(
        (await from.library.read()).skip(count).map((m) => m.id),
        orderedEquals(ordered),
      );
      expect(to.messages[count].text, '说明');
      expect(await File(to.messages[count + 1].path!).readAsString(), 'one');
      expect(await File(to.messages[count + 2].path!).readAsString(), 'two');
      expect(await first.readAsString(), 'one');
      expect(await second.readAsString(), 'two');
    }
  });

  test('阅后整批校验不降级，错误回滚临时副本，图片和文字使用同一时长', () async {
    final img = await File('assets/avatar.png')
        .copy(p.join(root.path, 'sample.png'));
    final doc = await File(p.join(root.path, 'file.pdf'))
        .writeAsString('ordinary');
    pc.setBurnMode(true, '');
    await pc.setDuration(17);
    await expectLater(
      pc.enqueueBatch('整批不发', [img.path, doc.path]),
      throwsFormatException,
    );
    expect(pc.messages, isEmpty);
    expect(a.messages, isEmpty);
    expect(
      await Directory(p.join(pc.home.path, 'burn')).list().toList(),
      isEmpty,
    );
    expect(await img.exists(), isTrue);
    await pc.enqueueBatch('同时发送', [img.path]);
    await sent(pc, a);
    expect(a.messages, hasLength(2));
    expect(
      a.messages.every(
        (m) => m.ephemeral && m.burnSeconds == 17 && m.text == null,
      ),
      isTrue,
    );
    expect(a.messages.last.imageOnly, isTrue);
    expect(await img.exists(), isTrue);
  });

  test('连续发送阅后文字图片视频，自己预览不计时，禁止普通文件降级', () async {
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    final img = await File(p.join(root.path, 'source.png'))
        .writeAsBytes(base64Decode(png));
    final video = await File(p.join(root.path, 'source.mp4')).writeAsBytes(
      Uint8List.fromList([
        0,
        0,
        0,
        24,
        ...ascii.encode('ftypisom'),
        0,
        0,
        0,
        0,
        ...ascii.encode('isommp42'),
      ]),
    );
    final other = await File(p.join(root.path, 'not-a-media.txt'))
        .writeAsString('no');
    await pc.setDuration(6);
    pc.setBurnMode(true, '');
    await pc.enqueueText('第一条');
    await pc.enqueueText('第二条');
    await pc.enqueueFile(img.path);
    await pc.enqueueFile(video.path);
    await expectLater(
      pc.enqueueFile(other.path),
      throwsA(isA<FormatException>()),
    );
    await sent(pc, a);
    expect(a.messages, hasLength(4));
    for (final client in [pc, a]) {
      expect(
        client.messages.every(
          (e) => e.burnSeconds == 6 && e.text == null && e.fileName == null,
        ),
        isTrue,
      );
      expect(client.messages.last.videoOnly, isTrue);
      expect(client.messages[2].imageOnly, isTrue);
    }
    expect(utf8.decode((await pc.previewOwn(pc.messages.first))!), '第一条');
    expect(
      await pc.previewOwn(pc.messages[2]),
      orderedEquals(base64Decode(png)),
    );
    final senderCopy = File((await pc.openVideo(pc.messages.last))!);
    expect(await senderCopy.exists(), isTrue);
    expect(pc.messages.every((e) => e.readAt == null), isTrue);
    final incoming = a.messages.last;
    final receiverCopy = File((await a.openVideo(incoming))!);
    expect(
      await receiverCopy.readAsBytes(),
      orderedEquals(await video.readAsBytes()),
    );
    await sync(a);
    expect(pc.messages.last.readAt, isNotNull);
    await a.destroy(incoming);
    await sync(a);
    await eventually(
      () async => !await senderCopy.exists() && !await receiverCopy.exists(),
      '未销毁视频',
    );
    expect(pc.messages, hasLength(3));
    await pc.delete(pc.messages[2], forBoth: true);
    await sync(pc);
    expect(a.messages, hasLength(2));
    expect(await video.exists() && await img.exists(), isTrue);
    pc.setBurnMode(false, '');
    await pc.enqueueText('普通消息');
    await sent(pc, a);
    expect(a.messages.last.text, '普通消息');
  });

  test('两部手机轮流连接，切换中保留各自队列与草稿，重启后仍可切回', () async {
    final aKey = pc.chatKey!;
    final port = pc.link.port;
    await pc.enqueueText('发给甲');
    await sent(pc, a);
    pc.draft = '给甲的草稿';
    await pc.selectDevice(null);
    expect(pc.link.paired, isFalse);
    expect(pc.link.pairedDevices.single.key, aKey);
    expect(pc.messages, isEmpty);
    expect(pc.draft, isEmpty);
    await eventually(() => !a.link.online, '切换后旧手机断开');
    final b = await open('手机乙');
    await pair(b);
    final bKey = pc.chatKey!;
    expect(aKey, isNot(bKey));
    expect(pc.link.pairedDevices, hasLength(2));
    expect(pc.messages, isEmpty);
    pc.draft = '给乙的草稿';
    await b.enqueueText('乙发给电脑');
    await sent(b, pc);
    expect(pc.unreadCount(bKey), 1);
    await b.pause();
    await eventually(() => !pc.link.online, '等待乙离线');
    await pc.markVisible(pc.messages.first);
    await pc.enqueueText('乙的待发消息');
    expect(pc.messages.last.delivery, Delivery.queued);
    await pc.selectDevice(aKey);
    await connect(a);
    expect(pc.messages.single.text, '发给甲');
    expect(a.messages.single.text, '发给甲');
    expect(pc.draft, '给甲的草稿');
    expect((await pc.library.pendingReceipts()).single.peer, bKey);
    await pc.enqueueText('还是给甲');
    await sent(pc, a);
    await close(pc);
    await eventually(() => !a.link.online, '重启桌面端');
    pc = await open('电脑', desktop: true, port: port);
    await connect(a);
    expect(pc.link.pairedDevices, hasLength(2));
    expect(pc.messages.map((e) => e.text), ['发给甲', '还是给甲']);
    expect(pc.draft, '给甲的草稿');
    await pc.selectDevice(bKey);
    expect(pc.draft, '给乙的草稿');
    expect(pc.messages.map((e) => e.text), ['乙发给电脑', '乙的待发消息']);
    await b.start();
    await connect(b);
    await sent(pc, b);
    await sync(pc);
    expect(b.messages.first.readAt, isNotNull);
    expect(b.messages.last.text, '乙的待发消息');
    expect(a.messages.map((e) => e.text), ['发给甲', '还是给甲']);
    await pc.forget();
    expect(pc.link.pairedDevices.single.key, aKey);
    await pc.selectDevice(aKey);
    await connect(a);
    expect(pc.messages.map((e) => e.text), ['发给甲', '还是给甲']);
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('手机也可以切换两台电脑，同地址不同身份各自恢复', () async {
    final old = pc;
    final firstKey = a.chatKey!;
    final port = pc.link.port;
    await a.enqueueText('给第一台电脑');
    await sent(a, old);
    a.draft = '第一台电脑的草稿';
    await old.pause();
    await eventually(() => !a.link.online, '第一台电脑断开');
    await a.selectDevice(null);
    expect(a.link.pairedDevices, hasLength(1));
    pc = await open('笔记本', desktop: true, port: port);
    await pair(a);
    final secondKey = a.chatKey!;
    expect(secondKey, isNot(firstKey));
    expect(a.link.pairedDevices, hasLength(2));
    expect(a.messages, isEmpty);
    await a.enqueueText('给笔记本');
    await sent(a, pc);
    expect(pc.messages.single.text, '给笔记本');
    await a.selectDevice(firstKey);
    expect(a.draft, '第一台电脑的草稿');
    expect(a.messages.single.text, '给第一台电脑');
    expect(a.link.online, isFalse);
    await a.enqueueText('等待原电脑回来');
    await pc.pause();
    await eventually(() => !a.link.connecting, '完成断开');
    expect(pc.messages.single.text, '给笔记本');
    final second = pc;
    await close(old);
    pc = await open('电脑', desktop: true, port: port);
    await connect(a);
    await sent(a, pc);
    expect(pc.messages.map((m) => m.text), ['给第一台电脑', '等待原电脑回来']);
    await pc.pause();
    await second.start();
    await a.selectDevice(secondKey);
    await eventually(() => second.link.online && a.link.online, '手机切回第二台电脑');
    expect(a.messages.single.text, '给笔记本');
  }, timeout: const Timeout(Duration(seconds: 50)));

  test('转为阅后时保留原图文件，预览和取消预览不会影响对方', () async {
    final picture = await File(p.join(root.path, '来自相册.png'))
        .writeAsBytes(await File('assets/avatar.png').readAsBytes());
    await a.enqueueFile(picture.path);
    await sent(a, pc);
    final normalSource = File(a.messages.single.path!);
    final original = File(pc.messages.single.path!);
    await a.seal(a.messages.single, 6);
    await sync(a);
    expect(await normalSource.exists(), isFalse);
    expect(await original.exists(), isTrue);
    expect(await picture.exists(), isTrue);
    final privateCopy = File(a.messages.single.path!);
    expect(
      (await a.previewOwn(a.messages.single))!,
      orderedEquals(await original.readAsBytes()),
    );
    expect(a.messages.single.readAt, isNull);
    await a.delete(a.messages.single);
    expect(await privateCopy.exists(), isFalse);
    expect(pc.messages.single.ephemeral, isTrue);
    expect(await pc.openOnce(pc.messages.single), isNotNull);
    await pc.destroy(pc.messages.single);
    await sync(pc);
    expect(pc.messages, isEmpty);
    expect(await original.exists() && await picture.exists(), isTrue);
  });

  test('阅后模式的未发文字不落库，默认时长在重启后还原', () async {
    const secret = '不写到普通草稿';
    await a.setDuration(41);
    a.setBurnMode(true, secret);
    await a.savePrefs();
    expect((await a.library.prefs()).toString(), isNot(contains(secret)));
    await close(a);
    await eventually(() => !pc.link.online, '断开');
    a = await open('手机甲');
    await connect(a);
    expect(a.burnMode, isFalse);
    expect(a.burnDuration, 41);
    expect(a.draft, isEmpty);
  });

  test('批量收藏只更新普通消息，离线双删重启后只移除选区', () async {
    await pc.enqueueText('保留');
    await pc.enqueueText('选择甲');
    await pc.enqueueText('选择乙');
    await pc.enqueueBurnText('选择丙');
    await sent(pc, a);
    final subset = pc.messages.skip(1).toList();
    await pc.favoriteBatch(subset, true);
    expect(pc.messages.every((e) => !e.star), isTrue);
    await pc.favoriteBatch(subset.take(2).toList(), true);
    expect((await pc.library.read()).where((e) => e.star), hasLength(2));
    await a.pause();
    await eventually(() => !pc.link.online, '断开');
    final videoOrText = File(subset.last.path!);
    expect(await pc.deleteBatch(subset, forBoth: true), 3);
    expect(pc.messages.single.text, '保留');
    expect(await videoOrText.exists(), isFalse);
    expect(
      (await pc.library.pendingReceipts()).where((r) => r.type == 'deleted'),
      hasLength(3),
    );
    final port = pc.link.port;
    await close(pc);
    pc = await open('电脑', desktop: true, port: port);
    await a.start();
    await connect(a);
    await sync(pc);
    expect(a.messages.single.text, '保留');
    expect((await a.library.read()).single.text, '保留');
  });

  test('清空剪贴板不会移除普通附件、阅后文字或新到消息', () async {
    await a.enqueueText('普通文字');
    await a.enqueueBurnText('不进剪贴板');
    await a.enqueueFile('assets/avatar.png');
    await sent(a, pc);
    final old = pc.clipboardEntries;
    await a.enqueueText('确认时收到的消息');
    await sent(a, pc);
    expect(await pc.clearClipboard(old), 1);
    expect(pc.messages.length, 3);
    expect(pc.messages.first.ephemeral, isTrue);
    expect(pc.messages[1].picture, isTrue);
    expect(await File(pc.messages[1].path!).exists(), isTrue);
    expect(pc.clipboardEntries.single.text, '确认时收到的消息');
    expect(a.messages, hasLength(4));
  });
}
