import 'dart:async';
import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/services.dart'
    show PlatformException, SystemChannels, SystemUiOverlayStyle;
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

  testWidgets('iPhone 和 iPad 提供双向扫码、手动地址和按需查找，不显示 Android 常驻', (t) async {
    final dir = Directory.systemTemp.createTempSync('airsub-direct-');
    late TransferController c;
    await t.runAsync(() async {
      c = TransferController(
        desktop: false,
        ios: true,
        loopback: true,
        home: dir,
        inbox: dir,
        library: await Library.open(dir),
      );
      await c.init();
      await c.start();
      await c.chooseBackground(true);
    });
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    addTearDown(() async {
      await t.pumpWidget(const SizedBox.shrink());
      await t.runAsync(() async {
        await c.shutdown();
        await dir.delete(recursive: true);
      });
    });
    expect(c.link.running, isTrue);
    expect(c.link.discoveryReady, isFalse);
    expect(c.keepConnected, isFalse);
    for (final size in const [
      Size(375, 667),
      Size(844, 390),
      Size(834, 1194),
      Size(393, 852),
    ]) {
      t.view.physicalSize = size;
      await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('扫码配对'), findsOneWidget);
      expect(find.text('手动输入地址'), findsOneWidget);
      expect(find.text('连接设备'), findsOneWidget);
      expect(find.text('本机 IP  127.0.0.1'), findsOneWidget);
      expect(find.text('附近设备'), findsOneWidget);
      expect(find.text('查找'), findsOneWidget);
      expect(find.text('我的二维码'), findsOneWidget);
      expect(find.textContaining('自动发现暂不可用'), findsNothing);
    }
    final system = t.binding.platformDispatcher;
    addTearDown(system.clearTextScaleFactorTestValue);
    system.textScaleFactorTestValue = 1.8;
    await t.pumpAndSettle();
    expect(find.text('本机 IP  127.0.0.1').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
    system.clearTextScaleFactorTestValue();
    addTearDown(system.clearPlatformBrightnessTestValue);
    for (final brightness in [Brightness.dark, Brightness.light]) {
      system.platformBrightnessTestValue = brightness;
      await t.pumpAndSettle();
      final bar = t.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find.byKey(const ValueKey('ios-status-bar')),
      );
      expect(bar.value.statusBarBrightness, brightness);
    }
    final messenger = t.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await t.tap(find.byKey(const ValueKey('pair-local-ip')));
    await t.pumpAndSettle();
    expect(copied, '127.0.0.1');
    await t.tap(find.byKey(const ValueKey('show-my-code')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('pair-qr')), findsOneWidget);
    expect(find.text('127.0.0.1'), findsOneWidget);
    final old = c.link.pairingQr;
    await t.tap(find.text('刷新二维码'));
    await t.pumpAndSettle();
    expect(c.link.pairingQr, isNot(old));
    await t.tap(find.text('关闭'));
    await t.pumpAndSettle();
    await t.tap(find.text('查找'));
    await t.pumpAndSettle();
    expect(c.link.nearbyEnabled, isTrue);
    expect(find.byTooltip('重新查找'), findsOneWidget);
    var opened = false;
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
      if (call.method == 'scanPairingCode') {
        throw PlatformException(code: 'camera-denied');
      }
      if (call.method == 'appPermissions') return opened = true;
      if (call.method == 'permissionStatus') {
        return {
          'cameraAvailable': true,
          'cameraDenied': true,
          'notifications': false,
        };
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
    );
    await t.tap(find.text('扫码配对'));
    await t.pumpAndSettle();
    expect(find.text('相机访问已关闭'), findsOneWidget);
    await t.tap(find.text('打开设置'));
    await t.pumpAndSettle();
    expect(find.text('相机访问已关闭'), findsNothing);
    expect(opened, isTrue);
    await t.tap(find.text('手动输入地址'));
    await t.pumpAndSettle();
    expect(
      t.widget<TextField>(find.byType(TextField)).keyboardType,
      TextInputType.url,
    );
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('更多'));
    await t.pumpAndSettle();
    await t.tap(find.text('设置'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('keep-connected')), findsNothing);
    expect(find.text('系统通知设置'), findsOneWidget);
    final permissions = find.byKey(const ValueKey('permission-guide-settings'));
    await t.ensureVisible(permissions);
    await t.pumpAndSettle();
    await t.tap(permissions);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('ios-permission-guide')), findsOneWidget);
    expect(find.text('本地网络'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('guide-skip')));
    await t.pumpAndSettle();
    expect(find.text('系统通知设置'), findsOneWidget);
    expect(t.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('电脑点选附近手机、手动拒绝、扫码取消和一次确认', (t) async {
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
          testPeerPort: port == 0 ? null : port,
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
    expect(find.text('附近设备'), findsOneWidget);
    expect(find.text('手动输入地址'), findsOneWidget);
    expect(find.byTooltip('重新查找'), findsOneWidget);
    final initial = pc.link.pairingQr;
    expect(find.byTooltip('复制地址'), findsOneWidget);
    expect(find.text('本机 IP  127.0.0.1'), findsOneWidget);
    await t.tap(find.text('刷新二维码'));
    await t.pumpAndSettle();
    expect(pc.link.pairingQr, isNot(initial));
    final nearbyPhone = find.widgetWithText(ListTile, phone.name);
    await t.ensureVisible(nearbyPhone);
    await t.tap(nearbyPhone);
    await until(() => pc.link.pendingApproval && phone.link.pendingApproval);
    await t.pumpAndSettle();
    expect(pc.link.code, phone.link.code);
    expect(find.byType(PairingComparison), findsOneWidget);
    await t.tap(find.text('拒绝'));
    await until(() => !phone.link.connecting && !pc.link.connecting);
    await t.pumpAndSettle();
    expect(pc.link.paired || phone.link.paired, isFalse);
    await render(pc, const Size(820, 620));
    expect(find.byKey(const ValueKey('pair-qr')), findsOneWidget);
    phone.canScanPairingCode = false;
    await render(phone, const Size(360, 754));
    expect(find.text('扫码配对'), findsNothing);
    expect(find.text('本机 IP  127.0.0.1').hitTestable(), findsOneWidget);
    expect(find.text('手动输入地址'), findsOneWidget);
    expect(find.text('附近设备'), findsOneWidget);
    // A manual request can arrive while this phone is showing its QR.
    // It must reveal the comparison, never grant a scan-style approval.
    await t.tap(find.byKey(const ValueKey('show-my-code')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('pair-qr')), findsOneWidget);
    await t.runAsync(() => pc.link.connect('127.0.0.1'));
    await until(() => pc.link.code != null && phone.link.code != null);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('pair-qr')), findsNothing);
    expect(find.text('允许配对'), findsNothing);
    expect(find.byType(PairingComparison), findsOneWidget);
    await t.tap(find.text('拒绝'));
    await until(() => !phone.link.connecting && !pc.link.connecting);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('manual-pair')));
    await t.pumpAndSettle();
    expect(find.text('输入设备地址'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('本机 IP  127.0.0.1'),
      ),
      findsOneWidget,
    );
    await t.enterText(find.byType(TextField), '300.1.1.1');
    await t.tap(find.text('连接'));
    await t.pumpAndSettle();
    expect(find.text('请输入另一台设备的 IPv4 地址'), findsOneWidget);
    expect(phone.link.connecting, isFalse);
    await t.enterText(find.byType(TextField), ' 127.0.0.1 ');
    await t.tap(find.text('连接'));
    await until(() => pc.link.code != null && phone.link.code != null);
    await t.pumpAndSettle();
    final comparison = find.byType(PairingComparison);
    expect(find.text('本机 IP  127.0.0.1'), findsOneWidget);
    final code = t.widget<PairingComparison>(comparison).code;
    expect(find.text(code), findsNothing);
    final order = t
        .widget<Semantics>(find.byKey(const ValueKey('pairing-comparison')))
        .properties
        .label;
    await render(pc, const Size(1460, 900));
    expect(t.widget<PairingComparison>(comparison).code, code);
    expect(
      t
          .widget<Semantics>(find.byKey(const ValueKey('pairing-comparison')))
          .properties
          .label,
      order,
    );
    await t.tap(find.text('相同，确认配对'));
    await t.pumpAndSettle();
    expect(pc.link.online, isFalse);
    await render(phone, const Size(360, 754));
    await t.tap(find.text('拒绝'));
    await until(() => !phone.link.connecting && !pc.link.connecting);
    await t.pumpAndSettle();
    expect(phone.link.paired || pc.link.paired, isFalse);
    expect(comparison, findsNothing);
    phone.canScanPairingCode = true;
    await render(phone, const Size(360, 754));
    expect(find.text('扫码配对'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('附近设备'), findsOneWidget);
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
    expect(comparison, findsNothing);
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
