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
        await tester.tap(find.text(desktop ? '全部文件' : '文件'));
        await tester.pumpAndSettle();
        expect(find.text('还没有传输文件'), findsOneWidget);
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
}
