import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/data/system_log.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Prefs extends Fake implements Library {
  Map<String, Object?> data = {};
  bool fail = false;
  @override
  Future<Map<String, Object?>> prefs() async => Map.of(data);
  @override
  Future<List<Entry>> read() async => [];
  @override
  Future<List<Receipt>> pendingReceipts() async => [];
  @override
  Future<void> writePrefs(Map<String, Object?> settings) async {
    if (fail) throw const FileSystemException();
    data = Map.of(settings);
  }

  @override
  Future<void> close() async {}
}

// Keep the real controller's profile lifecycle. No actual system prompt,
// discovery socket or automatic reconnection can escape this fixture.
class _Phone extends TransferController {
  _Phone(_Prefs prefs, Directory dir)
    : super(
        desktop: false,
        ios: true,
        home: dir,
        inbox: dir,
        library: prefs,
        systemLog: SystemLog(dir, memoryOnly: true),
      );
  int starts = 0;
  @override
  Future<void> start({bool requestNetwork = false}) async {
    starts++;
  }
}

void main() {
  for (final skip in [true, false]) {
    testWidgets('iOS 首启明确选择前不启动连接，完成后重启不再引导 skip=$skip', (t) async {
      final dir = Directory.systemTemp.createTempSync('airsub-ios-guide-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final prefs = _Prefs();
      final requests = <String>[];
      var granted = false;
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
        if (call.method.startsWith('request')) requests.add(call.method);
        switch (call.method) {
          case 'permissionStatus':
            return {'cameraAvailable': true, 'notifications': granted};
          case 'requestNetworkPermission':
            return true;
          case 'requestPermission':
            return granted = true;
          case 'deviceName':
            return '测试手机';
          default:
            return null;
        }
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.reset);

      Future<_Phone> launch() async {
        final phone = _Phone(prefs, dir);
        await t.runAsync(phone.init);
        await t.pumpWidget(AirSubApp(controller: phone));
        await t.pumpAndSettle();
        return phone;
      }

      Future<void> close(_Phone phone) async {
        await t.pumpWidget(const SizedBox.shrink());
        await phone.shutdown();
        phone.dispose();
      }

      Future<void> tap(String id) async {
        final button = find.byKey(ValueKey('guide-$id'));
        await t.ensureVisible(button);
        await t.tap(button);
        await t.pumpAndSettle();
      }

      final phone = await launch();
      expect(phone.starts, 0);
      expect(requests, isEmpty);
      expect(
        find.byKey(const ValueKey('ios-permission-guide')),
        findsOneWidget,
      );
      if (!skip) {
        await tap('network');
        await tap('next');
        await tap('notifications');
      }
      final action = skip ? 'skip' : 'next';
      prefs.fail = true;
      await tap(action);
      expect(phone.permissionGuideCompleted, isFalse);
      expect(phone.starts, 0);
      expect(find.textContaining('设置未保存'), findsOneWidget);
      prefs.fail = false;
      await tap(action);
      expect(phone.starts, 1);
      expect(phone.notifications, !skip);
      expect(phone.link.nearbyEnabled, !skip);
      expect(phone.permissionGuideCompleted, isTrue);
      expect(phone.askedForBackground || phone.keepConnected, isFalse);
      await close(phone);
      final reopened = await launch();
      expect(find.byType(MobilePermissionGuide), findsNothing);
      expect(reopened.starts, 1);
      expect(reopened.notifications, !skip);
      expect(reopened.link.nearbyEnabled, !skip);
      expect(
        requests,
        skip
            ? isEmpty
            : equals(['requestNetworkPermission', 'requestPermission']),
      );
      await close(reopened);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }
}
