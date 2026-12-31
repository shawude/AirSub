import 'dart:io';
import 'dart:ui' as ui;

import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final _canvas = find.byKey(const ValueKey('markup-canvas'));

Future<void> _until(WidgetTester t, bool Function() ready) async {
  for (var i = 0; i < 170 && !ready(); ++i) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
    await t.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
}

class _Editor {
  final file = File('assets/listener_online.png').absolute;
  final calls = <MethodCall>[];
  bool copyOK = true;
  List<MethodCall> where(String method) =>
      calls.where((v) => v.method == method).toList();
  bool get closed =>
      where('windowAction')
          .any((call) => call.arguments['action'] == 'finishEditor');

  Future<void> mount(WidgetTester t, {int turns = 0}) async {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(894, 802);
    addTearDown(t.view.reset);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'viewerReady' => {
          'edit': true,
          'id': 'one',
          'session': 7,
          'turns': turns,
          'name': '测试.png',
          'path': file.path,
        },
        'customFrame' => false,
        'copyEdited' => copyOK,
        'editorTargets' => [
          {'key': 'p', 'name': '手机', 'group': false},
          {'key': 'g', 'name': '家人群', 'group': true},
        ],
        _ => true,
      };
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
    );
    await t.pumpWidget(
      MaterialApp(theme: makeTheme(true), home: const MediaViewer()),
    );
    await _until(t, () => _canvas.evaluate().isNotEmpty);
  }

  Future<void> tool(WidgetTester t, String name) async {
    await t.tap(find.byTooltip(name));
    await t.pump(const Duration(milliseconds: 50));
  }

  Future<void> stroke(WidgetTester t, Offset from, Offset delta) async {
    final drag = await t.startGesture(from, kind: PointerDeviceKind.mouse);
    await drag.moveBy(delta * .4);
    await drag.moveBy(delta * .6);
    await drag.up();
    await t.pump();
  }

  Future<void> dispose(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 3));
    expect(t.takeException(), isNull);
  }
}

void main() {
  testWidgets('桌面拖出窗口时保留已画出的线，主动按 Esc 取消', (t) async {
    final e = _Editor();
    await e.mount(t);
    await e.tool(t, '画笔');
    Future<void> draw({required bool cancel}) async {
      final mouse = await t.startGesture(
        t.getCenter(_canvas),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(50, 30));
      await t.pump();
      if (cancel) await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await mouse.cancel();
      await t.pump();
    }

    bool canUndo() =>
        t
            .widget<IconButton>(
              find
                  .ancestor(
                    of: find.byTooltip('撤销'),
                    matching: find.byType(IconButton),
                  )
                  .first,
            )
            .onPressed !=
        null;
    await draw(cancel: true);
    expect(canUndo(), isFalse);
    await draw(cancel: false);
    expect(canUndo(), isTrue);
    await e.tool(t, '撤销');
    expect(canUndo(), isFalse);
    await e.dispose(t);
  });

  testWidgets('完成只复制带标注的 PNG，失败可重试，成功后才关编辑器', (t) async {
    final e = _Editor()..copyOK = false;
    final source = e.file.readAsBytesSync();
    await e.mount(t, turns: 1);
    const buttons = [
      '矩形',
      '椭圆',
      '表情',
      '箭头',
      '画笔',
      '马赛克',
      '文字',
      '裁剪',
      '撤销',
      '另存为',
      '转发',
    ];
    var edge = 0.0;
    for (final label in buttons) {
      final at = t.getCenter(find.byTooltip(label));
      expect(at.dy, lessThan(41));
      expect(at.dx, greaterThan(edge));
      edge = at.dx;
    }
    expect(t.getCenter(find.text('完成')).dx, greaterThan(edge));
    await e.tool(t, '画笔');
    await e.stroke(
      t,
      t.getCenter(_canvas) - const Offset(60, 0),
      const Offset(120, 0),
    );
    await t.tap(find.text('完成'));
    await _until(t, () => e.where('copyEdited').isNotEmpty);
    await t.pump();
    expect(e.closed, isFalse);
    expect(find.textContaining('未能复制'), findsOneWidget);
    expect(e.where('forwardEdited'), isEmpty);
    expect(e.where('saveAs'), isEmpty);
    final payload = e.where('copyEdited').single.arguments as Map;
    expect(payload.keys, ['png']);
    await t.runAsync(() async {
      final codec = await ui.instantiateImageCodec(payload['png'] as Uint8List);
      final result = (await codec.getNextFrame()).image;
      expect((result.width, result.height), (1032, 990));
      final rgba = (await result.toByteData())!.buffer.asUint8List();
      final center =
          ((result.height ~/ 2) * result.width + result.width ~/ 2) * 4;
      expect(rgba.sublist(center, center + 4), [250, 81, 81, 255]);
      result.dispose();
      codec.dispose();
    });
    e.copyOK = true;
    await t.tap(find.text('完成'));
    await _until(t, () => e.closed);
    expect(e.where('copyEdited'), hasLength(2));
    expect(e.where('copyEdited').last.arguments['png'], payload['png']);
    expect(e.file.readAsBytesSync(), source);
    await e.dispose(t);
  });

  testWidgets('裁剪手柄、撤销重做及转发使用同一张编辑副本', (t) async {
    final e = _Editor();
    await e.mount(t);
    final bounds = t.getRect(_canvas);
    for (final label in ['矩形', '椭圆', '箭头', '马赛克']) {
      await e.tool(t, label);
      await e.stroke(
        t,
        bounds.center - const Offset(80, 50),
        const Offset(75, 110),
      );
    }
    await e.tool(t, '文字');
    await t.tapAt(bounds.center);
    await t.pump();
    await t.enterText(find.byType(TextField), '这里');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(find.byType(TextField), findsNothing);
    await e.tool(t, '表情');
    await e.tool(t, '👍');
    await t.tapAt(bounds.center + const Offset(60, 70));
    await t.pump();
    await e.tool(t, '裁剪');
    final from =
        bounds.topLeft + Offset(bounds.width * .25, bounds.height * .25);
    final delta = Offset(bounds.width * .5, bounds.height * .5);
    await e.stroke(t, from, delta);
    await e.stroke(
      t,
      from + Offset(delta.dx, delta.dy * .5),
      Offset(bounds.width * .1, 0),
    );
    await e.tool(t, '应用裁剪');
    expect(t.getSize(_canvas).aspectRatio, closeTo(594 / 516, .004));
    await e.tool(t, '撤销');
    expect(t.getSize(_canvas), bounds.size);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyY);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    await e.tool(t, '另存为');
    await _until(t, () => e.where('saveAs').isNotEmpty);
    final saved = e.where('saveAs').single.arguments;
    expect(saved['path'], e.file.path);
    expect(saved['name'], '测试-标注.png');
    await t.runAsync(() async {
      final codec = await ui.instantiateImageCodec(saved['png'] as Uint8List);
      final result = (await codec.getNextFrame()).image;
      expect(result.width, closeTo(594, 1));
      expect(result.height, closeTo(516, 1));
      result.dispose();
      codec.dispose();
    });
    await e.tool(t, '转发');
    await t.pumpAndSettle();
    expect(find.text('手机'), findsOneWidget);
    await t.tap(find.text('家人群'));
    await _until(t, () => e.where('forwardEdited').isNotEmpty);
    final copy = e.where('forwardEdited').single.arguments;
    expect(copy['target'], 'g');
    expect(copy['session'], 7);
    expect(copy['png'], saved['png']);
    expect(e.where('copyEdited'), isEmpty);
    expect(e.closed, isFalse);
    await e.dispose(t);
  });

  testWidgets('窄窗口保留完成、工具和退出保护，Esc 不丢弃修改', (t) async {
    final e = _Editor();
    await e.mount(t);
    for (final w in [730.0, 660.0, 659.0, 440.0]) {
      t.view.physicalSize = Size(w, 310);
      await t.pump();
      expect(find.text('完成'), findsOneWidget);
      expect(t.takeException(), isNull);
    }
    await e.tool(t, '编辑工具');
    await t.pumpAndSettle();
    await t.tap(find.text('箭头'));
    await t.pumpAndSettle();
    await e.stroke(t, t.getCenter(_canvas), const Offset(50, 20));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text('继续编辑'), findsOneWidget);
    await t.tap(find.text('继续编辑'));
    await t.pumpAndSettle();
    expect(e.closed, isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await t.tap(find.text('放弃'));
    await t.pumpAndSettle();
    expect(e.closed, isTrue);
    expect(e.where('copyEdited'), isEmpty);
    await e.dispose(t);
  });
}
