import 'dart:io';
import 'dart:typed_data';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/local_vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root, home;
  late Uint8List material;
  late TransferController client;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('airsub-cleanup-');
    home = Directory(p.join(root.path, 'profile'));
  });
  Future<TransferController> open({
    bool desktop = false,
    Directory? downloads,
  }) async {
    final key = await LocalVault.open(
      home,
      wrap: (raw) async {
        material = Uint8List.fromList(raw);
        return Uint8List(48);
      },
      unwrap: (_) async => Uint8List.fromList(material),
    );
    final c = TransferController(
      desktop: desktop,
      home: home,
      inbox: downloads ?? Directory(p.join(home.path, 'inbox')),
      loopback: true,
      testPort: 0,
      vault: key,
      library: await Library.open(home, vault: key),
    );
    await c.init();
    return c;
  }

  tearDown(() async {
    await client.shutdown();
    await root.delete(recursive: true);
  });

  Future<File> sample(String name) async {
    final file = File(p.join(home.path, name));
    await file.parent.create(recursive: true);
    return file.writeAsString('test attachment');
  }

  test('安卓常驻需要显式选择，记住拒绝和后续开启，未配对时不请求常驻', () async {
    client = await open();
    expect(client.askedForBackground, isFalse);
    expect(client.keepConnected, isFalse);
    await client.chooseBackground(false);
    await client.shutdown();
    client = await open();
    expect(client.askedForBackground, isTrue);
    expect(client.keepConnected, isFalse);
    await client.chooseBackground(true);
    expect(client.canKeepSession, isFalse);
    await client.shutdown();
    client = await open();
    expect(client.keepConnected, isTrue);
    expect(client.canKeepSession, isFalse);
    await client.chooseBackground(false);
    expect(client.keepConnected, isFalse);
  });

  test('默认关闭，7、10、20 天和自定义周期保留到期日，关闭后不再自动清空', () async {
    client = await open();
    expect(client.clearEveryDays, 0);
    final start = DateTime.now();
    for (final n in [7, 10, 20, 31, 365]) {
      await client.setClearInterval(n, now: start);
      final date = client.nextClearAt;
      expect(date, LocalRetention.nextDate(start, n));
      await client.setClearInterval(
        n,
        now: start.add(const Duration(hours: 22)),
      );
      expect(client.nextClearAt, date);
    }
    await expectLater(client.setClearInterval(366), throwsFormatException);
    await expectLater(client.setClearInterval(-1), throwsFormatException);
    await client.setClearInterval(0);
    expect(client.nextClearAt, isNull);
    expect(
      await client.checkRetention(now: start.add(const Duration(days: 400))),
      isFalse,
    );
  });

  test('日志导出过程中暂缓定期清理，完成后清空本机日志并保留另存的 ZIP', () async {
    client = await open();
    await client.setClearInterval(7);
    final due = client.nextClearAt!;
    final log = client.systemLog;
    late File userCopy;
    final saved = await log.export((file, name) async {
      expect(await client.checkRetention(now: due), isFalse);
      userCopy = await file.copy(p.join(root.path, name));
      return true;
    });
    expect(saved, isTrue);
    expect(await client.checkRetention(now: due), isTrue);
    expect(await log.snapshot(), isEmpty);
    expect(await userCopy.length(), greaterThan(0));
  });

  test('到期一次清理所有会话、草稿、收藏、回执和私有附件，外部原件及个人设置保留', () async {
    client = await open();
    final file = await sample('inbox/demo.bin');
    final pending = await sample('outbox/temp/1.jpg');
    final partial = await sample('partial/peer/item.part');
    final secret = await sample('burn/sample.sealed.txt');
    final outside = File(p.join(root.path, 'external.txt'))
      ..writeAsStringSync('do not touch');
    final photo = await File('assets/avatar.png').readAsBytes();
    client.avatar = photo;
    client.nickname = '个人设备';
    client.appearance = Appearance.dark;
    client.draft = '待发文字';
    client.notificationPreview = true;
    final now = DateTime.now();
    await client.setClearInterval(7, now: now);
    final deadline = client.nextClearAt!;
    final m = Entry(
      id: newId(),
      mine: false,
      date: now,
      star: true,
      fileName: 'demo.bin',
      peerKey: 'A',
      path: file.path,
    );
    final other = Entry(
      id: newId(),
      mine: true,
      date: deadline.subtract(const Duration(minutes: 1)),
      text: '刚收到的另一条',
      peerKey: 'B',
    );
    client.messages.add(m);
    await client.library.saveBatch([m, other]);
    await client.library.changeWithReceipt(m, Receipt(m.id, 'A', 'read', now));
    expect(
      await client.checkRetention(
        now: deadline.subtract(const Duration(milliseconds: 1)),
      ),
      isFalse,
    );
    client.incoming['transfer'] = (1, 100);
    expect(await client.checkRetention(now: deadline), isFalse);
    expect(await file.exists(), isTrue);
    client.incoming.clear();
    final results = await Future.wait([
      client.checkRetention(now: deadline),
      client.checkRetention(now: deadline),
    ]);
    expect(results, everyElement(true));
    expect(client.messages, isEmpty);
    expect(await client.library.read(), isEmpty);
    expect(await client.library.pendingReceipts(), isEmpty);
    expect(client.draft, isEmpty);
    expect(client.nextClearAt, LocalRetention.nextDate(deadline, 7));
    for (final f in [file, pending, partial, secret]) {
      expect(await f.exists(), isFalse);
    }
    expect(await outside.readAsString(), 'do not touch');
    await client.shutdown();
    client = await open();
    expect(client.nickname, '个人设备');
    expect(client.avatar, orderedEquals(photo));
    expect(client.appearance, Appearance.dark);
    expect(client.notificationPreview, isTrue);
    expect(client.clearEveryDays, 7);
    expect(client.nextClearAt, LocalRetention.nextDate(deadline, 7));
    expect(client.messages, isEmpty);
    expect(await client.checkRetention(now: deadline), isFalse);
  });

  test('关机期间到期，下次打开先清空再启动网络，Windows 下载目录不被删除', () async {
    final dir = Directory(p.join(root.path, 'Downloads', 'AirSub'));
    await dir.create(recursive: true);
    final external = File(p.join(dir.path, 'manual.txt'))
      ..writeAsStringSync('keep');
    client = await open(desktop: true, downloads: dir);
    await client.library.save(
      Entry(
        id: newId(),
        mine: true,
        date: DateTime.now(),
        text: 'offline content',
        delivery: Delivery.queued,
      ),
    );
    await client.shutdown();
    final key = await LocalVault.open(
      home,
      wrap: (_) async => throw StateError('unexpected rekey'),
      unwrap: (_) async => Uint8List.fromList(material),
    );
    final storage = await Library.open(home, vault: key);
    await storage.writePrefs({
      'clearEveryDays': 10,
      'nextClearAt': DateTime.now()
          .subtract(const Duration(days: 2))
          .millisecondsSinceEpoch,
      'drafts': {'abc': 'unsaved'},
      'activePeer': 'abc',
      'nickname': 'Home',
    });
    await storage.close();
    key.dispose();
    client = await open(desktop: true, downloads: dir);
    expect(await client.library.read(), isEmpty);
    expect(client.draft, isEmpty);
    expect(client.nickname, 'Home');
    expect(client.nextClearAt!.isAfter(DateTime.now()), isTrue);
    expect(await external.readAsString(), 'keep');
  });
}
