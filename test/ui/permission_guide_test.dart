import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late Map<String, bool> permissions;
  late List<String> calls;
  (bool, bool)? choice;
  bool allow = true;

  Future<void> start(
    WidgetTester t, {
    Size size = const Size(390, 844),
    bool ios = false,
    bool review = false,
    bool dark = false,
    Map<String, bool> initial = const {},
  }) async {
    permissions = {
      'cameraAvailable': true,
      'camera': false,
      'notifications': false,
      if (ios) ...{
        'cameraDenied': false,
        'notificationsDenied': false,
      } else ...{
        'networkRuntime': true,
        'network': false,
        'notificationRuntime': true,
        'batteryExempt': false,
        'backgroundRestricted': false,
      },
      ...initial,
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
          if (ios) return allow;
          return permissions['network'] = allow;
        case 'requestCameraPermission':
          if (ios) permissions['cameraDenied'] = !allow;
          return permissions['camera'] = allow;
        case 'requestPermission':
          if (ios) permissions['notificationsDenied'] = !allow;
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
        theme: makeTheme(dark),
        home: MobilePermissionGuide(
          ios: ios,
          review: review,
          notifications: true,
          keepConnected: ios,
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
    expect(find.text('连接设备'), findsOneWidget);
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

  final apple = TargetPlatformVariant.only(TargetPlatform.iOS);
  testWidgets('iOS 跳过两页时只读取系统授权，不自动申请或开启常驻', (t) async {
    await start(t, ios: true);
    expect(find.byKey(const ValueKey('ios-permission-guide')), findsOneWidget);
    expect(find.text('本地网络'), findsOneWidget);
    expect(find.text('按需选择'), findsOneWidget);
    expect(find.text('请求'), findsOneWidget);
    expect(find.text('已允许'), findsNothing);
    await tap(t, 'skip');
    expect(choice, (false, false));
    expect(calls, ['permissionStatus']);
  }, variant: apple);

  testWidgets('iOS 无可用网络时可重试，已尝试请求不冒充系统授权，设置返回只读刷新', (t) async {
    await start(t, ios: true);
    allow = false;
    await tap(t, 'network');
    expect(find.textContaining('连接 Wi-Fi 后重试'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('已允许'), findsNothing);
    expect(find.textContaining('拒绝'), findsNothing);
    allow = true;
    await tap(t, 'network');
    expect(find.textContaining('核对「本地网络」'), findsOneWidget);
    expect(find.byKey(const ValueKey('guide-network')), findsNothing);
    expect(find.text('已允许'), findsNothing);
    await tap(t, 'network-settings');
    expect(calls.last, 'appPermissions');
    await resume(t);
    expect(calls.last, 'permissionStatus');
    expect(find.textContaining('核对「本地网络」'), findsOneWidget);
    expect(find.text('已允许'), findsNothing);
    await tap(t, 'next');
    await tap(t, 'next');
    expect(choice, (false, false));
    expect(calls.where((m) => m.startsWith('request')), [
      'requestNetworkPermission',
      'requestNetworkPermission',
    ]);
  }, variant: apple);

  testWidgets('iOS 拒绝相机和通知后改为系统设置，回到应用时同步，通知仍可关闭', (t) async {
    await start(t, ios: true);
    allow = false;
    await tap(t, 'camera');
    expect(find.text('去设置'), findsOneWidget);
    await tap(t, 'camera');
    expect(calls.last, 'appPermissions');
    permissions.addAll({'camera': true, 'cameraDenied': false});
    await resume(t);
    expect(find.text('已允许'), findsOneWidget);
    await tap(t, 'next');
    expect(find.textContaining('系统可能暂停同频'), findsOneWidget);
    expect(find.text('后台保持连接'), findsNothing);
    expect(find.text('后台用电'), findsNothing);
    expect(find.byKey(const ValueKey('guide-resident')), findsNothing);
    expect(find.byKey(const ValueKey('guide-power')), findsNothing);
    await tap(t, 'notifications');
    expect(find.text('去设置'), findsOneWidget);
    await tap(t, 'notifications');
    expect(calls.last, 'notificationSettings');
    permissions.addAll({'notifications': true, 'notificationsDenied': false});
    await resume(t);
    await tap(t, 'notification-switch');
    await tap(t, 'next');
    expect(choice, (false, false));
    expect(calls.where((m) => m.startsWith('request')), [
      'requestCameraPermission',
      'requestPermission',
    ]);
  }, variant: apple);

  testWidgets('iOS 重新进入引导尊重系统拒绝状态，iPad 横屏可核对权限并返回设置', (t) async {
    await start(
      t,
      ios: true,
      review: true,
      dark: true,
      size: const Size(1194, 834),
      initial: const {'cameraDenied': true, 'notificationsDenied': true},
    );
    expect(find.text('取消'), findsOneWidget);
    await tap(t, 'network-settings');
    expect(calls.last, 'appPermissions');
    await resume(t);
    await tap(t, 'camera');
    expect(calls.last, 'appPermissions');
    await resume(t);
    await tap(t, 'next');
    expect(find.text('完成'), findsOneWidget);
    await tap(t, 'notifications');
    expect(calls.last, 'notificationSettings');
    permissions.addAll({'notifications': true, 'notificationsDenied': false});
    t.view.physicalSize = const Size(834, 1194);
    await resume(t);
    await tap(t, 'next');
    expect(choice, (true, false));
    expect(calls.where((m) => m.startsWith('request')), isEmpty);
  }, variant: apple);

  testWidgets('iOS 无相机和 2 倍文字可跳过扫码，窄屏与横屏保留页面和通知选择', (t) async {
    t.binding.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.binding.platformDispatcher.clearTextScaleFactorTestValue);
    await start(
      t,
      ios: true,
      size: const Size(320, 568),
      initial: const {'cameraAvailable': false},
    );
    expect(find.text('不可用'), findsOneWidget);
    expect(find.byKey(const ValueKey('guide-camera')), findsNothing);
    await tap(t, 'next');
    t.view.physicalSize = const Size(740, 320);
    await t.pumpAndSettle();
    expect(find.text('接收消息'), findsOneWidget);
    await tap(t, 'notifications');
    await t.tap(find.byTooltip('上一步'));
    await t.pumpAndSettle();
    expect(find.text('连接设备'), findsOneWidget);
    await tap(t, 'next');
    await tap(t, 'next');
    expect(choice, (true, false));
    expect(calls.where((m) => m.startsWith('request')), ['requestPermission']);
  }, variant: apple);
}
