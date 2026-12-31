import 'dart:io';
import 'dart:ui' as ui;

import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('查看窗口切换图像、缩放、旋转、浏览列表和播放视频', (t) async {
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
    Future<void> awaitPhoto() async {
      for (
        var i = 0;
        i < 100 && find.byType(RawImage).evaluate().isEmpty;
        i++
      ) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(RawImage), findsOneWidget);
    }

    await awaitPhoto();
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
    final canvas = find.byKey(const ValueKey('markup-canvas'));
    await t.tap(find.byTooltip('椭圆'));
    await t.pump();
    await t.drag(canvas, const Offset(90, 70), kind: PointerDeviceKind.mouse);
    await t.tap(find.byTooltip('撤销'));
    await t.tap(find.byTooltip('画笔'));
    await t.pump();
    final start = t.getCenter(canvas) - const Offset(60, 0);
    final pen = await t.startGesture(start, kind: PointerDeviceKind.mouse);
    await pen.moveBy(const Offset(30, 0));
    await pen.moveBy(const Offset(90, 0));
    await pen.up();
    await t.pump();
    await t.tap(find.text('保存副本'));
    for (
      var i = 0;
      i < 100 && !operations.any((m) => m.method == 'saveAs');
      ++i
    ) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await t.pump(const Duration(milliseconds: 16));
    }
    final saved = operations.singleWhere((m) => m.method == 'saveAs').arguments;
    expect(saved['name'], 'listener_online-标注.png');
    expect(saved['path'], items[0]['path']);
    await t.runAsync(() async {
      final codec = await ui.instantiateImageCodec(saved['png'] as Uint8List);
      final result = (await codec.getNextFrame()).image;
      expect((result.width, result.height), (1032, 990));
      final rgba = await result.toByteData();
      final center =
          ((result.height ~/ 2) * result.width + result.width ~/ 2) * 4;
      expect(rgba!.getUint8(center), 255);
      expect(rgba.getUint8(center + 1), 69);
      result.dispose();
      codec.dispose();
    });
    await t.tap(find.byTooltip('退出编辑'));
    await t.pump();
    await t.tap(find.byTooltip('置顶'));
    await t.pump();
    expect(find.byTooltip('取消置顶'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    await awaitPhoto();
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
      await messenger.handlePlatformMessage(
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
