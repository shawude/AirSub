import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:airsub/src/data/system_log.dart';
import 'package:archive/archive.dart' show CompressionType, ZipDecoder;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory home;
  late DateTime clock;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('airsub-log-check-');
    clock = DateTime.utc(2026, 12, 31, 23, 59, 56);
  });

  tearDown(() async {
    await home.delete(recursive: true);
  });

  Future<Map<String, String>> unpack(File file) async {
    final zip = ZipDecoder().decodeBytes(
      await file.readAsBytes(),
      verify: true,
      throwOnError: true,
    );
    expect(
      zip.map((f) => f.name),
      unorderedEquals(['manifest.json', 'events.log', 'report.log']),
    );
    expect(zip.every((f) => f.isFile && !f.isSymbolicLink), isTrue);
    expect(zip.findFile('events.log')!.compression, CompressionType.deflate);
    return {for (final f in zip) f.name: utf8.decode(f.content)};
  }

  test('诊断版本必须和安装包版本一致', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec.split('\n'), contains('version: ${SystemLog.version}'));
  });

  test('记录原生错误码，区分超时、拒绝、权限和地址不可达', () {
    for (final sample in {
      10060: LogCode.timeout,
      110: LogCode.timeout,
      60: LogCode.timeout,
      1225: LogCode.refused,
      10061: LogCode.refused,
      111: LogCode.refused,
      61: LogCode.refused,
      10013: LogCode.denied,
      13: LogCode.denied,
      1232: LogCode.unreachable,
      10065: LogCode.unreachable,
      113: LogCode.unreachable,
      65: LogCode.unreachable,
    }.entries) {
      final error = SocketException(
        'private',
        osError: OSError('private', sample.key),
      );
      expect(LogCode.classify(error), sample.value);
    }
    expect(LogCode.classify(TimeoutException('private')), LogCode.timeout);
    expect(
      LogCode.classify(const HandshakeException('private')),
      LogCode.handshake,
    );
  });

  test('界面、托盘、重启连续记录，导出忽略异常文本、损坏行和外加字段', () async {
    const secret = 'sensitive-id.txt 192.168.0.99 airsub://pair/secret';
    final first = SystemLog(home, clock: () => clock);
    await first.start();
    first.failure(
      LogEvent.qr,
      const SocketException(secret, osError: OSError(secret, 10060)),
      elapsedMs: 5002,
    );
    first.failure(LogEvent.save, const FileSystemException(secret, secret));
    await first.close();
    final store = Directory(p.join(home.path, 'diagnostics'));
    final file = (await store.list().toList()).single as File;
    expect(p.basename(file.path), 'events-2026-12-31.log');
    expect(await file.readAsString(), isNot(contains(secret)));
    await file.writeAsString(
      'broken\n${jsonEncode({'at': clock.toIso8601String(), 'level': 'info', 'event': 'receive', 'code': 'ok', 'extra': secret, 'process': secret, 'count': secret})}\n',
      mode: FileMode.append,
    );
    // An unknown field must never make it through a valid record either.
    final valid = LogEntry(
      clock,
      LogEvent.receive,
      LogLevel.info,
      LogCode.ok,
      false,
    ).toJson();
    await file.writeAsString(
      '${jsonEncode({...valid, 'extra': secret, 'elapsedMs': -5})}\n'
      '{"at":"incomplete',
      mode: FileMode.append,
    );
    await file.rename(p.setExtension(file.path, '.jsonl'));
    final tray = SystemLog(home, tray: true, clock: () => clock);
    await tray.start();
    expect(await file.exists(), isTrue);
    tray.record(LogEvent.listen);
    await tray.close();
    final ui = SystemLog(home, clock: () => clock);
    await ui.start();
    final records = await ui.snapshot();
    expect(ui.volatile, isFalse);
    expect(records.where((r) => r.tray).length, 3);
    expect(
      records.where((r) => r.event == LogEvent.receive).single.elapsedMs,
      isNull,
    );
    expect(records.firstWhere((r) => r.event == LogEvent.qr).native, 10060);
    late File scratch;
    final exported = await ui.export((report, name) async {
      scratch = report;
      expect(name, 'AirSub-log-20261231T235956Z.zip');
      expect(p.basename(report.path), name);
      final files = await unpack(report);
      for (final content in files.values) {
        expect(content, isNot(contains(secret)));
        expect(content, isNot(contains('broken')));
        expect(content, isNot(contains('incomplete')));
        expect(content, isNot(contains(home.path)));
        expect(content, endsWith('\n'));
      }
      final objects = const LineSplitter()
          .convert(files['events.log']!)
          .map(jsonDecode)
          .toList();
      final manifest = jsonDecode(files['manifest.json']!);
      expect(manifest['schema'], 'airsub.log.v1');
      expect(manifest['entries'], records.length);
      expect(manifest['app'], SystemLog.version);
      expect(manifest['platform'], Platform.operatingSystem);
      expect(manifest['source'], 'disk');
      expect(manifest['exportedAt'], clock.toIso8601String());
      expect(manifest['levels'], {'info': 7, 'warning': 0, 'error': 2});
      expect(objects, records.map((e) => e.toJson()).toList());
      expect(objects.firstWhere((r) => r['event'] == 'qr')['elapsedMs'], 5002);
      expect(
        files['report.log'],
        contains('[ERROR] [app] 扫码连接 · 超时 系统码=10060 耗时=5002 ms'),
      );
      expect(files['report.log'], contains('[INFO] [tray] 局域网监听 · 成功'));
      expect(await ui.export((_, _) async => true), isFalse);
      await expectLater(ui.clear(), throwsStateError);
      return true;
    });
    expect(exported, isTrue);
    expect(await scratch.exists(), isFalse);
    expect(await scratch.parent.exists(), isFalse);
    await ui.close();
  });

  test('取消、保存失败、上次导出中断均清除临时副本，普通附件不受影响', () async {
    final folder = await Directory(
      p.join(home.path, 'outbox', 'diagnostic-existing'),
    ).create(recursive: true);
    final legacy = await File(
      p.join(folder.path, 'AirSub-log-20261228T000000Z.txt'),
    ).writeAsString('test');
    final leftover = await File(
      p.join(folder.path, 'AirSub-log-20261228T000000Z.zip'),
    ).writeAsString('test');
    final ordinary = await File(p.join(folder.path, 'original.txt'))
        .writeAsString('keep');
    final log = SystemLog(home, clock: () => clock);
    await log.start();
    expect(await leftover.exists(), isFalse);
    expect(await legacy.exists(), isFalse);
    expect(await ordinary.readAsString(), 'keep');
    late File scratch;
    expect(
      await log.export((file, name) async {
        scratch = file;
        return false;
      }),
      isFalse,
    );
    expect(scratch.existsSync(), isFalse);
    await expectLater(
      log.export((file, name) async {
        scratch = file;
        throw const FileSystemException();
      }),
      throwsA(isA<FileSystemException>()),
    );
    expect(scratch.existsSync(), isFalse);
    expect(log.exporting, isFalse);
    expect(await ordinary.readAsString(), 'keep');
    await log.close();
  });

  test('轮换不超过每日上限，按 UTC 跨年淘汰，清空保留其他文件', () async {
    final log = SystemLog(home, clock: () => clock, dailyBytes: 1024);
    await log.start();
    for (int day = 0; day < 5; day++) {
      for (int i = 0; i < 30; i++) {
        log.record(LogEvent.pickMedia, count: i);
      }
      await log.flush();
      if (day < 4) clock = clock.add(const Duration(days: 1));
    }
    final folder = Directory(p.join(home.path, 'diagnostics'));
    final files = await folder.list().where((f) => f is File).toList();
    expect(files.length, 3);
    for (final file in files.cast<File>()) {
      expect(p.extension(file.path), '.log');
      expect(await file.length(), lessThanOrEqualTo(1024));
    }
    expect((await log.snapshot()).last.count, 29);
    expect((await log.snapshot()).first.time.day, 2);
    final unrelated = await File(p.join(folder.path, 'other.log'))
        .writeAsString('keep');
    log.record(LogEvent.manual);
    await log.clear();
    expect(await log.snapshot(), isEmpty);
    expect(await unrelated.readAsString(), 'keep');
    log.record(LogEvent.qr);
    expect((await log.snapshot()).single.event, LogEvent.qr);
    await log.close();
  });

  test('日志目录不可用时不中断应用，重复故障限频，时间恢复后再次提示', () async {
    await File(p.join(home.path, 'diagnostics')).writeAsString('occupied');
    final log = SystemLog(home, clock: () => clock);
    int notices = 0;
    log.onProblem = (_) => notices++;
    await log.start();
    for (int i = 0; i < 5; i++) {
      log.failure(
        LogEvent.send,
        StateError('untrusted'),
        throttle: true,
        prompt: true,
      );
    }
    expect(notices, 1);
    clock = clock.add(const Duration(seconds: 31));
    log.failure(
      LogEvent.send,
      StateError('untrusted'),
      throttle: true,
      prompt: true,
    );
    await log.flush();
    expect(notices, 2);
    expect(log.volatile, isTrue);
    expect((await log.snapshot()).length, 3);
    await log.export((file, _) async {
      final files = await unpack(file);
      final manifest = jsonDecode(files['manifest.json']!);
      expect(manifest['source'], 'memory');
      expect(manifest['entries'], 3);
      expect(files.values.join(), isNot(contains('untrusted')));
      return true;
    });
    await log.close();
  });

  test('高频写入优先保留异常，记录跳过数，退出前刷盘', () async {
    final log = SystemLog(home, clock: () => clock);
    await log.start();
    log.failure(LogEvent.receive, const FileSystemException());
    for (var i = 0; i < 300; i++) {
      log.record(LogEvent.send, count: i);
    }
    log.failure(LogEvent.manual, TimeoutException('private'));
    await log.close();
    final records = await SystemLog(home, clock: () => clock).snapshot();
    expect(records.last.event, LogEvent.stop);
    expect(records.where((r) => r.event == LogEvent.send).last.count, 299);
    expect(records.where((r) => r.event == LogEvent.overflow).single.count, 47);
    expect(
      records.where((r) => r.level == LogLevel.error).map((r) => r.event),
      [LogEvent.receive, LogEvent.manual],
    );
  });

  for (final memory in [false, true]) {
    test('快照、清空和后续写入保持调用顺序 memory=$memory', () async {
      final log = SystemLog(home, memoryOnly: memory, clock: () => clock);
      log.record(LogEvent.send);
      final before = log.snapshot();
      log.record(LogEvent.listen);
      final clear = log.clear();
      log.record(LogEvent.receive);
      expect((await before).single.event, LogEvent.send);
      await clear;
      expect((await log.snapshot()).single.event, LogEvent.receive);
      await log.clear();
      expect(await log.export((_, _) async => fail('空记录不能打开选择器')), isFalse);
      await log.close();
    });
  }

  test('多日大日志导出只包含请求时的全部记录，保存过程中仍可写入', () async {
    final first = clock;
    final log = SystemLog(home, clock: () => clock);
    await log.start();
    for (var i = 0; i < 800; i++) {
      clock = clock.add(const Duration(milliseconds: 10));
      log.record(LogEvent.receive, count: i);
      if (i % 200 == 199) await log.flush();
    }
    final pending = log.export((file, _) async {
      final files = await unpack(file);
      final manifest = jsonDecode(files['manifest.json']!);
      expect(manifest['entries'], 801);
      expect(manifest['firstAt'], first.toIso8601String());
      expect(manifest['lastAt'], clock.toIso8601String());
      final lines = const LineSplitter().convert(files['events.log']!);
      expect(lines, hasLength(801));
      expect(jsonDecode(lines.last)['count'], 799);
      expect(await file.length(), lessThan(files['events.log']!.length));
      return true;
    });
    log.record(LogEvent.send);
    expect(await pending, isTrue);
    expect((await log.snapshot()).last.event, LogEvent.send);
    await log.close();
  });

  test('写入 ZIP 失败可重试，错误不带路径，普通文件不被覆盖', () async {
    final log = SystemLog(home, clock: () => clock);
    await log.start();
    final occupied = await File(p.join(home.path, 'outbox'))
        .writeAsString('keep');
    await expectLater(
      log.export((_, _) async => fail('准备失败不能进入保存流程')),
      throwsA(isA<FileSystemException>()),
    );
    expect(log.exporting, isFalse);
    expect(await occupied.readAsString(), 'keep');
    final failure = (await log.snapshot()).last;
    expect(failure.event, LogEvent.export);
    expect(failure.level, LogLevel.error);
    expect(jsonEncode(failure), isNot(contains('outbox')));
    await occupied.delete();
    expect(await log.export((_, _) async => true), isTrue);
    await log.close();
  });
}
