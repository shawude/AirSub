import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final desktop in [true, false]) {
    testWidgets(
      'Unpaired ${desktop ? 'desktop' : 'mobile'} adapts to resize and switching pages',
      (tester) async {
        Directory? home;
        late TransferController controller;
        await tester.runAsync(() async {
          home = await Directory.systemTemp.createTemp('airsub-layout-');
          controller = TransferController(
            desktop: desktop,
            home: home!,
            inbox: home!,
            library: await Library.open(home!),
            loopback: true,
          );
          await controller.init();
        });
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.view.physicalSize = desktop
            ? const Size(1150, 780)
            : const Size(390, 780);
        await tester.pumpWidget(
          AirSubApp(controller: controller, autoStart: false),
        );
        await tester.pumpAndSettle();
        expect(find.text(desktop ? '连接手机' : '连接电脑'), findsOneWidget);
        await tester.tap(find.byTooltip('其他'));
        await tester.pumpAndSettle();
        for (final action in ['发送图片', '发送文件', '切换主题', '切换设备', '设置']) {
          expect(find.text(action), findsOneWidget);
        }
        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        expect(find.text('昵称'), findsOneWidget);
        final logs = find.byKey(const ValueKey('settings-system-log'));
        await tester.ensureVisible(logs);
        await tester.pumpAndSettle();
        await tester.tap(logs);
        await tester.pumpAndSettle();
        expect(find.text('应用启动 · 成功'), findsOneWidget);
        expect(find.text('导出 ZIP'), findsOneWidget);
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('system-log-dialog')), findsNothing);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(find.text('昵称'), findsNothing);
        await tester.tap(find.text(desktop ? '全部文件' : '文件'));
        await tester.pumpAndSettle();
        expect(find.text('还没有传输文件'), findsOneWidget);
        if (!desktop) {
          expect(find.byType(GlassBar), findsOneWidget);
          final start = tester.getCenter(
            find.descendant(
              of: find.byType(GlassBar),
              matching: find.text('文件'),
            ),
          );
          final end = tester.getCenter(find.text('收藏'));
          await tester.dragFrom(start, end - start);
          await tester.pumpAndSettle();
          expect(find.text('还没有收藏消息'), findsOneWidget);
          await tester.tap(find.text('同频'));
          await tester.pumpAndSettle();
          expect(find.text('连接电脑'), findsOneWidget);

          controller.floating = false;
          await tester.pumpWidget(
            AirSubApp(
              key: UniqueKey(),
              controller: controller,
              autoStart: false,
            ),
          );
          await tester.pumpAndSettle();
          final firstTab = find.descendant(
            of: find.byType(NavigationBar),
            matching: find.text('同频'),
          );
          expect(firstTab, findsOneWidget);
          await tester.tap(find.text('文件'));
          await tester.pumpAndSettle();
          await tester.tap(firstTab);
          await tester.pumpAndSettle();
          expect(find.text('连接电脑'), findsOneWidget);
          await tester.tap(find.text('文件'));
          await tester.pumpAndSettle();
        }
        tester.view.physicalSize = const Size(360, 592);
        await tester.pumpAndSettle();
        expect(find.text('还没有传输文件'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await controller.shutdown();
          await home!.delete(recursive: true);
        });
      },
    );
  }

  testWidgets('Paired composer has no inner focus border in either theme', (
    tester,
  ) async {
    late Directory temp;
    late TransferController desktop, handset;
    await tester.runAsync(() async {
      temp = await Directory.systemTemp.createTemp('airsub-ui-');
      Future<TransferController> create(String side, int port) async {
        final dir = Directory('${temp.path}/$side');
        final c = TransferController(
          desktop: side == 'pc',
          home: dir,
          inbox: dir,
          library: await Library.open(dir),
          loopback: true,
          testPort: port,
        );
        await c.init();
        await c.start();
        return c;
      }

      desktop = await create('pc', 0);
      handset = await create('phone', desktop.link.port);
      await handset.link.connect('127.0.0.1');
      Future<void> until(bool Function() ready) async {
        for (int i = 0; i < 200; i++) {
          if (ready()) return;
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
        fail('Connection timeout');
      }

      await until(() => desktop.link.code != null && handset.link.code != null);
      expect(desktop.link.code, handset.link.code);
      await desktop.link.confirm();
      await handset.link.confirm();
      await until(() => desktop.link.online && handset.link.online);
    });
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final c in [desktop, handset]) {
      tester.view.physicalSize = c.desktop
          ? const Size(1444, 861)
          : const Size(390, 780);
      for (final brightness in [Brightness.light, Brightness.dark]) {
        tester.binding.platformDispatcher.platformBrightnessTestValue =
            brightness;
        await tester.pumpWidget(
          AirSubApp(key: UniqueKey(), controller: c, autoStart: false),
        );
        await tester.pumpAndSettle();
        final input = find.byType(TextField);
        expect(input, findsOneWidget);
        await tester.tap(input);
        await tester.pump(const Duration(milliseconds: 280));
        final editor = tester.widget<TextField>(input);
        expect(editor.focusNode!.hasFocus, isTrue);
        expect(editor.decoration!.focusedBorder, InputBorder.none);
        expect(editor.decoration!.enabledBorder, InputBorder.none);
        expect(tester.takeException(), isNull);
      }
    }
    tester.binding.platformDispatcher.clearPlatformBrightnessTestValue();
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await desktop.shutdown();
      await handset.shutdown();
      await temp.delete(recursive: true);
    });
  });
}
