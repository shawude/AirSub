import 'dart:ui' as ui;

import 'package:airsub/src/ui/app.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const labels = ['同频', '文件', '剪贴板', '收藏'];
  const selected = [
    Icons.chat_bubble_rounded,
    Icons.folder_rounded,
    Icons.content_paste_rounded,
    Icons.star_rounded,
  ];
  const frame = Duration(milliseconds: 8);

  testWidgets(
    'Only enabled mobile liquid glass subscribes to tilt and paints its changes',
    (tester) async {
      const channel = MethodChannel('airsub/tilt');
      final messenger = tester.binding.defaultBinaryMessenger;
      final events = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        events.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const bar = ValueKey('test-only-glass-surface');
      Future<void> configure({
        bool blur = true,
        bool liquid = true,
        bool tilt = true,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(),
            home: Scaffold(
              bottomNavigationBar: RepaintBoundary(
                key: bar,
                child: GlassBar(
                  index: 0,
                  select: (_) {},
                  blur: blur,
                  liquid: liquid,
                  tilt: tilt,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<Uint8List> pixels() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(bar),
        );
        return (await tester.runAsync(() async {
          final image = await boundary.toImage();
          try {
            final data = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            return data!.buffer.asUint8List(
              data.offsetInBytes,
              data.lengthInBytes,
            );
          } finally {
            image.dispose();
          }
        }))!;
      }

      Future<void> sample(double x) async {
        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeSuccessEnvelope([x, .0]),
          null,
        );
        await tester.pump();
      }

      await configure(blur: false);
      await configure(liquid: false);
      await configure(tilt: false);
      expect(events, isEmpty);
      final plain = await pixels();
      await configure();
      expect(events, ['listen']);
      final glyph = tester.widget<Text>(find.text('同频'));
      await sample(1);
      final positive = await pixels();
      await sample(-1);
      final negative = await pixels();
      var changed = 0;
      for (int i = 0; i < positive.length; i += 4) {
        if (positive[i] != negative[i] || positive[i + 3] != negative[i + 3]) {
          changed++;
        }
      }
      expect(changed, greaterThan(20));
      expect(tester.widget<Text>(find.text('同频')), same(glyph));
      await configure(tilt: false);
      expect(events, ['listen', 'cancel']);
      await sample(1);
      expect(await pixels(), orderedEquals(plain));
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      await configure();
      expect(events, ['listen', 'cancel']);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  Future<void> show(
    WidgetTester tester,
    List<int> taps, {
    VoidCallback? ancestorDrag,
    bool liquid = true,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(352, 782);
    addTearDown(tester.view.reset);
    var index = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          bottomNavigationBar: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: (_) => ancestorDrag?.call(),
            child: StatefulBuilder(
              builder: (context, update) => GlassBar(
                index: index,
                select: (i) => update(() {
                  index = i;
                  taps.add(i);
                }),
                blur: true,
                liquid: liquid,
                tilt: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'A held lens tracks the last sample of every frame and commits once',
    (tester) async {
      final taps = <int>[];
      await show(tester, taps);
      final centers = [
        for (final name in labels) tester.getCenter(find.text(name)),
      ];
      final finger = await tester.startGesture(centers.first);
      await tester.pumpAndSettle();
      var time = const Duration(seconds: 1);
      for (final i in [1, 2, 3, 2, 1, 0, 1, 2]) {
        // Multiple Android pointer packets can be delivered before one vsync.
        await finger.moveTo(centers[i] - const Offset(9, 0), timeStamp: time);
        await finger.moveTo(centers[i], timeStamp: time + frame ~/ 2);
        await tester.pump(frame);
        expect(find.byIcon(selected[i]), findsOneWidget);
        expect(taps, isEmpty);
        time += frame;
      }
      await finger.up(timeStamp: time);
      await tester.pumpAndSettle();
      expect(taps, [2]);
      expect(find.byIcon(selected[2]), findsOneWidget);
    },
  );

  testWidgets(
    'Dragging inside a tab retains labels and releases on cancellation',
    (tester) async {
      final taps = <int>[];
      await show(tester, taps, liquid: false);
      final center = tester.getCenter(find.text('同频'));
      final finger = await tester.startGesture(center);
      await tester.pumpAndSettle();
      final glyphs = [
        for (final name in labels) tester.widget<Text>(find.text(name)),
      ];
      final backdrop = tester.widget<BackdropFilter>(
        find.byType(BackdropFilter),
      );
      for (var dx = 4.0; dx < 32; dx += 3) {
        await finger.moveTo(center + Offset(dx, 0));
        await tester.pump(frame);
        expect(
          tester.widget<BackdropFilter>(find.byType(BackdropFilter)),
          same(backdrop),
        );
        for (var i = 0; i < labels.length; i++) {
          expect(tester.widget<Text>(find.text(labels[i])), same(glyphs[i]));
        }
      }
      await finger.moveTo(tester.getCenter(find.text('收藏')));
      await tester.pump();
      await finger.cancel();
      await tester.pumpAndSettle();
      expect(find.byIcon(selected.first), findsOneWidget);
      expect(taps, isEmpty);
    },
  );

  testWidgets('Only the track owns drag gestures, including after a hold', (
    tester,
  ) async {
    final taps = <int>[];
    var ancestorDrags = 0;
    await show(tester, taps, ancestorDrag: () => ancestorDrags++);
    final finger = await tester.startGesture(tester.getCenter(find.text('同频')));
    await tester.pumpAndSettle();
    await finger.moveBy(const Offset(32, 0));
    await tester.pump(frame);
    await finger.moveTo(tester.getCenter(find.text('收藏')));
    await finger.up();
    await tester.pumpAndSettle();
    expect(ancestorDrags, 0);
    expect(taps, [3]);
    final margin =
        tester.getBottomLeft(find.byType(GlassBar)) + const Offset(7, -8);
    await tester.dragFrom(margin, const Offset(120, 0));
    await tester.pumpAndSettle();
    expect(ancestorDrags, 1);
    for (final name in labels) {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }
    expect(taps, [3, 0, 1, 2, 3]);
  });
}
