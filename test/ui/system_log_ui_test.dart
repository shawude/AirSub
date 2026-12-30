import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/data/system_log.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:archive/archive.dart' show ZipDecoder;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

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

  Future<void> render(WidgetTester t, Size size, {bool direct = false}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: makeTheme(size.width > 600),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSystemLog(context, log, exportNow: direct),
              child: const Text('打开日志'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开日志'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> waitFor(WidgetTester t, String label) async {
    for (
      int i = 0;
      i < 180 && find.textContaining(label).evaluate().isEmpty;
      i++
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(find.textContaining(label), findsOneWidget);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  for (final direct in [false, true]) {
    testWidgets('小屏和桌面仅按用户操作导出，取消和失败可重试 direct=$direct', (t) async {
      if (direct) {
        t.binding.platformDispatcher.textScaleFactorTestValue = 1.55;
        addTearDown(t.binding.platformDispatcher.clearTextScaleFactorTestValue);
      }
      initializeLog(earlier: 32);
      final messenger = t.binding.defaultBinaryMessenger;
      int saves = 0;
      late Map<String, String> contents;
      late String filename;
      File? last;
      messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
        expect(call.method, 'saveAs');
        final data = call.arguments as Map;
        final file = last = File(data['path'] as String);
        filename = data['name'] as String;
        final archive = ZipDecoder().decodeBytes(
          file.readAsBytesSync(),
          verify: true,
        );
        contents = {
          for (final entry in archive) entry.name: utf8.decode(entry.content),
        };
        saves++;
        if (saves == 2) {
          throw PlatformException(
            code: 'save',
            message: 'secret path',
            details: -2147024891,
          );
        }
        return saves == 3;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      await render(
        t,
        direct ? const Size(320, 568) : const Size(1460, 900),
        direct: direct,
      );
      expect(find.text('系统日志'), findsOneWidget);
      expect(find.text('导出 ZIP'), findsOneWidget);
      expect(find.textContaining('最多 128 条'), findsOneWidget);
      expect(find.textContaining('不会自动上传'), findsOneWidget);
      expect(find.textContaining('共 34 条，预览最近 30 条'), findsOneWidget);
      expect(find.text('网卡选择 · 成功'), findsNWidgets(28));
      expect(find.text('扫码连接 · 超时'), findsOneWidget);
      expect(find.textContaining('系统码 10060'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      final export = find.byKey(const ValueKey('log-export'));
      if (!direct) {
        expect(saves, 0);
        await t.tap(export);
      }
      await waitFor(t, '已取消导出');
      expect(saves, 1);
      expect(filename, matches(RegExp(r'^AirSub-log-\d{8}T\d{6}Z\.zip$')));
      expect(
        contents.keys,
        unorderedEquals(['manifest.json', 'events.log', 'report.log']),
      );
      expect(
        const LineSplitter().convert(contents['events.log']!),
        hasLength(34),
      );
      expect(last!.existsSync(), isFalse);
      await t.tap(export);
      await waitFor(t, '导出失败');
      expect(PlatformBridge.dialogActive, isFalse);
      expect(find.textContaining('系统码 -2147024891'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(last!.existsSync(), isFalse);
      await t.tap(export);
      await waitFor(t, '已保存日志');
      expect(saves, 3);
      expect(contents.values.join(), isNot(contains('secret')));
      expect(contents['events.log'], contains('10060'));
      expect(last!.existsSync(), isFalse);
      await t.tap(find.byKey(const ValueKey('log-clear')));
      await t.pumpAndSettle();
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(find.text('扫码连接 · 超时'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('log-clear')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('confirm-log-clear')));
      await t.pumpAndSettle();
      expect(find.text('暂无运行记录'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('本机日志在窄窗口和横屏下显示保留范围与本地时间', (t) async {
    log = SystemLog(root);
    await t.runAsync(log.start);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
      expect(call.method, 'firewallStatus');
      return 'allowRule';
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
    );
    await render(t, const Size(320, 568));
    await waitFor(t, '应用启动 · 成功');
    expect(find.textContaining('最近 3 天'), findsOneWidget);
    expect(find.textContaining('UTC'), findsOneWidget);
    expect(find.textContaining('256 KiB'), findsOneWidget);
    expect(find.textContaining('本地时间'), findsOneWidget);
    t.view.physicalSize = const Size(740, 320);
    await t.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('log-export')).hitTestable(),
      findsOneWidget,
    );
    await t.tap(find.byTooltip('关闭'));
    await t.pumpAndSettle();
    expect(find.text('系统日志'), findsNothing);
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
    await render(t, const Size(320, 568), direct: true);
    await t.pumpAndSettle();
    expect(find.text('暂无运行记录'), findsOneWidget);
    expect(
      t
          .widget<FilledButton>(find.byKey(const ValueKey('log-export')))
          .onPressed,
      isNull,
    );
    expect(
      t.widget<TextButton>(find.byKey(const ValueKey('log-clear'))).onPressed,
      isNull,
    );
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
