import 'dart:async';
import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('旧版自动保存的特效改为手动启用，之后尊重用户选择', () async {
    final root = Directory.systemTemp.createTempSync('airsub-effects-');
    Future<TransferController> open() async {
      final c = TransferController(
        desktop: false,
        home: root,
        inbox: root,
        loopback: true,
        library: await Library.open(root),
      );
      await c.init();
      return c;
    }

    try {
      var c = await open();
      expect(c.floating && c.blur && !c.liquid && !c.tilt, isTrue);
      await c.shutdown();
      final old = await Library.open(root);
      await old.writePrefs({'liquid': true, 'tilt': true, 'nickname': '自定义手机'});
      await old.close();
      c = await open();
      expect(c.liquid || c.tilt, isFalse);
      expect(c.name, '自定义手机');
      c.liquid = c.tilt = true;
      await c.shutdown();
      c = await open();
      expect(c.liquid && c.tilt, isTrue);
      await c.shutdown();
    } finally {
      await root.delete(recursive: true);
    }
  });

  testWidgets('电脑二维码、手机发现、扫码取消和一次确认', (t) async {
    final temp = Directory.systemTemp.createTempSync('airsub-pairing-');
    late TransferController pc, phone;
    Future<void> until(bool Function() ready) async {
      for (int i = 0; i < 150 && !ready(); i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(
        ready(),
        isTrue,
        reason:
            'pc=${pc.link.devices.length} phone=${phone.link.devices.length} ${pc.link.error} ${phone.link.error} ${phone.link.connecting}',
      );
    }

    await t.runAsync(() async {
      Future<TransferController> start(bool host, int port) async {
        final d = Directory('${temp.path}/$host');
        final c = TransferController(
          desktop: host,
          home: d,
          inbox: d,
          loopback: true,
          testPort: port,
          library: await Library.open(d),
        );
        await c.init();
        await c.start();
        return c;
      }

      pc = await start(true, 0);
      phone = await start(false, pc.link.port);
      expect(pc.link.running, isTrue, reason: pc.link.error);
      expect(phone.link.running, isTrue, reason: phone.link.error);
      for (
        int i = 0;
        i < 60 && (phone.link.devices.isEmpty || pc.link.devices.isEmpty);
        i++
      ) {
        if (i % 10 == 0) phone.link.discover();
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    });
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Future<void> render(TransferController c, Size size) async {
      t.view.physicalSize = size;
      await t.pumpWidget(
        AirSubApp(key: UniqueKey(), controller: c, autoStart: false),
      );
      await t.pumpAndSettle();
    }

    final messenger = t.binding.defaultBinaryMessenger;
    String? scanned;
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
      if (call.method == 'scanPairingCode') return scanned;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
    );
    await until(
      () => phone.link.devices.isNotEmpty && pc.link.devices.isNotEmpty,
    );
    await render(pc, const Size(1460, 900));
    expect(find.byKey(const ValueKey('pair-qr')), findsOneWidget);
    expect(find.text('邀请配对'), findsOneWidget);
    final initial = pc.link.pairingQr;
    expect(find.byTooltip('复制地址'), findsOneWidget);
    await t.tap(find.text('刷新二维码'));
    await t.pumpAndSettle();
    expect(pc.link.pairingQr, isNot(initial));
    await render(pc, const Size(820, 620));
    expect(find.byKey(const ValueKey('pair-qr')), findsOneWidget);
    await render(phone, const Size(360, 754));
    expect(find.text('扫码配对'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('附近的电脑'), findsOneWidget);
    await t.tap(find.text('手动输入地址'));
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    await t.tap(find.text('扫码配对'));
    await t.pumpAndSettle();
    expect(phone.link.connecting, isFalse);
    scanned = 'not a valid code';
    await t.tap(find.text('扫码配对'));
    await t.pumpAndSettle();
    expect(find.text('扫码配对未完成'), findsOneWidget);
    expect(phone.link.connecting, isFalse);
    await t.tap(find.text('返回'));
    await t.pumpAndSettle();
    scanned = pc.link.pairingQr;
    await t.tap(find.text('扫码配对'));
    await until(() => pc.link.qrRequest);
    await render(pc, const Size(1460, 900));
    expect(find.text('允许配对'), findsOneWidget);
    expect(find.text('相同，确认配对'), findsNothing);
    await t.tap(find.text('允许配对'));
    await until(() => phone.link.online && pc.link.online);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('pair-qr')), findsNothing);
    expect(find.byKey(const ValueKey('compose-burn')), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
    // A QR scan starts a TLS session inside the widget clock. Pump its
    // pending callbacks while disk and socket teardown use the real clock.
    bool closed = false;
    await t.runAsync(() async {
      Future<void> close() async {
        await phone.shutdown();
        await pc.shutdown();
        await temp.delete(recursive: true);
        closed = true;
      }

      unawaited(close());
    });
    await until(() => closed);
  });
}
