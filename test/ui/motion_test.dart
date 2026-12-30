import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/network/lan_link.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _PairedLink extends Fake implements LanLink {
  @override
  bool get supportsActions => true;
  @override
  bool get supportsBurn => true;
  @override
  bool get supportsReceipts => false;
  @override
  String? get peerKey => 'pair';
  @override
  Uint8List? get peerAvatar => null;
  @override
  bool get paired => true;
  @override
  bool get online => true;
  @override
  String get peerName => '我的手机';
  @override
  String get peerIp => '127.0.0.1';
  @override
  List<String> get localIps => ['127.0.0.1'];
  @override
  String? get code => null;
  @override
  Future<void> stop() async {}
  @override
  Future<void> sendText(
    String id,
    String text, {
    DateTime? sentAt,
    String? replyTo,
    int burnSeconds = 0,
  }) async {}
}

class _Memory extends Fake implements Library {
  @override
  Future<List<Receipt>> pendingReceipts() async => [];
  @override
  Future<void> save(Entry e) async {}
  @override
  Future<void> saveBatch(List<Entry> entries) async {}
  @override
  Future<void> remove(Entry e) async {}
  @override
  Future<void> changeWithReceipt(
    Entry e,
    Receipt r, {
    bool remove = false,
  }) async {}

  @override
  Future<Map<String, Object?>> prefs() async => {};
  @override
  Future<List<Entry>> read() async => [];
  @override
  Future<void> writePrefs(Map<String, Object?> settings) async {}
  @override
  Future<void> close() async {}
}

Future<TransferController> _show(WidgetTester t, {bool desktop = true}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = desktop ? const Size(1200, 760) : const Size(390, 844);
  addTearDown(t.view.reset);
  final dir = Directory.systemTemp.createTempSync('airsub-motion-');
  addTearDown(() => dir.deleteSync(recursive: true));
  final c = TransferController(
    desktop: desktop,
    home: dir,
    inbox: dir,
    library: _Memory(),
    loopback: true,
  );
  await t.runAsync(c.init);
  await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
  await t.pumpAndSettle();
  addTearDown(c.shutdown);
  return c;
}

void main() {
  const rail = ValueKey('rail-slide');
  testWidgets(
    'Sidebar and title move together, including a mid-slide reversal',
    (t) async {
      final c = await _show(t);
      double width() => t.getSize(find.byKey(rail)).width;
      void checkSeam() {
        if (!c.frame.available) return;
        final panel = find
            .descendant(
              of: find.byType(WindowStrip),
              matching: find.byType(Container),
            )
            .first;
        expect(t.getSize(panel).width, closeTo(width(), .1));
      }

      final full = width();
      await t.tap(find.byTooltip('收起侧栏'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 95));
      final halfway = width();
      expect(halfway, inExclusiveRange(0, full));
      checkSeam();
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyB);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(width(), closeTo(halfway, .1));
      await t.pump(const Duration(milliseconds: 105));
      expect(width(), inExclusiveRange(halfway, full));
      checkSeam();
      await t.pumpAndSettle();
      expect(width(), full);
      await t.tap(find.byTooltip('收起侧栏'));
      await t.pumpAndSettle();
      expect(find.byKey(rail), findsNothing);
      await t.tap(find.byTooltip('展开侧栏'));
      await t.pumpAndSettle();
      expect(width(), full);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('Reduced motion snaps sidebar immediately', (t) async {
    final platform = t.binding.platformDispatcher;
    platform.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    addTearDown(platform.clearAccessibilityFeaturesTestValue);
    await _show(t);
    await t.tap(find.byTooltip('收起侧栏'));
    await t.pump();
    await t.pump();
    expect(find.byKey(rail), findsNothing);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'Search reverses without duplicate editors, navigation stays tappable',
    (t) async {
      await _show(t);
      for (final ms in [45, 50, 40]) {
        await t.tap(find.byTooltip('搜索 (Ctrl+K)'));
        await t.pump();
        await t.pump(Duration(milliseconds: ms));
        expect(find.byType(TextField), findsOneWidget);
      }
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), '相机');
      await t.tap(find.text('我的收藏'));
      await t.pump(const Duration(milliseconds: 50));
      await t.tap(find.text('全部文件'));
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('还没有传输文件'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Android keyboard insets reveal and restore the suspended bottom bar',
    (t) async {
      await _show(t, desktop: false);
      expect(find.byType(GlassBar), findsOneWidget);
      for (final px in [30.0, 62.0, 125.0, 310.0, 170.0, 46.0, 0.0]) {
        t.view.viewInsets = FakeViewPadding(bottom: px);
        await t.pump(const Duration(milliseconds: 20));
        expect(
          find.byType(GlassBar),
          px >= 125 ? findsNothing : findsOneWidget,
        );
        expect(t.takeException(), isNull);
      }
      await t.pumpAndSettle();
      await t.tap(find.text('收藏'));
      await t.pumpAndSettle();
      expect(find.text('还没有收藏消息'), findsOneWidget);
    },
  );

  testWidgets(
    'Messages animate once and the editor survives resizing and keyboard reversal',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1200, 800);
      addTearDown(t.view.reset);
      final c = TransferController(
        desktop: true,
        home: Directory.systemTemp,
        inbox: Directory.systemTemp,
        library: _Memory(),
        loopback: true,
      );
      c.link = _PairedLink();
      c.ready = true;
      for (var i = 0; i < 24; i++) {
        c.messages.add(
          Entry(id: 'old-$i', text: '消息 $i', mine: false, date: DateTime.now()),
        );
      }
      await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
      await t.pumpAndSettle();
      final field = find.byType(TextField);
      await t.enterText(field, '保留编辑中的草稿');
      await t.pump();
      final node = t.widget<TextField>(field).focusNode!;
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyB);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
      expect(node.hasFocus, isTrue);
      expect(c.draft, '保留编辑中的草稿');
      await c.enqueueText('这是新消息');
      await t.pump();
      await t.pump(const Duration(milliseconds: 55));
      final key = ValueKey(c.messages.last.id);
      final during = t.getSize(find.byKey(key)).height;
      await t.pump(const Duration(milliseconds: 300));
      expect(t.getSize(find.byKey(key)).height, greaterThan(during));
      final chat = find.byKey(const PageStorageKey('conversation'));
      final ctrl = t.widget<ListView>(chat).controller!;
      ctrl.jumpTo(370);
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('搜索 (Ctrl+K)'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('搜索 (Ctrl+K)'));
      await t.pumpAndSettle();
      expect(ctrl.offset, closeTo(370, 1));
      expect(t.widget<TextField>(field).controller!.text, '保留编辑中的草稿');
      await t.pumpWidget(const SizedBox());
      await c.shutdown();
    },
  );

  testWidgets('聊天日期按本地日历居中分隔，同一天不重复，每条消息保留完整时间', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 900);
    addTearDown(t.view.reset);
    final c = TransferController(
      desktop: false,
      home: Directory.systemTemp,
      inbox: Directory.systemTemp,
      library: _Memory(),
      loopback: true,
    );
    c.link = _PairedLink();
    c.appearance = Appearance.dark;
    c.ready = true;
    final now = DateTime.now();
    final dates = [
      DateTime(now.year - 1, 2, 3, 10, 30),
      DateTime(now.year, now.month, now.day - 1, 23, 59),
      DateTime(now.year, now.month, now.day).toUtc(),
      DateTime(now.year, now.month, now.day, 1),
    ];
    for (final (i, date) in dates.indexed) {
      c.messages.add(Entry(id: '$i', mine: i.isEven, date: date, text: '消息$i'));
    }
    await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
    await t.pumpAndSettle();
    final chat = find.byKey(const PageStorageKey('conversation'));
    for (final label in ['${now.year - 1}年2月3日', '昨天', '今天']) {
      final separator = find.text(label);
      expect(separator, findsOneWidget);
      expect(t.getCenter(separator).dx, closeTo(t.getCenter(chat).dx, .5));
    }
    for (final date in dates) {
      expect(find.text(fullTimestamp(date)), findsOneWidget);
    }
    await t.pumpWidget(const SizedBox());
    await c.shutdown();
  });

  testWidgets(
    'Sent and received messages use the same default avatar on desktop and phone',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      for (final desktop in [true, false]) {
        t.view.physicalSize = desktop
            ? const Size(1460, 900)
            : const Size(390, 844);
        final c = TransferController(
          desktop: desktop,
          home: Directory.systemTemp,
          inbox: Directory.systemTemp,
          library: _Memory(),
          loopback: true,
        );
        c.link = _PairedLink();
        c.ready = true;
        for (final mine in [true, false]) {
          c.messages.add(
            Entry(
              id: mine.toString(),
              mine: mine,
              date: DateTime.now(),
              text: mine ? '发出' : '收到',
            ),
          );
        }
        await t.pumpWidget(
          AirSubApp(key: UniqueKey(), controller: c, autoStart: false),
        );
        await t.pumpAndSettle();
        final portraits = find.descendant(
          of: find.byKey(const PageStorageKey('conversation')),
          matching: find.byType(Image),
        );
        expect(portraits, findsNWidgets(2));
        for (final img in t.widgetList<Image>(portraits)) {
          final provider = img.image as ResizeImage;
          expect(provider.imageProvider, const AssetImage('assets/avatar.png'));
          expect(provider.width, lessThan(500));
        }
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        await c.shutdown();
      }
    },
  );

  for (final desktop in [true, false]) {
    testWidgets(
      'Composer duration and in-place exit motion on desktop=$desktop',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = desktop
            ? const Size(1460, 900)
            : const Size(360, 740);
        addTearDown(t.view.reset);
        final c =
            TransferController(
                desktop: desktop,
                home: Directory.systemTemp,
                inbox: Directory.systemTemp,
                library: _Memory(),
                loopback: true,
              )
              ..link = _PairedLink()
              ..ready = true
              ..draft = '普通消息草稿';
        final normal = Entry(
          id: 'local',
          mine: true,
          text: '普通消息',
          date: DateTime.now(),
        );
        final secret = Entry(
          id: 'once',
          mine: false,
          peerKey: 'pair',
          burnSeconds: 60,
          date: DateTime.now(),
        );
        c.messages.addAll([normal, secret]);
        Future<void> settleMotion() async {
          await t.pump();
          for (int i = 0; i < 9; i++) {
            await t.pump(const Duration(milliseconds: 80));
          }
        }

        await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
        await settleMotion();
        final trigger = find.byKey(const ValueKey('compose-burn'));
        await t.tap(trigger);
        await settleMotion();
        expect(c.burnMode, isTrue);
        expect(find.byType(DurationSelector), findsNothing);
        expect(find.byType(TextField), findsOneWidget);
        expect(
          t.widget<TextField>(find.byType(TextField)).controller!.text,
          '普通消息草稿',
        );
        await t.longPress(trigger);
        await settleMotion();
        expect(find.byType(DurationSelector), findsOneWidget);
        expect(find.text('10'), findsOneWidget);
        await t.tap(find.byTooltip('增加 1 秒'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 50));
        expect(find.text('10'), findsOneWidget);
        expect(find.text('11'), findsOneWidget);
        await settleMotion();
        expect(find.text('10'), findsNothing);
        await t.tap(find.text('取消'));
        await settleMotion();
        await t.tap(trigger);
        await settleMotion();
        expect(c.burnMode, isFalse);
        expect(c.draft, '普通消息草稿');
        expect(c.burnDuration, 10);
        expect(find.text('未发的阅后消息'), findsNothing);
        for (final e in [normal, secret]) {
          final target = e.ephemeral
              ? find.byKey(const ValueKey('sealed-once'))
              : find.text('普通消息');
          final rect = t.getRect(target);
          await c.delete(e);
          await t.pump();
          expect(c.messages.contains(e), isFalse);
          if (e.ephemeral) {
            expect(target, findsNothing);
            expect(find.byType(RemovalEffect), findsNothing);
            await t.pump(const Duration(milliseconds: 16));
            expect(target, findsNothing);
            continue;
          }
          expect(t.getRect(target), rect);
          expect(find.byType(RemovalEffect), findsOneWidget);
          await t.pump(const Duration(milliseconds: 120));
          expect(target, findsOneWidget);
          await settleMotion();
          expect(target, findsNothing);
          expect(find.byType(RemovalEffect), findsNothing);
        }
        expect(c.messages, isEmpty);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
        await c.shutdown();
      },
    );
  }
}
