import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/data/system_log.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:archive/archive.dart' show ZipDecoder;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late SystemLog log;
  setUp(() {
    root = Directory.systemTemp.createTempSync('airsub-report-ui-');
  });
  void initializeLog({int earlier = 0}) {
    log = SystemLog(root, memoryOnly: true);
    for (var i = 0; i < earlier; i++) {
      log.record(LogEvent.interfaces, count: i);
    }
    log.record(LogEvent.listen);
    log.failure(
      LogEvent.qr,
      const SocketException('secret', osError: OSError('secret', 10060)),
      elapsedMs: 5000,
    );
  }

  tearDown(() {
    root.deleteSync(recursive: true);
  });

  Finder exportButton(bool settings) => find.byKey(
    ValueKey(settings ? 'settings-system-log' : 'issue-export-log'),
  );

  Future<void> render(
    WidgetTester t,
    Size size, {
    bool settings = false,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: makeTheme(size.width > 600),
        home: Scaffold(
          body: Center(
            child: settings
                ? LogExportButton.settings(log: log, enabled: true)
                : LogExportButton(log: log),
          ),
        ),
      ),
    );
    await t.tap(exportButton(settings));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> waitUntil(WidgetTester t, bool Function() ready) async {
    for (var i = 0; i < 180 && !ready(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(ready(), isTrue);
  }

  Future<void> waitFor(WidgetTester t, String label) async {
    await waitUntil(t, () => find.textContaining(label).evaluate().isNotEmpty);
    expect(find.textContaining(label), findsOneWidget);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  void checkZip(File file, List<LogEntry> expected) {
    final archive = ZipDecoder().decodeBytes(
      file.readAsBytesSync(),
      verify: true,
      throwOnError: true,
    );
    expect(
      archive.map((entry) => entry.name),
      unorderedEquals(['manifest.json', 'events.log', 'report.log']),
    );
    final contents = {
      for (final entry in archive) entry.name: utf8.decode(entry.content),
    };
    final manifest = jsonDecode(contents['manifest.json']!);
    expect(manifest['app'], SystemLog.version);
    // The Flutter variant changes the UI, not the OS running the Dart VM.
    expect(manifest['platform'], Platform.operatingSystem);
    expect(manifest['entries'], expected.length);
    expect(manifest['levels'], {
      for (final level in LogLevel.values)
        level.name: expected.where((e) => e.level == level).length,
    });
    final events = const LineSplitter()
        .convert(contents['events.log']!)
        .map(jsonDecode);
    expect(events.toList(), expected.map((e) => e.toJson()).toList());
    expect(contents['report.log'], contains('共 ${expected.length} 条'));
    expect(contents['report.log'], contains('扫码连接 · 超时 系统码=10060 耗时=5000 ms'));
    expect(contents.values.join(), isNot(contains('secret')));
    expect(contents.values.join(), isNot(contains(root.path)));
  }

  const platforms = TargetPlatformVariant({
    TargetPlatform.windows,
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  for (final settings in [false, true]) {
    testWidgets('从${settings ? '设置' : '错误提示'}直接导出，验证取消、失败重试和用户副本', (t) async {
      final platform = defaultTargetPlatform;
      final windows = platform == TargetPlatform.windows;
      final size = switch (platform) {
        TargetPlatform.windows => const Size(1460, 900),
        TargetPlatform.android => const Size(320, 568),
        TargetPlatform.iOS =>
          settings ? const Size(390, 844) : const Size(834, 1194),
        _ => throw UnsupportedError(platform.name),
      };
      if (settings) {
        t.binding.platformDispatcher.textScaleFactorTestValue = 1.55;
        addTearDown(t.binding.platformDispatcher.clearTextScaleFactorTestValue);
      }
      initializeLog(earlier: 32);
      final original = await log.snapshot();
      final messenger = t.binding.defaultBinaryMessenger;
      final picker = Completer<bool>();
      final staged = <File>[];
      late File saved;
      messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
        expect(call.method, 'saveAs');
        final data = call.arguments as Map;
        expect(data.keys, unorderedEquals(['path', 'name']));
        final file = File(data['path'] as String);
        final name = data['name'] as String;
        expect(name, matches(RegExp(r'^AirSub-log-\d{8}T\d{6}Z\.zip$')));
        expect(p.basename(file.path), name);
        // Both mobile pickers only allow exports below app-owned directories.
        expect(file.parent.parent.path, p.join(root.path, 'outbox'));
        expect(p.basename(file.parent.path), startsWith('diagnostic-'));
        expect(file.existsSync(), isTrue);
        staged.add(file);
        if (staged.length == 1) return picker.future;
        if (staged.length == 2) {
          throw PlatformException(
            code: windows ? 'save' : 'file',
            message: 'secret path',
            details: windows ? -2147024891 : null,
          );
        }
        // iOS uses the source URL. Android and Windows use the suggested name.
        final destination = platform == TargetPlatform.iOS
            ? p.basename(file.path)
            : name;
        saved = file.copySync(p.join(root.path, destination));
        return true;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      await render(t, size, settings: settings);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('导出 ZIP'), findsNothing);
      expect(find.text('正在导出日志…'), findsOneWidget);
      expect(find.text('扫码连接 · 超时'), findsNothing);
      expect(find.textContaining('secret'), findsNothing);
      final export = exportButton(settings);
      final clear = find.byKey(const ValueKey('log-clear'));
      await waitUntil(t, () => staged.isNotEmpty);
      try {
        expect(log.exporting, isTrue);
        expect(PlatformBridge.dialogActive, isTrue);
        if (settings) {
          expect(t.widget<ListTile>(export).onTap, isNull);
          expect(t.widget<TextButton>(clear).onPressed, isNull);
        } else {
          expect(t.widget<TextButton>(export).onPressed, isNull);
          expect(clear, findsNothing);
        }
        await t.tap(export);
        await t.pumpAndSettle();
        expect(staged, hasLength(1));
        checkZip(staged.single, original);
      } finally {
        picker.complete(false);
        await t.pump();
      }
      await waitFor(t, '已取消导出');
      expect(staged.single.parent.existsSync(), isFalse);
      expect(PlatformBridge.dialogActive || log.exporting, isFalse);
      await t.tap(export);
      await waitFor(t, '导出失败');
      expect(PlatformBridge.dialogActive || log.exporting, isFalse);
      expect(find.textContaining('secret'), findsNothing);
      expect(staged.last.parent.existsSync(), isFalse);
      final retry = await log.snapshot();
      expect(retry.last.native, windows ? -2147024891 : isNull);
      expect(
        retry.where((e) => e.event == LogEvent.export).map((e) => e.code),
        [LogCode.begin, LogCode.cancelled, LogCode.begin, LogCode.failed],
      );
      await t.tap(export);
      await waitFor(t, '已保存日志');
      expect(staged, hasLength(3));
      expect(staged.last.parent.existsSync(), isFalse);
      expect(PlatformBridge.dialogActive || log.exporting, isFalse);
      expect((await log.snapshot()).last.code, LogCode.ok);
      if (settings) {
        await t.tap(clear);
        await t.pumpAndSettle();
        await t.tap(find.text('取消'));
        await t.pumpAndSettle();
        expect(await log.snapshot(), isNotEmpty);
        await t.tap(clear);
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('confirm-log-clear')));
        await t.pumpAndSettle();
        expect(find.text('已清空系统日志'), findsOneWidget);
        expect(await log.snapshot(), isEmpty);
      }
      checkZip(saved, retry);
      expect(t.takeException(), isNull);
    }, variant: platforms);
  }

  testWidgets('准备本机日志时离开页面，不再调起系统另存为', (t) async {
    log = SystemLog(root);
    await t.runAsync(log.start);
    final messenger = t.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
      calls.add(call.method);
      return 'allowRule';
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
    );
    await render(t, const Size(320, 568));
    expect(log.exporting, isTrue);
    await t.pumpWidget(const SizedBox());
    await waitUntil(t, () => !log.exporting);
    expect(calls, [if (Platform.isWindows) 'firewallStatus']);
    await t.runAsync(log.close);
    expect(t.takeException(), isNull);
  });

  testWidgets('没有日志时直接导出也不打开保存窗口', (t) async {
    log = SystemLog(root, memoryOnly: true);
    final messenger = t.binding.defaultBinaryMessenger;
    int calls = 0;
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (_) async {
      calls++;
      return true;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
    );
    await render(t, const Size(320, 568));
    await t.pumpAndSettle();
    expect(find.text('暂无运行记录'), findsOneWidget);
    expect(calls, 0);
    expect(log.exporting, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('原生文件选择、头像与另存为共用防重入保护，取消不报故障', (t) async {
    initializeLog();
    final messenger = t.binding.defaultBinaryMessenger;
    final gate = Completer<List<String>>();
    int calls = 0;
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
      calls++;
      return gate.future;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
    );
    final pending = PlatformBridge.chooseFiles(log, media: true);
    await t.pump();
    expect(PlatformBridge.dialogActive, isTrue);
    await expectLater(
      PlatformBridge.chooseFiles(log, avatar: true),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(
      PlatformBridge.saveFile(log, 'private', 'private'),
      throwsA(isA<PlatformException>()),
    );
    expect(calls, 1);
    gate.complete([]);
    await t.pump();
    expect(await pending, isEmpty);
    expect(PlatformBridge.dialogActive, isFalse);
    expect((await log.snapshot()).last.code, LogCode.cancelled);
  });
}
