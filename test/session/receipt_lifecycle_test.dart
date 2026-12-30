import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// No fake network or storage: both controllers use localhost-only TLS and
/// separate temporary Sembast databases. Only the visibility cue comes from
/// this harness in place of the UI.
Future<void> _until(FutureOr<bool> Function() ready, String operation) async {
  final clock = Stopwatch()..start();
  while (!await ready()) {
    if (clock.elapsed > const Duration(seconds: 10)) fail('等待超时：$operation');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<void> _profile(
  TransferController client,
  String nickname,
  Uint8List? png,
) => client.configure(
  deviceName: nickname,
  avatarBytes: png,
  picture: client.art,
  useCtrl: client.ctrlEnter,
  notify: false,
  useFloating: client.floating,
  useBlur: client.blur,
  useGlass: client.liquid,
  useTilt: client.tilt,
);

void main() {
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  late Directory root;
  late TransferController pc, phone;
  final live = <TransferController>{};

  Future<TransferController> create(
    bool host,
    int port, {
    bool start = true,
  }) async {
    final folder = Directory(p.join(root.path, host ? 'pc' : 'phone'));
    final client = TransferController(
      desktop: host,
      home: folder,
      inbox: Directory(p.join(folder.path, 'received')),
      library: await Library.open(folder),
      loopback: true,
      testPort: host ? port : 0,
      testPeerPort: host ? null : port,
    );
    await client.init();
    live.add(client);
    if (start) await client.start();
    return client;
  }

  Future<void> close(TransferController client) async {
    if (live.remove(client)) {
      await client.shutdown();
      client.dispose();
    }
  }

  Future<void> connected() =>
      _until(() => pc.link.online && phone.link.online, '双端在线');

  Future<void> drained(TransferController c) => _until(
    () async => (await c.library.pendingReceipts()).isEmpty,
    '回执已确认且从本地队列移除',
  );

  Future<void> delivered(
    TransferController sender,
    TransferController receiver,
  ) async {
    final sent = sender.messages.last;
    await _until(
      () =>
          sent.delivery == Delivery.sent &&
          receiver.messages.any((e) => e.id == sent.id),
      '消息送达',
    );
  }

  Future<void> erased() async {
    await _until(
      () => pc.messages.isEmpty && phone.messages.isEmpty,
      '两端不留消息占位',
    );
    for (final c in [pc, phone]) {
      await drained(c);
      await _until(() async => (await c.library.read()).isEmpty, '数据库移除记录');
      final dir = Directory(p.join(c.home.path, 'burn'));
      if (await dir.exists()) {
        await _until(() async => await dir.list().isEmpty, '私有目录无残留');
      }
    }
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('airsub-receipts-');
    pc = await create(true, 0);
    phone = await create(false, pc.link.port);
    await phone.link.connect('127.0.0.1');
    await _until(() => pc.link.code != null && phone.link.code != null, '配对码');
    expect(pc.link.code, phone.link.code);
    await pc.link.confirm();
    await phone.link.confirm();
    await connected();
    expect(pc.link.supportsReceipts && phone.link.supportsBurn, isTrue);
  });

  tearDown(() async {
    for (final client in live.toList().reversed) {
      await close(client);
    }
    await root.delete(recursive: true);
  });

  test('送达不等于已读，前台显式可见才触发一次回执', () async {
    await pc.enqueueText('显式可见');
    await delivered(pc, phone);
    final sent = pc.messages.single, got = phone.messages.single;
    expect(sent.status, '已送达');
    expect(got.date.isAtSameMomentAs(sent.date), isTrue);
    expect(got.unread, isTrue);
    expect(sent.readAt, isNull);
    phone.foreground = false;
    await phone.markVisible(got);
    await pc.markVisible(sent);
    expect(sent.readAt, isNull);
    expect(got.readAt, isNull);
    expect(await phone.library.pendingReceipts(), isEmpty);
    phone.foreground = true;
    await phone.markVisible(got);
    final first = got.readAt;
    await _until(() => sent.readAt != null, '已读状态到达发送端');
    await phone.markVisible(got);
    await drained(phone);
    expect(got.readAt, first);
    expect(sent.status, '已读');
    expect(got.unread, isFalse);
    expect(
      (await pc.library.read()).single.readAt!.millisecondsSinceEpoch,
      first!.millisecondsSinceEpoch,
    );
  });

  test('离线阅读排队写库，接收端退出重启后补发并清除回执', () async {
    await pc.enqueueText('离线可读');
    await delivered(pc, phone);
    final sent = pc.messages.single;
    await phone.pause();
    await _until(() => !pc.link.online, '断开手机');
    await phone.markVisible(phone.messages.single);
    expect(sent.readAt, isNull);
    final pending = (await phone.library.pendingReceipts()).single;
    expect(pending.id, sent.id);
    expect(pending.type, 'read');
    await close(phone);
    phone = await create(false, pc.link.port);
    await connected();
    await _until(() => sent.readAt != null, '离线阅读补发');
    await drained(phone);
    expect(
      sent.readAt!.millisecondsSinceEpoch,
      pending.at.millisecondsSinceEpoch,
    );
    expect(phone.messages.single.unread, isFalse);
    expect(pc.messages, hasLength(1));
  });

  test('文字和图片从首次打开起 5 秒自动销毁，不可收藏或重复打开', () async {
    await pc.enqueueBurnText('五秒可见', seconds: 5);
    await delivered(pc, phone);
    await phone.enqueueBurnImage(png, seconds: 5);
    await delivered(phone, pc);
    final text = phone.messages.first, image = pc.messages.last;
    final textOut = pc.messages.first, imageOut = phone.messages.last;
    for (final c in [pc, phone]) {
      for (final m in c.messages) {
        expect(m.ephemeral, isTrue);
        expect(m.preview, '阅后即焚');
        expect(m.text, isNull);
        expect(m.fileName, isNull);
        await c.favorite(m);
        await c.markVisible(m);
        expect(m.star, isFalse);
        expect(m.readAt, isNull);
        expect(m.expiresAt, isNull);
        if (m.mine) expect(await c.openOnce(m), isNull);
      }
      expect(
        (await c.library.read()).every((m) => !m.star && m.text == null),
        isTrue,
      );
    }
    expect(text.imageOnly, isFalse);
    expect(image.imageOnly, isTrue);
    final files = [File(text.path!), File(image.path!)];
    expect(await files[0].exists(), isTrue);
    expect(await files[1].exists(), isTrue);
    expect(utf8.decode((await pc.previewOwn(textOut))!), '五秒可见');
    expect(await phone.previewOwn(imageOut), orderedEquals(png));
    expect(textOut.readAt, isNull);
    expect(imageOut.readAt, isNull);
    expect(await pc.inbox.exists(), isFalse);
    expect(await phone.inbox.exists(), isFalse);
    phone.foreground = false;
    expect(await phone.openOnce(text), isNull);
    expect(await files.first.exists(), isTrue);
    phone.foreground = true;
    final clock = Stopwatch()..start();
    final payloads = await Future.wait([
      phone.openOnce(text),
      pc.openOnce(image),
    ]);
    expect(utf8.decode(payloads.first!), '五秒可见');
    expect(payloads.last, orderedEquals(png));
    for (final file in files) {
      expect(await file.exists(), isFalse);
    }
    expect(await pc.openOnce(image), isNull);
    expect(await phone.openOnce(text), isNull);
    await _until(
      () => textOut.readAt != null && imageOut.readAt != null,
      '首次打开回执',
    );
    for (final e in [textOut, imageOut, text, image]) {
      expect(e.expiresAt!.difference(e.readAt!), const Duration(seconds: 5));
    }
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(pc.messages, hasLength(2));
    expect(phone.messages, hasLength(2));
    await erased();
    expect(clock.elapsedMilliseconds, greaterThanOrEqualTo(4900));
  });

  test('发出后立即取消或重复销毁，只清理一次，不会被迟到的发送结果写回', () async {
    var count = 0;
    pc.onRemoving = (e, _) => count++;
    for (var i = 0; i < 4; i++) {
      if (i.isEven) {
        await pc.enqueueBurnText('取消发送');
      } else {
        await pc.enqueueBurnImage(png);
      }
      final sent = pc.messages.single;
      await Future.wait([pc.cancel(sent), pc.destroy(sent), pc.delete(sent)]);
      await erased();
      expect(count, i + 1);
    }
    await pc.enqueueText('队列正常');
    await delivered(pc, phone);
    expect((await pc.library.read()).single.text, '队列正常');
    expect((await phone.library.read()).single.text, '队列正常');
  });

  test('收件人提前关闭阅后图文，立即同步删除且不留占位', () async {
    for (final isImage in [false, true]) {
      if (isImage) {
        await phone.enqueueBurnImage(png, seconds: 60);
      } else {
        await phone.enqueueBurnText('默认十秒');
      }
      await delivered(phone, pc);
      final m = pc.messages.single;
      expect(m.burnSeconds, isImage ? 60 : 10);
      expect(await pc.openOnce(m), isNotNull);
      final cutoff = m.expiresAt!;
      await pc.destroy(m);
      await pc.destroy(m);
      await erased();
      expect(DateTime.now().isBefore(cutoff), isTrue);
    }
  });

  test('离线打开并提前关闭，销毁回执覆盖打开回执，重启后同步到发送端', () async {
    await pc.enqueueBurnImage(png, seconds: 60);
    await delivered(pc, phone);
    final got = phone.messages.single;
    await phone.pause();
    await _until(() => !pc.link.online, '断开电脑');
    expect(await phone.openOnce(got), orderedEquals(png));
    expect((await phone.library.pendingReceipts()).single.type, 'opened');
    await phone.destroy(got);
    expect(phone.messages, isEmpty);
    expect((await phone.library.pendingReceipts()).single.type, 'burned');
    expect(pc.messages.single.readAt, isNull);
    await close(phone);
    phone = await create(false, pc.link.port);
    await connected();
    await erased();
  });

  test('历史记录过期后重启，已打开副本与孤立临时文件均清理', () async {
    await pc.enqueueBurnText('不应恢复', seconds: 5);
    await delivered(pc, phone);
    final file = File(phone.messages.single.path!);
    await close(phone);
    await _until(() => !pc.link.online, '退出接收端');
    // Model a process interrupted after persisting the open marker and
    // before the next timer tick without changing the machine clock.
    final history = await Library.open(phone.home);
    final stale = (await history.read()).single;
    stale.readAt = DateTime.now().subtract(const Duration(seconds: 15));
    await history.save(stale);
    await history.close();
    final orphan = await File(p.join(file.parent.path, 'orphan.part'))
        .writeAsString('private');
    final ordinary = await File(p.join(phone.home.path, 'keep.txt'))
        .writeAsString('public');
    phone = await create(false, pc.link.port, start: false);
    expect(phone.messages, isEmpty);
    expect(await file.exists(), isFalse);
    expect(await orphan.exists(), isFalse);
    expect(await ordinary.exists(), isTrue);
    expect((await phone.library.pendingReceipts()).single.type, 'burned');
    await phone.start();
    await connected();
    await erased();
  });

  test('发送端在接到打开回执后离线过期，重启时直接清理过期记录', () async {
    await phone.enqueueBurnText('只能看到一次', seconds: 5);
    await delivered(phone, pc);
    final received = pc.messages.single;
    final attempts = await Future.wait([
      pc.openOnce(received),
      pc.openOnce(received),
    ]);
    expect(attempts.whereType<Uint8List>(), hasLength(1));
    await _until(() => phone.messages.single.readAt != null, '发送端记录首次打开时间');
    await drained(pc);
    await close(phone);
    await _until(() => !pc.link.online, '手机退出后电脑离线');
    final history = await Library.open(phone.home);
    final stale = (await history.read()).single;
    expect(stale.mine, isTrue);
    expect(stale.path, isNotNull);
    stale.readAt = DateTime.now().subtract(const Duration(seconds: 10));
    await history.save(stale);
    await history.close();
    phone = await create(false, pc.link.port, start: false);
    expect(phone.messages, isEmpty);
    expect(await phone.library.read(), isEmpty);
    expect(await phone.library.pendingReceipts(), isEmpty);
    await pc.destroy(received);
    await phone.start();
    await connected();
    await erased();
  });

  test('自定义秒数支持 5 和 60 及区间整数，越界不创建消息', () async {
    for (final seconds in [-1, 0, 4, 61, 10000]) {
      await expectLater(
        pc.enqueueBurnText('无效', seconds: seconds),
        throwsFormatException,
      );
      await expectLater(
        phone.enqueueBurnImage(png, seconds: seconds),
        throwsFormatException,
      );
    }
    expect(phone.messages, isEmpty);
    expect(pc.messages, isEmpty);
    for (final seconds in [5, 6, 29, 59, 60]) {
      await pc.enqueueBurnText('自定义', seconds: seconds);
      await delivered(pc, phone);
      expect(phone.messages.single.burnSeconds, seconds);
      await phone.destroy(phone.messages.single);
      await erased();
    }
  });

  test('自定义昵称、头像和时长设置可恢复，清空后同步默认值', () async {
    final defaultName = phone.deviceName;
    expect(phone.burnDuration, 10);
    phone.burnDuration = 27;
    await _profile(phone, '  随身手机  ', png);
    await _until(() => pc.peerAvatar != null && pc.peer == '随身手机', '同步昵称和头像');
    expect(pc.peerAvatar, orderedEquals(png));
    await close(phone);
    await _until(() => !pc.link.online, '退出手机');
    phone = await create(false, pc.link.port);
    await connected();
    expect(phone.avatar, orderedEquals(png));
    expect(phone.nickname, '随身手机');
    expect(phone.burnDuration, 27);
    expect(pc.peer, '随身手机');
    expect(pc.peerAvatar, orderedEquals(png));
    await _profile(phone, '   ', null);
    await _until(
      () => pc.peerAvatar == null && pc.peer == defaultName,
      '恢复对端默认头像与昵称',
    );
    await close(phone);
    await _until(() => !pc.link.online, '退出手机');
    phone = await create(false, pc.link.port);
    await connected();
    expect(phone.name, defaultName);
    expect(phone.nickname, isEmpty);
    expect(phone.avatar, isNull);
    expect(pc.peerAvatar, isNull);
    expect(pc.peer, defaultName);
  });
}
