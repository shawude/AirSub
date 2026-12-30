import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:airsub/src/data/local_vault.dart';
import 'package:airsub/src/data/private_payload.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/controller.dart';
import 'package:airsub/src/network/lan_link.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/export.dart'
    show AEADParameters, AESEngine, GCMBlockCipher, KeyParameter;

class _KeyHost {
  Uint8List? _memory;
  int provisions = 0;

  Future<Uint8List> protect(Uint8List raw) async {
    provisions++;
    _memory = Uint8List.fromList(raw);
    return Uint8List(72)..last = 41;
  }

  Future<Uint8List> unprotect(Uint8List wrapper) async {
    if (_memory == null || wrapper.length != 72 || wrapper.last != 41) {
      throw StateError('Unavailable device key');
    }
    return Uint8List.fromList(_memory!);
  }

  Future<LocalVault> open(Directory dir) =>
      LocalVault.open(dir, wrap: protect, unwrap: unprotect);
}

void main() {
  late Directory root;
  late _KeyHost host;
  setUp(() async {
    host = _KeyHost();
    root = await Directory.systemTemp.createTemp('airsub-storage-');
  });
  tearDown(() async => root.delete(recursive: true));

  test('iOS 应用容器变化后可以恢复加密历史、附件和待发回执', () async {
    final home = Directory(p.join(root.path, 'first'));
    final vault = await host.open(home);
    final library = await Library.open(
      home,
      vault: vault,
      relativeAttachments: true,
    );
    final files = [
      p.join('inbox', '收到的照片.jpg'),
      p.join('outbox', 'id', 'test.txt'),
      p.join('burn', 'movie.sealed.mp4'),
    ];
    final entries = <Entry>[];
    for (final relative in files) {
      final file = File(p.join(home.path, relative));
      await file.create(recursive: true);
      await file.writeAsString('payload');
      entries.add(
        Entry(
          id: newId(),
          mine: false,
          date: DateTime.now(),
          fileName: p.basename(relative),
          path: file.path,
        ),
      );
    }
    await library.saveBatch(entries);
    await library.save(entries[1]);
    await library.changeWithReceipt(
      entries.first,
      Receipt(entries.first.id, 'peer', 'read', DateTime.now()),
    );
    await expectLater(
      library.save(
        Entry(
          id: newId(),
          mine: true,
          date: DateTime.now(),
          path: p.join(root.path, 'outside.txt'),
        ),
      ),
      throwsFormatException,
    );
    await expectLater(
      library.save(
        Entry(
          id: newId(),
          mine: true,
          date: DateTime.now(),
          path: p.join(home.path, 'link', 'data'),
        ),
      ),
      throwsFormatException,
    );
    await library.close();
    vault.dispose();
    final next = await home.rename(p.join(root.path, 'second'));
    final nextVault = await host.open(next);
    final restored = await Library.open(
      next,
      vault: nextVault,
      relativeAttachments: true,
    );
    final paths = (await restored.read()).map((m) => m.path!);
    expect(paths, unorderedEquals(files.map((f) => p.join(next.path, f))));
    for (final path in paths) {
      expect(await File(path).readAsString(), 'payload');
    }
    expect((await restored.pendingReceipts()).single.id, entries.first.id);
    await restored.close();
    nextVault.dispose();
  });

  test('同一存储版本的两种 AES-GCM 实现可双向读写', () async {
    final vault = await host.open(root);
    final sample = utf8.encode('AirSub storage compatibility test');
    final aad = utf8.encode('dev.airsub.storage/1/history.record');
    final raw = host._memory!;
    final otherIv = Uint8List.fromList(List.generate(12, (i) => i + 1));
    final previous = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(KeyParameter(raw), 128, otherIv, aad));
    final old = Uint8List.fromList([
      1,
      ...otherIv,
      ...previous.process(sample),
    ]);
    expect(vault.unseal(old, 'history.record'), orderedEquals(sample));
    final current = vault.seal(sample, 'history.record');
    final read = GCMBlockCipher(AESEngine())
      ..init(
        false,
        AEADParameters(KeyParameter(raw), 128, current.sublist(1, 13), aad),
      );
    expect(read.process(current.sublist(13)), orderedEquals(sample));
    vault.dispose();
  });
  test('首次解封时原生通道交回只读字节也能直接启动并安全释放', () async {
    final vault = await LocalVault.open(
      root,
      wrap: host.protect,
      unwrap: (bytes) async =>
          (await host.unprotect(bytes)).asUnmodifiableView(),
    );
    final checked = vault.sealJson('cold start', 'history.record');
    expect(vault.readJson(checked, 'history.record'), 'cold start');
    vault.dispose();
  });

  test('首次托管前先确认系统能解开，重启后同一安装可解锁', () async {
    final vault = await host.open(root);
    final data = <String, Object>{'value': '普通消息 · 资料集', 'n': 123};
    final sealed = vault.sealJson(data, 'history');
    final again = vault.sealJson(data, 'history');
    expect(sealed, isNot(orderedEquals(again)));
    expect(utf8.decode(sealed, allowMalformed: true), isNot(contains('普通消息')));
    expect(vault.readJson(sealed, 'history'), data);
    vault.dispose();
    expect(
      () => vault.readJson(sealed, 'history'),
      throwsA(isA<VaultUnavailable>()),
    );
    final next = await host.open(root);
    expect(host.provisions, 1);
    expect(next.readJson(sealed, 'history'), data);
    expect(await File(p.join(root.path, LocalVault.keyName)).length(), 72);
    next.dispose();
  });
  test('损坏、错用途、错设备的记录都不能加载', () async {
    final vault = await host.open(root);
    final other = await _KeyHost().open(Directory(p.join(root.path, 'other')));
    final plain = Uint8List.fromList(List.generate(65537, (i) => i % 251));
    final sealed = vault.seal(plain, 'record');
    expect(vault.unseal(sealed, 'record'), orderedEquals(plain));
    expect(
      () => vault.unseal(sealed, 'pairing'),
      throwsA(isA<VaultUnavailable>()),
    );
    expect(
      () => other.unseal(sealed, 'record'),
      throwsA(isA<VaultUnavailable>()),
    );
    final changed = Uint8List.fromList(sealed)..last = sealed.last ^ 1;
    expect(
      () => vault.unseal(changed, 'record'),
      throwsA(isA<VaultUnavailable>()),
    );
    expect(
      () => vault.unseal(sealed.sublist(0, 20), 'record'),
      throwsA(isA<VaultUnavailable>()),
    );
    vault.dispose();
    other.dispose();
  });
  test('系统拒绝解锁、密钥缺失或封装损坏时不覆盖任何已有数据', () async {
    (await host.open(root)).dispose();
    final file = File(p.join(root.path, LocalVault.keyName));
    final history = File(p.join(root.path, LocalVault.databaseName));
    await history.writeAsString('placeholder');
    final saved = await file.readAsBytes();
    final foreign = _KeyHost();
    await expectLater(foreign.open(root), throwsA(isA<VaultUnavailable>()));
    expect(await file.readAsBytes(), orderedEquals(saved));
    await file.writeAsBytes([2, 3]);
    await expectLater(host.open(root), throwsA(isA<VaultUnavailable>()));
    expect(await file.length(), 2);
    await file.delete();
    await expectLater(host.open(root), throwsA(isA<VaultUnavailable>()));
    expect(await file.exists(), isFalse);
    expect(await history.readAsString(), 'placeholder');
    expect(host.provisions, 1);
    expect(foreign.provisions, 0);
  });
  test('首次系统封装与解封不一致时停止，不写错误的设备密钥', () async {
    await expectLater(
      LocalVault.open(
        root,
        wrap: host.protect,
        unwrap: (_) async => Uint8List(32),
      ),
      throwsA(isA<VaultUnavailable>()),
    );
    expect(await File(p.join(root.path, LocalVault.keyName)).exists(), isFalse);
  });
  test('加密库往返：昵称、草稿、文件名、正文和回执均不以明文写入', () async {
    final vault = await host.open(root);
    final library = await Library.open(root, vault: vault);
    const markers = [
      'personal-name-87',
      'unsent-draft-31',
      'delivered-text-13',
      'sensitive-file.png',
      'pending-event-23',
    ];
    final entry = Entry(
      id: newId(),
      mine: false,
      date: DateTime(2026),
      text: markers[2],
    );
    await library.writePrefs({'nickname': markers[0], 'draft': markers[1]});
    await library.changeWithReceipt(
      entry,
      Receipt(entry.id, markers[4], 'read', DateTime(2026)),
    );
    await library.save(
      Entry(
        id: newId(),
        mine: true,
        date: DateTime(2026, 2),
        fileName: markers[3],
        path: 'private-source',
      ),
    );
    await library.close();
    final f = File(p.join(root.path, LocalVault.databaseName));
    final raw = await f.readAsString();
    for (final marker in [
      ...markers,
      entry.id,
      'private-source',
      'receipt_outbox',
    ]) {
      expect(raw, isNot(contains(marker)));
    }
    final next = await Library.open(root, vault: vault);
    expect((await next.read()).first.text, markers[2]);
    expect((await next.read()).last.fileName, markers[3]);
    expect((await next.pendingReceipts()).single.peer, markers[4]);
    expect((await next.prefs())['draft'], markers[1]);
    await next.close();
    await expectLater(Library.open(root), throwsA(isA<VaultUnavailable>()));
    vault.dispose();
  });

  for (final reset in [false, true]) {
    test('旧版只在首次加密时按指定时间清理，后续启动不重复，重置=$reset', () async {
      final original = await Library.open(root);
      final before = DateTime(2026, 1), after = DateTime(2026, 3);
      final old = Entry(
        id: newId(),
        mine: true,
        date: before,
        text: 'old-trial-row',
        star: true,
      );
      final keep = Entry(
        id: newId(),
        mine: true,
        date: after,
        text: 'new-row',
        star: true,
      );
      await original.writePrefs({
        'nickname': 'test-nick',
        'avatar': 'avatar-data',
        'draft': 'early-draft',
        'drafts': {'peer': 'early-draft'},
        'activePeer': 'peer',
        'liquid': true,
      });
      await original.changeWithReceipt(
        old,
        Receipt(old.id, 'peer', 'read', before),
      );
      await original.save(keep);
      await original.close();
      final vault = await host.open(root);
      final migrated = await Library.open(
        root,
        vault: vault,
        discardLegacyThrough: reset ? DateTime(2026, 2) : null,
      );
      final rows = await migrated.read();
      expect(rows.length, reset ? 1 : 2);
      expect(rows.last.text, keep.text);
      expect((await migrated.pendingReceipts()).length, reset ? 0 : 1);
      final settings = await migrated.prefs();
      expect(settings['nickname'], 'test-nick');
      expect(settings['avatar'], 'avatar-data');
      expect(settings['activePeer'], 'peer');
      expect(settings['liquid'], isTrue);
      expect(settings.containsKey('drafts'), !reset);
      expect(await File(p.join(root.path, 'history.db')).exists(), isFalse);
      await migrated.close();
      final again = await Library.open(
        root,
        vault: vault,
        discardLegacyThrough: DateTime(2030),
      );
      expect((await again.read()).length, reset ? 1 : 2);
      await again.close();
      vault.dispose();
    });
  }

  test('连续改草稿不会重复写入头像，也不会在恢复默认头像后读到旧照片', () async {
    final vault = await host.open(root);
    var lib = await Library.open(root, vault: vault);
    final large = base64Encode(Uint8List(80 * 1024)..last = 79);
    final prefs = <String, Object?>{
      'nickname': '小屋',
      'avatar': large,
      'draft': 'a',
    };
    await lib.writePrefs(prefs);
    await lib.close();
    final file = File(p.join(root.path, LocalVault.databaseName));
    final original = await file.length();
    lib = await Library.open(root, vault: vault);
    for (int i = 0; i < 12; i++) {
      await lib.writePrefs({...prefs, 'draft': 'note-$i'});
    }
    await lib.close();
    final delta = await file.length() - original;
    expect(delta, lessThan(12 * 1024));
    lib = await Library.open(root, vault: vault);
    expect((await lib.prefs())['avatar'], large);
    expect((await lib.prefs())['draft'], 'note-11');
    await lib.writePrefs({'nickname': '小屋'});
    expect((await lib.prefs()).containsKey('avatar'), isFalse);
    await lib.close();
    vault.dispose();
  });
  test('数据库解锁错误和意外明文不允许自动重置', () async {
    final vault = await host.open(root);
    final library = await Library.open(root, vault: vault);
    await library.writePrefs({'profile': 'temporary data'});
    await library.close();
    final data = File(p.join(root.path, LocalVault.databaseName));
    final saved = await data.readAsBytes();
    final other = await _KeyHost().open(Directory(p.join(root.path, 'other')));
    await expectLater(Library.open(root, vault: other), throwsA(anything));
    expect(await data.readAsBytes(), orderedEquals(saved));
    await data.writeAsString(
      '{"plain":"not an encrypted record"}\n',
      mode: FileMode.append,
    );
    await expectLater(
      Library.open(root, vault: vault),
      throwsA(isA<VaultUnavailable>()),
    );
    expect(await data.length(), greaterThan(saved.length));
    vault.dispose();
    other.dispose();
  });
  test('升级配对和电脑身份不更换凭据，重启后两端可以自动恢复聊天', () async {
    final desktop = Directory(p.join(root.path, 'pc'));
    final phone = Directory(p.join(root.path, 'phone'));
    final peers = <LanLink>[];
    final messages = <String>[];
    Future<LanLink> open(
      Directory dir,
      bool server, {
      int port = 0,
      LocalVault? protection,
    }) async {
      final link = LanLink(
        desktop: server,
        home: dir,
        port: server ? port : 0,
        loopbackPeerPort: server ? null : port,
        loopbackOnly: true,
        vault: protection,
        inbox: Directory(p.join(dir.path, 'inbox')),
        name: server ? 'desk-public-label' : 'phone-public-label',
        onChanged: () {},
        onMessage: (m) async {
          messages.add(m.text!);
        },
        onProgress: (_, _, _) {},
      );
      peers.add(link);
      await link.start();
      return link;
    }

    Future<void> until(bool Function() ready) async {
      final clock = Stopwatch()..start();
      while (!ready()) {
        if (clock.elapsed.inSeconds > 8) fail('等待配对或重连超时');
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
    }

    try {
      final first = await open(desktop, true);
      final mobile = await open(phone, false, port: first.port);
      await mobile.connectQr(first.pairingQr!);
      await until(() => first.qrRequest);
      await first.confirm();
      await until(() => first.online && mobile.online);
      final original = first.peerKey!;
      await mobile.stop();
      await first.stop();
      // Older phones only stored the paired record. Creating their new
      // listener identity must leave the existing dialing credential intact.
      await File(p.join(phone.path, 'link', 'local.json')).delete();
      final pcKey = await host.open(desktop);
      final phoneKey = await _KeyHost().open(phone);
      for (int n = 0; n < 2; n++) {
        final pc = await open(desktop, true, protection: pcKey);
        final other = await open(
          phone,
          false,
          port: pc.port,
          protection: phoneKey,
        );
        await other.connect('127.0.0.1');
        await until(() => pc.online && other.online);
        expect(pc.peerKey, original);
        expect(other.peerKey, original);
        expect(pc.peerName, 'phone-public-label');
        await pc.sendText('text-$n', 'same identity $n');
        await other.stop();
        await pc.stop();
      }
      expect(messages, ['same identity 0', 'same identity 1']);
      for (final dir in [desktop, phone]) {
        final info = Directory(p.join(dir.path, 'link'));
        final files = info.listSync().whereType<File>();
        expect(
          files.map((f) => p.basename(f.path)),
          unorderedEquals(['local.vault', 'paired.vault']),
        );
        for (final file in files) {
          expect(file.path, endsWith('.vault'));
          final sealed = utf8.decode(
            await file.readAsBytes(),
            allowMalformed: true,
          );
          for (final marker in [
            'PRIVATE KEY',
            'phone-public-label',
            'desk-public-label',
            '127.0.0.1',
          ]) {
            expect(sealed, isNot(contains(marker)));
          }
        }
      }
      pcKey.dispose();
      phoneKey.dispose();
    } finally {
      for (final l in peers) {
        await l.stop();
      }
    }
  });
  test('阅后内容在任意分块边界都能解封，落盘中没有原文或文件头', () async {
    final key = await host.open(root);
    final codec = PrivatePayload(key, 'photo');
    final marker = utf8.encode('private-photo-attachment-content');
    for (final n in [
      31,
      PrivatePayload.block - 1,
      PrivatePayload.block,
      PrivatePayload.block + 1,
      2 * PrivatePayload.block + 37,
    ]) {
      final sample = Uint8List.fromList(
        List.generate(n, (i) => marker[i % marker.length]),
      );
      final target = File(p.join(root.path, 'payload-$n'));
      final writer = await target.open(mode: FileMode.write);
      final sink = PrivatePayloadSink(codec, writer, n);
      for (int pos = 0; pos < n; pos += 19127) {
        await sink.add(
          Uint8List.sublistView(sample, pos, (pos + 19127).clamp(0, n)),
        );
      }
      sink.clear();
      await writer.close();
      final out = await target.readAsBytes();
      expect(PrivatePayload.clearLength(out.length), n);
      expect(
        utf8.decode(out, allowMalformed: true),
        isNot(contains('private-photo-attach')),
      );
      expect(await codec.readBytes(target, maximum: n), orderedEquals(sample));
      await expectLater(
        PrivatePayload(key, 'another').readBytes(target, maximum: n),
        throwsA(isA<VaultUnavailable>()),
      );
    }
    key.dispose();
  });

  test('视频逐块加密和播放临时文件往返，不接受缺页、乱序或损坏的记录', () async {
    final key = await host.open(root);
    final media = PrivatePayload(key, 'clip');
    final clip = File(p.join(root.path, 'sample'));
    final box = File(p.join(root.path, 'box'));
    final clear = File(p.join(root.path, 'clear'));
    final n = PrivatePayload.block * 3 + 118;
    final input = Uint8List.fromList(List.generate(n, (i) => i % 251));
    await clip.writeAsBytes(input);
    await media.sealFile(clip, box);
    await media.playback(box, clear);
    expect(await clear.readAsBytes(), orderedEquals(input));
    final bytes = await box.readAsBytes();
    const span = PrivatePayload.block + LocalVault.overhead;
    for (final bad in [
      bytes.sublist(0, bytes.length - 1),
      [
        ...bytes.sublist(span, 2 * span),
        ...bytes.sublist(0, span),
        ...bytes.sublist(2 * span),
      ],
      Uint8List.fromList(bytes)..last = bytes.last ^ 1,
    ]) {
      await box.writeAsBytes(bad);
      await expectLater(
        media.readBytes(box, maximum: n),
        throwsA(isA<VaultUnavailable>()),
      );
    }
    key.dispose();
  });
  test('加密双端收发阅后文字图片和视频，隐藏、提前销毁和转换后不留下可读副本', () async {
    final peers = <TransferController>[];
    Future<TransferController> open(String label, int port) async {
      final home = Directory(p.join(root.path, label));
      final vault = await _KeyHost().open(home);
      final c = TransferController(
        desktop: port == 0,
        loopback: true,
        testPeerPort: port == 0 ? null : port,
        home: home,
        inbox: Directory(p.join(home.path, 'inbox')),
        vault: vault,
        library: await Library.open(home, vault: vault),
      );
      peers.add(c);
      await c.init();
      await c.start();
      return c;
    }

    Future<void> until(bool Function() ready) async {
      final timer = Stopwatch()..start();
      while (!ready()) {
        if (timer.elapsed.inSeconds > 12) fail('收发超时');
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
    }

    try {
      final a = await open('desktop', 0);
      final b = await open('phone', a.link.port);
      await b.link.connectQr(a.link.pairingQr!);
      await until(() => a.link.qrRequest);
      await a.link.confirm();
      await until(() => a.link.online && b.link.online);
      final photo = await File('assets/avatar.png')
          .copy(p.join(root.path, 'source.png'));
      final movie = await File(p.join(root.path, 'source.mp4')).writeAsBytes([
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
        ...Uint8List(259333),
      ]);
      const text = '临时预览不持久化-4352';
      a.setBurnMode(true, '');
      await a.enqueueBatch(text, [photo.path, movie.path]);
      await until(
        () =>
            b.messages.length == 3 && a.messages.last.delivery == Delivery.sent,
      );
      for (final c in peers) {
        final items = c.messages;
        expect(
          items.every((m) => m.ephemeral && PrivatePayload.encrypted(m.path!)),
          isTrue,
        );
        expect(
          await File(items.first.path!).readAsBytes(),
          isNot(orderedEquals(utf8.encode(text))),
        );
        expect(
          await File(items[1].path!).readAsBytes(),
          isNot(orderedEquals(await photo.readAsBytes())),
        );
        expect(
          await File(items.last.path!).readAsBytes(),
          isNot(orderedEquals(await movie.readAsBytes())),
        );
        expect(items.last.size, await movie.length());
        expect(items[1].size, await photo.length());
      }
      expect(utf8.decode((await a.previewOwn(a.messages.first))!), text);
      expect(
        await a.previewOwn(a.messages[1]),
        orderedEquals(await photo.readAsBytes()),
      );
      final localMovie = a.messages.last;
      final temp = File((await a.openVideo(localMovie))!);
      expect(
        await temp.readAsBytes(),
        orderedEquals(await movie.readAsBytes()),
      );
      expect(localMovie.readAt, isNull);
      await a.closeVideo(localMovie);
      expect(await temp.exists(), isFalse);
      expect(await File(localMovie.path!).exists(), isTrue);
      final clip = b.messages.last;
      final play = File((await b.openVideo(clip))!);
      expect(
        await play.readAsBytes(),
        orderedEquals(await movie.readAsBytes()),
      );
      await b.destroy(clip);
      expect(await play.exists(), isFalse);
      await until(() => a.messages.length == 2);
      expect(utf8.decode((await b.openOnce(b.messages.first))!), text);
      expect(
        await b.openOnce(b.messages.last),
        orderedEquals(await photo.readAsBytes()),
      );
      for (final m in b.messages.toList()) {
        await b.destroy(m);
      }
      await until(() => a.messages.isEmpty);
      a.setBurnMode(false, '');
      await a.enqueueText('ordinary-before-sealing');
      await until(() => a.messages.first.delivery == Delivery.sent);
      await a.seal(a.messages.first, 12);
      await until(() => b.messages.first.ephemeral);
      expect(b.messages.first.text, isNull);
      expect(
        utf8.decode((await b.openOnce(b.messages.first))!),
        'ordinary-before-sealing',
      );
      await b.destroy(b.messages.first);
      await until(() => a.messages.isEmpty);
      expect(await photo.exists() && await movie.exists(), isTrue);
    } finally {
      for (final c in peers.reversed) {
        await c.shutdown();
      }
    }
  }, timeout: const Timeout(Duration(seconds: 45)));
}
