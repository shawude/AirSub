import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late Map<String, bool> permissions;
  late List<String> calls;
  (bool, bool)? choice;
  bool allow = true;

  Future<void> start(WidgetTester t, {Size size = const Size(390, 844)}) async {
    permissions = {
      'networkRuntime': true,
      'network': false,
      'cameraAvailable': true,
      'camera': false,
      'notificationRuntime': true,
      'notifications': false,
      'batteryExempt': false,
      'backgroundRestricted': false,
    };
    calls = [];
    choice = null;
    allow = true;
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'permissionStatus':
          return Map.of(permissions);
        case 'requestNetworkPermission':
          return permissions['network'] = allow;
        case 'requestCameraPermission':
          return permissions['camera'] = allow;
        case 'requestPermission':
          return permissions['notifications'] = allow;
        case 'appPermissions':
        case 'notificationSettings':
          return true;
        default:
          throw StateError('Unexpected call ${call.method}');
      }
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
    );
    await t.pumpWidget(
      MaterialApp(
        theme: makeTheme(false),
        home: AndroidPermissionGuide(
          notifications: true,
          keepConnected: false,
          onFinish: (notify, keep) async => choice = (notify, keep),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String name) async {
    final button = find.byKey(ValueKey('guide-$name'));
    await t.ensureVisible(button);
    await t.tap(button);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  Future<void> resume(WidgetTester t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
  }

  testWidgets('首次进入只检查授权，跳过不会申请权限或启用常驻', (t) async {
    await start(t);
    expect(calls, ['permissionStatus']);
    expect(find.text('按需选择'), findsOneWidget);
    await tap(t, 'skip');
    expect(choice, (false, false));
    expect(calls.where((method) => method.startsWith('request')), isEmpty);
  });

  testWidgets('逐项授权后反映真实状态，系统返回可退到上一步', (t) async {
    await start(t);
    await tap(t, 'network');
    await tap(t, 'camera');
    expect(find.text('已允许'), findsNWidgets(2));
    await tap(t, 'next');
    await tap(t, 'notifications');
    expect(
      t.widget<Switch>(find.byKey(const ValueKey('guide-resident'))).value,
      isFalse,
    );
    await tap(t, 'resident');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('连接电脑'), findsOneWidget);
    await tap(t, 'next');
    await tap(t, 'next');
    expect(choice, (true, true));
    expect(calls.where((method) => method.startsWith('request')), [
      'requestNetworkPermission',
      'requestCameraPermission',
      'requestPermission',
    ]);
  });

  testWidgets('拒绝后不自动重弹，系统设置返回后刷新；关闭系统通知会关闭常驻', (t) async {
    await start(t);
    allow = false;
    await tap(t, 'network');
    expect(find.text('去设置'), findsOneWidget);
    await tap(t, 'network');
    expect(calls.last, 'appPermissions');
    permissions['network'] = true;
    await resume(t);
    expect(find.text('已允许'), findsOneWidget);
    await tap(t, 'next');
    await tap(t, 'resident');
    expect(find.text('去设置'), findsOneWidget);
    expect(
      t.widget<Switch>(find.byKey(const ValueKey('guide-resident'))).value,
      isFalse,
    );
    await tap(t, 'notifications');
    expect(calls.last, 'notificationSettings');
    permissions['notifications'] = true;
    await resume(t);
    await tap(t, 'resident');
    await tap(t, 'power');
    expect(calls.last, 'appPermissions');
    permissions['notifications'] = false;
    await resume(t);
    await tap(t, 'next');
    expect(choice, (false, false));
    expect(calls.where((m) => m.startsWith('request')), [
      'requestNetworkPermission',
      'requestPermission',
    ]);
  });

  testWidgets('从常驻开关进入系统设置后只在允许通知时恢复开启', (t) async {
    await start(t);
    await tap(t, 'next');
    allow = false;
    await tap(t, 'resident');
    await tap(t, 'resident');
    expect(calls.last, 'notificationSettings');
    await resume(t);
    final resident = find.byKey(const ValueKey('guide-resident'));
    expect(t.widget<Switch>(resident).value, isFalse);
    await tap(t, 'resident');
    permissions['notifications'] = true;
    await resume(t);
    expect(t.widget<Switch>(resident).value, isTrue);
    await tap(t, 'notification-switch');
    await tap(t, 'next');
    expect(choice, (false, true));
  });

  testWidgets('旧系统、无相机、小屏和大字体不出现无效授权入口', (t) async {
    t.binding.platformDispatcher.textScaleFactorTestValue = 1.55;
    addTearDown(t.binding.platformDispatcher.clearTextScaleFactorTestValue);
    await start(t, size: const Size(320, 568));
    permissions.addAll({
      'networkRuntime': false,
      'network': true,
      'cameraAvailable': false,
      'notificationRuntime': false,
    });
    await resume(t);
    expect(find.byKey(const ValueKey('guide-camera')), findsNothing);
    expect(find.byKey(const ValueKey('guide-network')), findsNothing);
    expect(find.text('不可用'), findsOneWidget);
    await tap(t, 'next');
    await tap(t, 'notifications');
    expect(calls.last, 'notificationSettings');
    t.view.physicalSize = const Size(740, 320);
    await t.pumpAndSettle();
    await tap(t, 'next');
    expect(choice, (false, false));
  });
}
