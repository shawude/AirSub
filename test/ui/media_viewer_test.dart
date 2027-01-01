import 'dart:io';

import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

typedef _ViewerFixture = ({
  List<Map<String, Object>> items,
  List<MethodCall> operations,
  List<MethodCall> playback,
});

void main() {
  final previous = find.byKey(const ValueKey('viewer-previous'));
  final next = find.byKey(const ValueKey('viewer-next'));

  Future<_ViewerFixture> mount(WidgetTester t) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(960, 760);
    addTearDown(t.view.reset);
    final files = [
      'assets/listener_online.png',
      'assets/cat.png',
      '本地视频.mp4',
      '另一个.mp4',
    ];
    final items = [
      for (var i = 0; i < files.length; i++)
        {
          'id': '$i',
          'name': files[i],
          'path': File(files[i]).absolute.path,
          'video': i > 1,
        },
    ];
    final poster = File(files.first).readAsBytesSync();
    const video = MethodChannel('airsub/video');
    final messenger = t.binding.defaultBinaryMessenger;
    final operations = <MethodCall>[];
    final playback = <MethodCall>[];
    int texture = 0;
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
      operations.add(call);
      return switch (call.method) {
        'viewerReady' => {'session': 1, 'id': '0', 'items': items},
        'videoThumbnail' => poster,
        'customFrame' => false,
        _ => true,
      };
    });
    messenger.setMockMethodCallHandler(video, (call) async {
      playback.add(call);
      return switch (call.method) {
        'create' => {
          'id': ++texture,
          'width': 1080,
          'height': 1920,
          'duration': 93.5,
        },
        'position' => 3.0,
        _ => true,
      };
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(video, null);
      messenger.setMockMethodCallHandler(PlatformBridge.channel, null);
    });
    await t.pumpWidget(
      MaterialApp(theme: makeTheme(true), home: const MediaViewer()),
    );
    return (items: items, operations: operations, playback: playback);
  }

  Future<void> awaitPhoto(WidgetTester t) async {
    for (var i = 0; i < 100 && find.byType(RawImage).evaluate().isEmpty; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(RawImage), findsOneWidget);
  }

  testWidgets('侧面翻页按钮悬停高亮，旁边仍可缩放、拖动和右击', (t) async {
    await mount(t);
    await awaitPhoto(t);
    expect(find.text('1 / 4'), findsOneWidget);
    expect(previous, findsNothing);
    expect(find.byTooltip('下一张图片'), findsOneWidget);
    final nextPoint = t.getCenter(next);
    expect(nextPoint.dx, inInclusiveRange(810, 940));
    expect(nextPoint.dy, closeTo(400, 1));
    final margin = nextPoint - const Offset(42, 0);
    final image = find.byType(RawImage);
    final fitted = t.getSize(image);
    await t.sendEventToBinding(
      PointerScrollEvent(position: margin, scrollDelta: const Offset(0, -120)),
    );
    await t.pump();
    expect(t.getSize(image).height, greaterThan(fitted.height));
    final center = t.getCenter(image);
    await t.dragFrom(
      margin,
      const Offset(0, 70),
      kind: PointerDeviceKind.mouse,
    );
    await t.pump();
    expect(t.getCenter(image).dy, greaterThan(center.dy));
    expect(t.getCenter(next), nextPoint);
    await t.tapAt(
      nextPoint,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('desktop-menu')), findsOneWidget);
    await t.tapAt(const Offset(120, 140));
    await t.pumpAndSettle();
    expect(find.text('1 / 4'), findsOneWidget);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.moveTo(margin);
    await t.pumpAndSettle();
    Color? arrowColor() =>
        IconTheme.of(t.element(find.byIcon(Icons.chevron_right_rounded))).color;
    final idleColor = arrowColor();
    await mouse.moveTo(nextPoint);
    await t.pumpAndSettle();
    expect(arrowColor(), isNot(idleColor));
    await mouse.down(nextPoint);
    await mouse.up();
    await mouse.removePointer();
    await t.pump();
    await awaitPhoto(t);
    expect(find.text('2 / 4'), findsOneWidget);
    expect(find.byTooltip('上一张图片'), findsOneWidget);
    expect(find.byTooltip('下一个视频'), findsOneWidget);
    expect(t.getCenter(previous).dx, closeTo(960 - nextPoint.dx, 1));
    await t.tap(previous, kind: PointerDeviceKind.mouse);
    await t.pump();
    await awaitPhoto(t);
    expect(find.text('1 / 4'), findsOneWidget);
    expect(t.getSize(image), fitted);
  });

  testWidgets('窄窗口中通过侧面按钮切换图片与视频，离开视频即释放资源', (t) async {
    final (:items, :playback, operations: _) = await mount(t);
    await awaitPhoto(t);
    t.view.physicalSize = const Size(440, 310);
    await t.pump();
    Future<void> step(Finder button) async {
      await t.tap(button, kind: PointerDeviceKind.mouse);
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
    }

    await step(next);
    await awaitPhoto(t);
    await step(next);
    expect(find.byType(Texture), findsOneWidget);
    expect(playback.first.arguments['path'], items[2]['path']);
    await step(next);
    expect(find.text('4 / 4'), findsOneWidget);
    expect(
      playback.lastWhere((m) => m.method == 'create').arguments['path'],
      items[3]['path'],
    );
    expect(next, findsNothing);
    expect(find.byTooltip('上一个视频'), findsOneWidget);
    expect(t.getCenter(previous).dy, closeTo(175, 1));
    await step(previous);
    expect(find.text('3 / 4'), findsOneWidget);
    await step(previous);
    await awaitPhoto(t);
    expect(find.text('2 / 4'), findsOneWidget);
    expect(find.byType(Texture), findsNothing);
    expect(
      playback
          .where((m) => m.method == 'dispose')
          .map((m) => m.arguments['id']),
      [1, 2, 3],
    );
  });

  testWidgets('查看窗口切换图像、缩放、旋转、浏览列表和播放视频', (t) async {
    final (:items, :operations, :playback) = await mount(t);
    await awaitPhoto(t);
    expect(find.text('1 / 4'), findsOneWidget);
    final original = t.getSize(find.byType(RawImage));
    await t.tap(find.byTooltip('放大'));
    await t.pump();
    expect(t.getSize(find.byType(RawImage)).width, greaterThan(original.width));
    await t.sendKeyEvent(LogicalKeyboardKey.digit0);
    await t.pump();
    expect(t.getSize(find.byType(RawImage)).width, original.width);
    await t.tap(find.byTooltip('向右旋转'));
    await t.pump();
    expect(t.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns, 1);
    await t.tap(find.byTooltip('编辑'));
    await t.pump();
    final edit = operations.singleWhere((op) => op.method == 'requestEditor');
    expect(edit.arguments, {'session': 1, 'id': '0', 'turns': 1});
    expect(find.byKey(const ValueKey('markup-canvas')), findsNothing);
    expect(find.byType(RawImage), findsOneWidget);
    expect(t.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns, 1);
    await t.tap(find.byTooltip('置顶'));
    await t.pump();
    expect(find.byTooltip('取消置顶'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    await awaitPhoto(t);
    expect(find.text('2 / 4'), findsOneWidget);
    expect(t.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns, 0);
    await t.tapAt(
      const Offset(940, 740),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await t.pumpAndSettle();
    final menu = t.getRect(find.byKey(const ValueKey('desktop-menu')));
    expect(menu.right, lessThanOrEqualTo(960));
    expect(menu.bottom, lessThanOrEqualTo(760));
    await t.tap(find.text('另存为…'));
    await t.pumpAndSettle();
    expect(
      operations.lastWhere((m) => m.method == 'saveAs').arguments['path'],
      items[1]['path'],
    );
    await t.tap(find.byTooltip('全部图片和视频'));
    await t.pump(const Duration(milliseconds: 80));
    expect(find.byType(GridView), findsOneWidget);
    expect(previous, findsNothing);
    expect(next, findsNothing);
    expect(playback, isEmpty);
    await t.tap(find.byTooltip('本地视频.mp4'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    expect(find.byType(Texture), findsOneWidget);
    expect(find.text('1:33'), findsOneWidget);
    expect(playback.first.arguments['path'], items[2]['path']);
    await t.tap(find.byTooltip('暂停'));
    await t.pump();
    expect(playback.last.method, 'pause');
    await t.tap(find.byType(Slider).first);
    await t.pump();
    expect(playback.last.method, 'seek');
    expect(playback.last.arguments['value'], closeTo(46.75, 2));
    await t.tap(find.byTooltip('静音'));
    await t.pump();
    expect(playback.last.method, 'volume');
    expect(playback.last.arguments['value'], 0.0);
    await t.tap(find.byTooltip('下一个'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(
      playback.lastWhere((m) => m.method == 'create').arguments['path'],
      items[3]['path'],
    );
    expect(
      playback.where((m) => m.method == 'dispose').single.arguments['id'],
      1,
    );
    t.view.physicalSize = const Size(440, 310);
    await t.pump();
    expect(t.takeException(), isNull);
    Future<void> discard(String id) async {
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
        PlatformBridge.channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('discardMedia', {'id': id}),
        ),
        (_) {},
      );
      await t.pump();
    }

    await discard('0');
    expect(find.text('3 / 3'), findsOneWidget);
    await discard('1');
    await discard('2');
    expect(find.text('1 / 1'), findsOneWidget);
    expect(previous, findsNothing);
    expect(next, findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    expect(
      operations
          .lastWhere((m) => m.method == 'windowAction')
          .arguments['action'],
      'close',
    );
    await discard('3');
    expect(find.byType(Texture), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 1));
    expect(playback.where((m) => m.method == 'dispose'), hasLength(2));
  });
}
