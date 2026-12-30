import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/app_version.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/data/system_log.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _ProfileStore extends Fake implements Library {
  Map<String, Object?> values = {};

  @override
  Future<Map<String, Object?>> prefs() async => Map.of(values);
  @override
  Future<void> writePrefs(Map<String, Object?> settings) async {
    values = Map.of(settings);
  }

  @override
  Future<List<Entry>> read() async => [];
  @override
  Future<List<Receipt>> pendingReceipts() async => [];
  @override
  Future<void> close() async {}
}

// A centered crop is blue. Dragging the image all the way right after zooming
// in should produce an opaque red square, even at its edges.
Future<void> _writeWidePhoto(File file) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
    ..drawColor(const Color(0xff0000ff), BlendMode.src)
    ..drawRect(
      const Rect.fromLTWH(0, 0, 100, 200),
      Paint()..color = const Color(0xffff0000),
    );
  final picture = recorder.endRecording();
  final image = await picture.toImage(400, 200);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  await file.writeAsBytes(bytes!.buffer.asUint8List());
}

Future<void> _expectRedCrop(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final pixels = (await image.toByteData())!;
  image.dispose();
  codec.dispose();
  for (final offset in [0, 4 * (96 * 192 + 96), pixels.lengthInBytes - 4]) {
    expect(pixels.getUint32(offset), 0xff0000ff);
  }
}

void main() {
  test('设置显示的版本号与构建版本一致', () {
    final manifest = File('pubspec.yaml').readAsLinesSync();
    expect(manifest, contains('version: $appBuildVersion'));
    expect(appBuildVersion.split('+').first, appVersion);
  });

  for (final desktop in [true, false]) {
    final platform = desktop ? TargetPlatform.windows : TargetPlatform.android;
    testWidgets('${platform.name} 定期清空选项、日期预览和取消保存', (tester) async {
      final dir = Directory.systemTemp.createTempSync('airsub-clean-ui-');
      final store = _ProfileStore();
      final c = TransferController(
        desktop: desktop,
        home: dir,
        inbox: dir,
        library: store,
        loopback: true,
        testPort: 0,
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = desktop
          ? const Size(1460, 900)
          : const Size(320, 680);
      addTearDown(tester.view.reset);
      try {
        await tester.runAsync(c.init);
        await tester.pumpWidget(AirSubApp(controller: c, autoStart: false));
        await tester.pumpAndSettle();
        Future<void> tap(Finder f) async {
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        Future<void> choose() async {
          await tap(find.byTooltip('更多'));
          await tap(find.text('设置'));
          expect(find.text('当前版本  v$appVersion'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('settings-version')).hitTestable(),
            findsOneWidget,
          );
          await tap(find.byKey(const ValueKey('periodic-cleanup')));
        }

        await choose();
        for (final days in [7, 10, 20]) {
          await tap(find.byKey(ValueKey('cleanup-option-$days')));
          expect(find.byKey(const ValueKey('next-cleanup')), findsOneWidget);
        }
        await tap(find.byKey(const ValueKey('cleanup-confirm')));
        await tap(find.text('取消'));
        expect(c.clearEveryDays, 0);
        await choose();
        await tap(find.byKey(const ValueKey('cleanup-option--1')));
        final field = find.byKey(const ValueKey('cleanup-days'));
        final done = find.byKey(const ValueKey('cleanup-confirm'));
        await tester.enterText(field, '729');
        await tester.pumpAndSettle();
        expect(tester.widget<FilledButton>(done).onPressed, isNull);
        await tester.enterText(field, '19');
        await tester.pumpAndSettle();
        await tap(done);
        await tap(find.text('保存'));
        expect(c.clearEveryDays, 19);
        expect(store.values['clearEveryDays'], 19);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await c.shutdown();
        c.dispose();
        dir.deleteSync();
      }
    }, variant: TargetPlatformVariant.only(platform));
    testWidgets(
      '${platform.name} profile previews, cancels, persists and resets to the device',
      (tester) async {
        final store = _ProfileStore();
        final source = File('assets/avatar.png').absolute;
        var selected = source;
        final original = source.readAsBytesSync();
        final home = Directory.systemTemp.createTempSync('airsub-profile-');
        addTearDown(home.deleteSync);
        var device = desktop ? 'AirSub PC' : 'AirSub Phone';
        var pickerCancelled = false;
        final picked = <MethodCall>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(PlatformBridge.channel, (
          call,
        ) async {
          if (call.method == 'deviceName') return device;
          if (call.method == 'pickFiles') {
            picked.add(call);
            return pickerCancelled ? <String>[] : [selected.path];
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
        );
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = desktop
            ? const Size(1180, 800)
            : const Size(360, 640);
        addTearDown(tester.view.reset);

        Future<TransferController> launch() async {
          final controller = TransferController(
            desktop: desktop,
            home: home,
            inbox: home,
            library: store,
            systemLog: SystemLog(home, memoryOnly: true),
          );
          await tester.runAsync(controller.init);
          await tester.pumpWidget(
            AirSubApp(controller: controller, autoStart: false),
          );
          await tester.pumpAndSettle();
          return controller;
        }

        Future<void> close(TransferController controller) async {
          await tester.pumpWidget(const SizedBox());
          await controller.shutdown();
          controller.dispose();
        }

        final nickname = find.byKey(const ValueKey('profile-nickname'));
        final avatar = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(ProfileAvatar),
        );
        Uint8List? preview() => tester.widget<ProfileAvatar>(avatar).bytes;
        void expectRoundedAvatar() {
          final box = tester.widget<Container>(
            find.descendant(of: avatar, matching: find.byType(Container)),
          );
          final decoration = box.decoration! as BoxDecoration;
          expect(box.clipBehavior, Clip.antiAlias);
          expect(decoration.shape, BoxShape.rectangle);
          final corners = decoration.borderRadius! as BorderRadius;
          expect(corners.topLeft.x, allOf(greaterThan(0), lessThan(32)));
        }

        TextField field() => tester.widget<TextField>(
          find.descendant(of: nickname, matching: find.byType(TextField)),
        );
        Future<void> tap(Finder control) async {
          await tester.tap(control);
          await tester.pumpAndSettle();
        }

        Future<void> settings() async {
          await tap(find.byTooltip('更多'));
          await tap(find.text('设置'));
          expect(field().decoration!.hintText, device);
        }

        final crop = find.byKey(const ValueKey('avatar-crop'));
        final processing = find.text('正在处理…');
        Future<void> waitForImage() async {
          // Filesystem reads and the engine PNG codec use real asynchronous
          // tasks. Let them run, flushing the fake clock between completions.
          for (
            var i = 0;
            i < 200 &&
                processing.evaluate().isNotEmpty &&
                crop.evaluate().isEmpty;
            i++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump(const Duration(milliseconds: 16));
          }
          await tester.pumpAndSettle();
        }

        Future<void> choose() async {
          final count = picked.length;
          await tester.tap(find.byKey(const ValueKey('profile-pick')));
          await tester.pump();
          await waitForImage();
          expect(picked, hasLength(count + 1));
          expect(picked.last.arguments['images'], isTrue);
          expect(crop, pickerCancelled ? findsNothing : findsOneWidget);
        }

        Future<void> finishCrop() async {
          await tap(find.text('完成').hitTestable());
          await waitForImage();
          expect(processing, findsNothing);
          expect(crop, findsNothing);
        }

        Future<void> reset() async {
          await tap(find.text('恢复默认'));
          await tap(find.byTooltip('恢复设备名'));
          expect(field().controller!.text, isEmpty);
          expect(preview(), isNull);
        }

        final controller = await launch();
        expect(controller.name, device);
        await settings();
        expect(preview(), isNull);
        expectRoundedAvatar();
        expect(field().controller!.text, isEmpty);
        await tester.enterText(nickname, '1234567890123456789012345');
        expect(field().controller!.text.length, 24);
        await choose();
        expect(preview(), isNull);
        await finishCrop();
        expect(preview(), isNotNull);
        expect(controller.avatar, isNull);
        expect(controller.nickname, isEmpty);
        await tap(find.text('取消'));
        expect(controller.name, device);
        expect(store.values['avatar'], isNull);

        await settings();
        expect(preview(), isNull);
        await tester.enterText(nickname, '  小城记  ');
        final wide = File('${home.path}/wide.png');
        addTearDown(wide.deleteSync);
        await tester.runAsync(() => _writeWidePhoto(wide));
        selected = wide;
        await choose();
        final slider = find.byType(Slider).hitTestable();
        double zoom() => tester.widget<Slider>(slider).value;
        final center = tester.getCenter(crop);
        if (desktop) {
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position: center,
              scrollDelta: const Offset(0, -120),
            ),
          );
        } else {
          final left = await tester.startGesture(center - const Offset(30, 0));
          final right = await tester.startGesture(center + const Offset(30, 0));
          for (var i = 0; i < 4; i++) {
            await left.moveBy(const Offset(-15, 0));
            await right.moveBy(const Offset(15, 0));
            await tester.pump();
          }
          await left.up();
          await right.up();
        }
        await tester.pumpAndSettle();
        expect(zoom(), greaterThan(1));
        await tap(find.text('重置'));
        expect(zoom(), 1);
        await tap(slider);
        expect(zoom(), greaterThan(2));
        await tester.drag(crop, const Offset(1800, 200));
        await tester.pumpAndSettle();
        if (!desktop) {
          tester.view.physicalSize = const Size(640, 360);
          await tester.pumpAndSettle();
          expect(crop.hitTestable(), findsOneWidget);
        }
        await finishCrop();
        if (!desktop) {
          tester.view.physicalSize = const Size(360, 640);
          await tester.pumpAndSettle();
        }
        final png = preview()!;
        expectRoundedAvatar();
        final header = ByteData.sublistView(png);
        expect(header.getUint32(0), 0x89504e47);
        expect(header.getUint32(16), 192);
        expect(header.getUint32(20), 192);
        await tester.runAsync(() => _expectRedCrop(png));
        expect(controller.avatar, isNull);
        expect(png, isNot(orderedEquals(original)));
        await tap(find.text('保存'));
        expect(controller.name, '小城记');
        expect(controller.avatar, orderedEquals(png));
        expect(store.values['nickname'], '小城记');
        expect(store.values['avatar'], base64Encode(png));
        await close(controller);

        device = '新设备名';
        final reopened = await launch();
        expect(reopened.name, '小城记');
        await settings();
        expect(field().controller!.text, '小城记');
        expect(preview(), orderedEquals(png));
        await choose();
        await tap(find.text('取消').hitTestable());
        expect(crop, findsNothing);
        expect(preview(), orderedEquals(png));
        pickerCancelled = true;
        await choose();
        expect(preview(), orderedEquals(png));
        await reset();
        await tap(find.text('取消'));
        expect(reopened.avatar, orderedEquals(png));
        expect(reopened.name, '小城记');

        await settings();
        await reset();
        await tap(find.text('保存'));
        expect(reopened.avatar, isNull);
        expect(reopened.name, device);
        expect(store.values['nickname'], isEmpty);
        expect(store.values, isNot(contains('avatar')));
        expect(source.readAsBytesSync(), orderedEquals(original));
        await close(reopened);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }
}
