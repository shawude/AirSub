import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/window_frame.dart';
import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

// Widget tests use a fake clock. Keep the store in memory while a route
// is closing. The controller tests exercise persistence on real files.
class _SettingsStore extends Fake implements Library {
  @override
  Future<List<Receipt>> pendingReceipts() async => [];
  Map<String, Object?> values = {};
  @override
  Future<Map<String, Object?>> prefs() async => Map.of(values);
  @override
  Future<List<Entry>> read() async => [];
  @override
  Future<void> writePrefs(Map<String, Object?> settings) async {
    values = Map.of(settings);
  }

  @override
  Future<void> close() async {}
}

void main() {
  testWidgets('Windows caption actions and native state stay in sync', (
    tester,
  ) async {
    final frame = WindowFrame(desktop: true);
    final calls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
      calls.add(call);
      return call.method != 'customFrame';
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
    );
    await frame.attach();
    expect(calls.single.method, 'customFrame');
    expect(calls.single.arguments['enabled'], isTrue);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: WindowStrip(frame: frame)),
      ),
    );
    await tester.tap(find.byTooltip('最小化'));
    await tester.tap(find.byTooltip('最大化'));
    frame.update({'maximized': true, 'hovered': true, 'pressed': false});
    await tester.pump();
    expect(find.byTooltip('还原'), findsOneWidget);
    await tester.tap(find.byTooltip('还原'));
    await tester.tap(find.byTooltip('关闭到托盘'));
    expect(calls.skip(1).map((c) => c.arguments['action']), [
      'minimize',
      'maximize',
      'maximize',
      'close',
    ]);
    await frame.change(false);
    await tester.pump();
    expect(find.byTooltip('关闭到托盘'), findsNothing);
    expect(calls.last.arguments['enabled'], isFalse);
  }, skip: !Platform.isWindows);

  testWidgets(
    'Title bar change applies on save, cancel preserves it, setting survives reopening',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('airsub-frame-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = _SettingsStore();
      Future<TransferController> open() async {
        final c = TransferController(
          desktop: true,
          home: dir,
          inbox: dir,
          library: store,
          loopback: true,
        );
        await tester.runAsync(c.init);
        return c;
      }

      final c = await open();
      c.draft = '未发的消息';
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1460, 900);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(AirSubApp(controller: c, autoStart: false));
      await tester.pumpAndSettle();
      expect(find.byTooltip('最小化'), findsOneWidget);
      Future<void> settings(String action) async {
        await tester.tap(find.byTooltip('设置').first);
        await tester.pumpAndSettle();
        expect(find.text('自定义标题栏'), findsOneWidget);
        await tester.tap(find.text('自定义标题栏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
      }

      await settings('取消');
      expect(c.frame.custom, isTrue);
      await settings('保存');
      expect(c.frame.custom, isFalse);
      expect(find.byTooltip('最小化'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(store.values['customTitleBar'], false);
      final saved = await open();
      expect(saved.frame.custom, isFalse);
      expect(saved.draft, '未发的消息');
      await c.shutdown();
      await saved.shutdown();
    },
    skip: !Platform.isWindows,
  );
}
