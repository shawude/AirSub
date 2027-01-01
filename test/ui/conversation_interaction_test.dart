import 'dart:async';
import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/data/photo_group.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart'
    show
        SystemChannels,
        LogicalKeyboardKey,
        MethodCall,
        MethodChannel,
        PlatformException,
        StandardMethodCodec;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

Future<void> _advance(WidgetTester t, [int frames = 10]) async {
  for (var i = 0; i < frames; i++) {
    await t.pump(const Duration(milliseconds: 55));
  }
}

Future<void> _until(
  WidgetTester t,
  bool Function() ready,
  String reason,
) async {
  for (var i = 0; i < 180 && !ready(); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
    await t.pump(const Duration(milliseconds: 16));
  }
  expect(ready(), isTrue, reason: reason);
}

Future<void> _paired(
  WidgetTester t,
  Future<void> Function(TransferController, TransferController) perform,
) async {
  final temp = Directory.systemTemp.createTempSync('airsub-chat-ui-');
  late TransferController pc, phone;
  await t.runAsync(() async {
    Future<TransferController> start(
      String label,
      bool desktop,
      int port,
    ) async {
      final dir = Directory(p.join(temp.path, label));
      final client = TransferController(
        desktop: desktop,
        ios: defaultTargetPlatform == TargetPlatform.iOS,
        home: dir,
        inbox: dir,
        library: await Library.open(dir),
        loopback: true,
        testPeerPort: port == 0 ? null : port,
      );
      await client.init();
      client.name = label;
      client.link.rename(label);
      await client.start();
      return client;
    }

    pc = await start('书房电脑', true, 0);
    phone = await start('一加 13', false, pc.link.port);
    await phone.link.connectQr(pc.link.pairingQr!);
    for (var i = 0; i < 250 && !pc.link.qrRequest; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 12));
    }
    await pc.link.confirm();
    for (var i = 0; i < 250 && (!pc.link.online || !phone.link.online); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 12));
    }
    expect(pc.link.online && phone.link.online, isTrue);
    await pc.enqueueText('周末出发');
    await phone.enqueueText('我来带相机');
  });
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  try {
    // The receiver can render a message before the sender has processed its
    // delivery receipt. Only delivered messages are eligible for conversion.
    await _until(
      t,
      () => [pc, phone].every(
        (client) =>
            client.messages.length == 2 &&
            client.messages.any((e) => e.mine && e.delivery == Delivery.sent) &&
            client.messages.any((e) => !e.mine),
      ),
      '双方均收到初始消息，且各自的发送记录已确认送达',
    );
    await perform(pc, phone);
    expect(t.takeException(), isNull);
  } finally {
    await t.pumpWidget(const SizedBox.shrink());
    await _advance(t);
    var done = false;
    await t.runAsync(() async {
      Future<void> finish() async {
        await phone.shutdown();
        await pc.shutdown();
        await temp.delete(recursive: true);
        done = true;
      }

      unawaited(finish());
    });
    await _until(t, () => done, '等待双端关闭');
  }
}

void main() {
  final mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  testWidgets('手机全屏看图，长按菜单、保存、原图、收藏和转发都作用于当前项', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(375, 812);
      final messenger = t.binding.defaultBinaryMessenger;
      final host = <MethodCall>[];
      messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
        host.add(call);
        if (call.method == 'saveChatMedia' || call.method == 'shareChatMedia') {
          return true;
        }
        if (call.method == 'readChatQr') return 'https://example.org/preview';
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      final file = File('assets/avatar.png')
          .copySync(p.join(phone.home.path, '合照.png'));
      final entry = Entry(
        id: newId(),
        mine: true,
        date: DateTime.now(),
        size: file.lengthSync(),
        path: file.path,
        fileName: '合照.png',
        peerKey: phone.chatKey,
      );
      phone.messages.add(entry);
      await t.pumpWidget(AirSubApp(controller: phone, autoStart: false));
      await _advance(t);
      await t.tap(find.byKey(ValueKey('media-bubble-${entry.id}')));
      final pages = find.byKey(const ValueKey('media-pages'));
      final menu = find.byKey(const ValueKey('gallery-menu'));
      final more = find.byKey(const ValueKey('gallery-more'));
      await _until(t, () => pages.evaluate().isNotEmpty, '大图打开');
      await _advance(t);
      expect(t.getSize(pages), const Size(375, 812));
      expect(find.byKey(const ValueKey('gallery-selection')), findsNothing);
      await t.tap(find.byKey(const ValueKey('gallery-original')));
      await _advance(t);
      expect(find.text('适应屏幕'), findsOneWidget);
      await t.tap(find.text('适应屏幕'));
      await _advance(t);
      await t.tap(find.byKey(const ValueKey('gallery-save')));
      await _advance(t, 4);
      expect(host.lastWhere((op) => op.method == 'saveChatMedia').arguments, {
        'path': file.path,
        'video': false,
      });
      await t.longPress(pages);
      await _advance(t);
      expect(menu, findsOneWidget);
      expect(find.text('转发给'), findsOneWidget);
      expect(
        find.byKey(ValueKey('quick-forward-${phone.chatKey}')),
        findsOneWidget,
      );
      expect(find.text('AI处理'), findsNothing);
      await t.tap(find.byKey(const ValueKey('menu-favorite')));
      await _until(
        t,
        () => entry.star && find.text('已收藏').evaluate().isNotEmpty,
        '收藏完成',
      );
      await _advance(t);
      expect(pages, findsOneWidget);
      await t.tap(more);
      await _advance(t);
      expect(find.text('取消收藏'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('menu-qr')));
      await _advance(t);
      expect(find.text('二维码内容'), findsOneWidget);
      expect(host.any((call) => call.method == 'openFile'), isFalse);
      await t.tap(find.text('关闭'));
      await _advance(t);
      await t.tap(more);
      await _advance(t);
      await t.tap(find.byKey(const ValueKey('menu-share')));
      await _advance(t);
      expect(
        host.lastWhere((op) => op.method == 'shareChatMedia').arguments['path'],
        file.path,
      );
      await t.tap(more);
      await _advance(t);
      await t.tap(find.byKey(ValueKey('quick-forward-${phone.chatKey}')));
      await _until(
        t,
        () => find.byKey(const ValueKey('draft-media')).evaluate().isNotEmpty,
        '转发到草稿',
      );
      await _advance(t);
      expect(pages, findsNothing);
      expect(pc.messages, hasLength(2));
      expect(file.existsSync(), isTrue);
    });
  }, variant: mobile);

  testWidgets('手机查看长图可下滑退出，网格选中旧图后定位到合并照片所在的消息', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(375, 812);
      phone.messages.clear();
      final photos = <Entry>[];
      final group = newId();
      final sample = File('assets/avatar.png').absolute.path;
      for (int i = 0; i < 3; i++) {
        photos.add(
          Entry(
            id: newId(),
            mine: true,
            peerKey: phone.chatKey,
            date: DateTime(2025, 3, 2),
            path: sample,
            fileName: '相册$i.png',
            photoGroup: PhotoGroup(group, i, 3),
          ),
        );
      }
      phone.messages.addAll(photos);
      for (int i = 0; i < 76; i++) {
        phone.messages.add(
          Entry(
            id: newId(),
            mine: false,
            peerKey: phone.chatKey,
            date: DateTime.now(),
            text: '行 $i ${'测试内容 ' * (i % 7 + 1)}',
          ),
        );
      }
      final last = Entry(
        id: newId(),
        mine: true,
        peerKey: phone.chatKey,
        date: DateTime.now(),
        path: sample,
        fileName: '末张.png',
      );
      phone.messages.add(last);
      await t.pumpWidget(AirSubApp(controller: phone, autoStart: false));
      await _advance(t);
      final pages = find.byKey(const ValueKey('media-pages'));
      Future<void> open() async {
        await t.tap(find.byKey(ValueKey('media-bubble-${last.id}')));
        await _until(t, () => pages.evaluate().isNotEmpty, '末张照片');
        await _advance(t);
      }

      await open();
      await t.drag(pages, const Offset(0, 180));
      await _advance(t);
      expect(pages, findsNothing);
      await open();
      await t.tap(find.byKey(const ValueKey('gallery-grid')));
      await _advance(t);
      expect(find.text('2025年3月'), findsOneWidget);
      await t.tap(find.byKey(ValueKey('media-grid-${photos[2].id}')));
      await _advance(t);
      expect(find.text('3 / 4'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('gallery-more')));
      await _advance(t);
      await t.tap(find.byKey(const ValueKey('menu-locate')));
      await _until(
        t,
        () => find
            .byKey(const ValueKey('gallery-location'))
            .hitTestable()
            .evaluate()
            .isNotEmpty,
        '定位旧图',
      );
      await _advance(t, 6);
      expect(
        find.byKey(ValueKey('album-photo-${photos[2].id}')).hitTestable(),
        findsOneWidget,
      );
      await _advance(t, 30);
      expect(pages, findsNothing);
    });
  }, variant: mobile);

  testWidgets('手机标注另存副本，原图不变，取消菜单不发送内容', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(360, 790);
      final file = File('assets/avatar.png')
          .copySync(p.join(phone.home.path, '原图.png'));
      final original = file.readAsBytesSync();
      final entry = Entry(
        id: newId(),
        mine: true,
        date: DateTime.now(),
        fileName: '原图.png',
        path: file.path,
        peerKey: phone.chatKey,
      );
      phone.messages.add(entry);
      final messenger = t.binding.defaultBinaryMessenger;
      String? copy;
      messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
        if (call.method == 'saveChatMedia') {
          copy = call.arguments['path'] as String;
          expect(copy, isNot(file.path));
          expect(File(copy!).readAsBytesSync().take(4), [137, 80, 78, 71]);
          return true;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      await t.pumpWidget(AirSubApp(controller: phone, autoStart: false));
      await _advance(t);
      await t.tap(find.byKey(ValueKey('media-bubble-${entry.id}')));
      final more = find.byKey(const ValueKey('gallery-more'));
      await _until(t, () => more.evaluate().isNotEmpty, '大图工具栏');
      await _advance(t);
      await t.tap(more);
      await _advance(t);
      await t.tap(find.byKey(const ValueKey('menu-edit')));
      final canvas = find.byKey(const ValueKey('markup-canvas'));
      await _until(t, () => canvas.evaluate().isNotEmpty, '编辑画布');
      await _advance(t);
      await t.tap(find.byTooltip('画笔'));
      await _advance(t);
      await t.drag(canvas, const Offset(45, 35));
      await _advance(t);
      await t.tap(find.byKey(const ValueKey('mobile-editor-save')));
      await _until(
        t,
        () => copy != null && !File(copy!).existsSync(),
        '已另存并清理暂存副本',
      );
      await _advance(t);
      expect(file.readAsBytesSync(), original);
      expect(pc.messages, hasLength(2));
      expect(more, findsOneWidget);
      await t.tap(more);
      await _advance(t);
      await t.tap(find.text('取消'));
      await _advance(t);
      expect(more, findsOneWidget);
    });
  }, variant: mobile);

  testWidgets('手机大图横滑穿过视频，只播放当前页，缩放时锁住分页', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(390, 844);
      final messenger = t.binding.defaultBinaryMessenger;
      const video = MethodChannel('airsub/video');
      final calls = <String>[];
      final poster = File('assets/avatar.png').readAsBytesSync();
      messenger.setMockMethodCallHandler(
        PlatformBridge.channel,
        (call) async => call.method == 'videoThumbnail' ? poster : null,
      );
      messenger.setMockMethodCallHandler(video, (call) async {
        calls.add(call.method);
        if (call.method == 'create') {
          return {'id': 300, 'width': 320, 'height': 180};
        }
        return true;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(PlatformBridge.channel, null);
        messenger.setMockMethodCallHandler(video, null);
      });
      phone.messages.clear();
      for (final name in ['第一张.png', '说明.txt', '第二个.mp4', '最后一张.png']) {
        final file = File(p.join(phone.home.path, name))
          ..writeAsBytesSync(poster);
        phone.messages.add(
          Entry(
            id: newId(),
            mine: true,
            date: DateTime.now(),
            path: file.path,
            fileName: name,
            peerKey: phone.chatKey,
          ),
        );
      }
      await t.pumpWidget(AirSubApp(controller: phone, autoStart: false));
      await _advance(t);
      final last = phone.messages.last;
      await t.tap(find.byKey(ValueKey('media-bubble-${last.id}')));
      await _until(t, () => find.text('3 / 3').evaluate().isNotEmpty, '进入最后一张');
      await _advance(t);
      final pages = find.byKey(const ValueKey('media-pages'));
      expect(calls, isEmpty);
      await t.drag(pages, const Offset(312, 0));
      await _advance(t, 15);
      expect(find.text('2 / 3'), findsOneWidget);
      expect(calls, contains('play'));
      expect(find.byType(Texture), findsOneWidget);
      await t.drag(pages, const Offset(305, 0));
      await _advance(t, 15);
      expect(find.text('1 / 3'), findsOneWidget);
      expect(calls, contains('dispose'));
      expect(find.byType(Texture), findsNothing);
      await t.tap(pages);
      await t.pump(const Duration(milliseconds: 60));
      await t.tap(pages);
      await _advance(t);
      final iv = t.widget<InteractiveViewer>(find.byType(InteractiveViewer));
      expect(
        iv.transformationController!.value.getMaxScaleOnAxis(),
        greaterThan(1),
      );
      await t.drag(pages, const Offset(-290, 0));
      await _advance(t);
      expect(find.text('1 / 3'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('gallery-grid')));
      await _advance(t);
      expect(find.byKey(const ValueKey('chat-media-grid')), findsOneWidget);
      await t.tap(find.byKey(ValueKey('media-grid-${last.id}')));
      await _advance(t);
      expect(find.text('3 / 3'), findsOneWidget);
      expect(calls.where((s) => s == 'create'), hasLength(1));
      phone.onMediaRemoved!(phone.messages.first);
      await _advance(t);
      expect(find.text('2 / 2'), findsOneWidget);
      phone.onMediaRemoved!(last);
      await _advance(t);
      expect(pages, findsNothing);
    });
  }, variant: mobile);

  testWidgets('手机拖动选片缩略图排序，视频只在当前页播放，清空只移除草稿', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(390, 844);
      final files = [
        for (final name in ['一.png', '二.mp4', '三.png'])
          File('assets/avatar.png').copySync(p.join(phone.home.path, name)),
      ];
      final messenger = t.binding.defaultBinaryMessenger;
      const channel = MethodChannel('airsub/video');
      final calls = <String>[];
      messenger.setMockMethodCallHandler(
        PlatformBridge.channel,
        (call) async => switch (call.method) {
          'pickFiles' => files.map((f) => f.path).toList(),
          'videoThumbnail' => files.first.readAsBytesSync(),
          _ => null,
        },
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'create') {
          expect(call.arguments['path'], files[1].path);
          return {'id': 971, 'width': 390, 'height': 770};
        }
        return true;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(PlatformBridge.channel, null);
        messenger.setMockMethodCallHandler(channel, null);
      });
      await t.pumpWidget(AirSubApp(controller: phone, autoStart: false));
      await _advance(t);
      await t.tap(find.byTooltip('添加图片或视频'));
      await _advance(t);
      final preview = find.byKey(const ValueKey('review-media'));
      final select = find.byKey(const ValueKey('gallery-toggle'));
      final done = find.byKey(const ValueKey('gallery-done'));
      await t.tap(preview);
      await _advance(t);
      expect(calls, isEmpty);
      final strip = find.byKey(const ValueKey('gallery-selection'));
      final tiles = find.descendant(
        of: strip,
        matching: find.byType(ReorderableDelayedDragStartListener),
      );
      expect(tiles, findsNWidgets(3));
      final finger = await t.startGesture(t.getCenter(tiles.first));
      await t.pump(const Duration(milliseconds: 600));
      for (int j = 0; j < 11; j++) {
        await finger.moveBy(const Offset(11, 0));
        await t.pump(const Duration(milliseconds: 35));
      }
      await finger.up();
      await _advance(t);
      expect(
        find.descendant(of: select, matching: find.text('3')),
        findsOneWidget,
      );
      await t.tap(tiles.first);
      await _advance(t);
      expect(calls, contains('play'));
      expect(find.text('2 / 3'), findsOneWidget);
      await t.tap(done);
      await _advance(t);
      expect(calls.last, 'dispose');
      await t.tap(preview);
      await _advance(t);
      expect(find.byType(Texture), findsOneWidget);
      final pages = find.byKey(const ValueKey('media-pages'));
      for (int i = 0; i < 3; i++) {
        await t.tap(select);
        await _advance(t);
        if (i < 2) {
          await t.drag(pages, const Offset(-290, 0));
          await _advance(t);
        }
      }
      expect(find.text('移除全部'), findsOneWidget);
      await t.tap(done);
      await _advance(t);
      expect(find.byKey(const ValueKey('draft-media')), findsNothing);
      expect(calls.where((m) => m == 'dispose'), hasLength(2));
      expect(files.every((f) => f.existsSync()), isTrue);
      expect(pc.messages, hasLength(2));
      expect(phone.messages, hasLength(2));
    });
  }, variant: mobile);

  testWidgets('手机暂存区预览、取消和重新勾选排序均不自动发送', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(360, 790);
      final files = [
        for (final name in ['照片甲.png', '说明.txt', '照片乙.png', '照片丙.png'])
          File('assets/avatar.png').copySync(p.join(phone.home.path, name)),
      ];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        PlatformBridge.channel,
        (call) async => call.method == 'pickFiles'
            ? files.map((f) => f.path).toList()
            : null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      await t.pumpWidget(AirSubApp(controller: phone, autoStart: false));
      await _advance(t);
      await t.tap(find.byTooltip('添加文件'));
      await _advance(t);
      final select = find.byKey(const ValueKey('gallery-toggle'));
      final done = find.byKey(const ValueKey('gallery-done'));
      await t.tap(find.byKey(ValueKey('preview-draft-${files[2].path}')));
      await _advance(t);
      expect(find.text('2 / 3'), findsOneWidget);
      await t.tap(select);
      await _advance(t);
      expect(find.text('完成 (2)'), findsOneWidget);
      if (phone.ios) {
        await t.tap(find.text('取消'));
      } else {
        await t.binding.handlePopRoute();
      }
      await _advance(t);
      expect(find.text('预览 (3)'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('review-media')));
      await _advance(t);
      expect(find.text('1 / 3'), findsOneWidget);
      await t.tap(select);
      await _advance(t, 3);
      await t.tap(select);
      await _advance(t, 3);
      await t.drag(
        find.byKey(const ValueKey('media-pages')),
        const Offset(-290, 0),
      );
      await _advance(t);
      expect(find.text('2 / 3'), findsOneWidget);
      await t.tap(select);
      await _advance(t);
      expect(find.text('完成 (2)'), findsOneWidget);
      t.view.physicalSize = const Size(750, 320);
      await _advance(t);
      expect(t.takeException(), isNull);
      await t.tap(done);
      await _advance(t);
      t.view.physicalSize = const Size(360, 790);
      await _advance(t);
      expect(find.text('预览 (2)'), findsOneWidget);
      expect(phone.messages, hasLength(2));
      expect(pc.messages, hasLength(2));
      expect(files[2].existsSync(), isTrue);
      await t.tap(find.byKey(const ValueKey('send-message')));
      await _until(t, () => pc.messages.length == 5, '选择顺序送达');
      expect(pc.messages.skip(2).map((e) => e.fileName), [
        '照片丙.png',
        '说明.txt',
        '照片甲.png',
      ]);
    });
  }, variant: mobile);

  for (final desktop in [false, true]) {
    testWidgets('气泡浮窗、回复、撤销与双端删除 desktop=$desktop', (t) async {
      await _paired(t, (pc, phone) async {
        final c = desktop ? pc : phone;
        final other = desktop ? phone : pc;
        t.view.physicalSize = desktop
            ? const Size(1460, 900)
            : const Size(360, 792);
        await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
        await _advance(t, 15);
        final chat = find.byKey(const PageStorageKey('conversation'));
        for (final label in [c.name, c.peer]) {
          expect(
            find.descendant(of: chat, matching: find.text(label)),
            findsNothing,
          );
        }
        for (final item in c.messages) {
          final row = find.byKey(ValueKey('message-row-${item.id}'));
          final stamp = find.descendant(
            of: row,
            matching: find.text(fullTimestamp(item.date)),
          );
          final avatar = t.getRect(find.byKey(ValueKey('avatar-${item.id}')));
          final bubble = t.getRect(find.byKey(ValueKey('bubble-${item.id}')));
          expect(t.getRect(stamp).bottom, lessThan(bubble.top));
          expect(avatar.top, closeTo(bubble.top, .5));
        }
        final mine = c.messages.firstWhere((e) => e.mine);
        final vertical = desktop && Platform.isWindows;
        final floating = find.byKey(
          ValueKey(vertical ? 'desktop-menu' : 'bubble-menu'),
        );
        Future<void> menu(Entry e) async {
          final bubble = find.byKey(ValueKey('bubble-${e.id}'));
          if (desktop) {
            await t.tap(
              bubble,
              kind: PointerDeviceKind.mouse,
              buttons: kSecondaryMouseButton,
            );
          } else {
            await t.longPress(bubble);
          }
          await _advance(t, 5);
          expect(floating, findsOneWidget);
          if (vertical) {
            final bounds = t.getRect(floating);
            expect(bounds.height, greaterThan(bounds.width));
            expect(bounds.inflate(4).contains(t.getCenter(bubble)), isTrue);
          } else {
            expect(
              t.getRect(floating).bottom,
              lessThanOrEqualTo(t.getRect(bubble).top + .1),
            );
          }
        }

        await menu(mine);
        final reply = vertical ? '引用' : '回复';
        for (final label in ['复制', '收藏', '阅后即焚', reply, '删除']) {
          expect(
            find.descendant(of: floating, matching: find.text(label)),
            findsOneWidget,
          );
        }
        await t.tap(find.descendant(of: floating, matching: find.text(reply)));
        await _advance(t);
        expect(c.replyTo, mine.id);
        expect(find.byKey(const ValueKey('reply-draft')), findsOneWidget);
        expect(
          t.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
          isTrue,
        );
        await t.enterText(find.byType(TextField), '收到');
        await t.tap(find.byKey(const ValueKey('send-message')));
        await _until(t, () => other.messages.length == 3, '回复已送达');
        expect(other.messages.last.replyTo, mine.id);
        await _advance(t);
        expect(c.replyTo, isNull);
        await menu(mine);
        await t.tap(find.descendant(of: floating, matching: find.text('删除')));
        await _advance(t);
        final both = find.byKey(const ValueKey('delete-for-both'));
        expect(find.text('同时为对方删除'), findsOneWidget);
        expect(t.widget<Checkbox>(both).value, isFalse);
        await t.tap(find.text('同时为对方删除'));
        await _advance(t);
        expect(t.widget<Checkbox>(both).value, isTrue);
        expect(c.messages, contains(mine));
        await t.tap(find.text('取消'));
        await _advance(t);
        expect(c.messages, contains(mine));
        await menu(mine);
        await t.tap(find.descendant(of: floating, matching: find.text('删除')));
        await _advance(t);
        expect(t.widget<Checkbox>(both).value, isFalse);
        await t.tap(both);
        await _advance(t);
        expect(t.widget<Checkbox>(both).value, isTrue);
        await t.tap(find.byKey(const ValueKey('confirm-delete')));
        await _until(t, () => other.messages.length == 2, '双端删除回执');
        await _advance(t, 14);
        expect(find.text(mine.text!), findsNothing);
        expect(c.referenced(mine.id), isNull);
      });
    });
  }

  testWidgets('手机侧栏不会抢回焦点，输入法与底栏只预留一次高度，发送键可读', (t) async {
    await _paired(t, (pc, c) async {
      t.view.physicalSize = const Size(360, 792);
      if (c.ios) {
        t.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
        t.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      }
      await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
      await _advance(t, 16);
      final field = find.byType(TextField);
      final focus = t.widget<TextField>(field).focusNode!;
      await t.tap(field);
      await t.pump();
      expect(focus.hasFocus, isTrue);
      for (final inset in [
        12.0,
        45.0,
        101.0,
        132.0,
        266.0,
        346.0,
        309.0,
        218.0,
        55.0,
        12.0,
        0.0,
      ]) {
        t.view.viewInsets = FakeViewPadding(bottom: inset);
        await t.pump(const Duration(milliseconds: 16));
        final send = find.byKey(const ValueKey('send-message'));
        expect(
          find.descendant(of: send, matching: find.text('发送')),
          findsOneWidget,
        );
        final panel = t.getRect(find.byKey(const ValueKey('composer-panel')));
        final dock = c.ios ? 117.0 : 103.0;
        expect(panel.bottom, closeTo(792 - (inset > dock ? inset : dock), 1));
        expect(
          t.getRect(find.byKey(const PageStorageKey('conversation'))).bottom,
          lessThanOrEqualTo(panel.top + .1),
        );
        expect(t.takeException(), isNull);
        expect(focus.hasFocus, isTrue);
      }
      await t.tap(find.byTooltip('展开侧栏'));
      await _advance(t);
      expect(focus.hasFocus, isFalse);
      expect(find.text('设备列表'), findsOneWidget);
      expect(find.text(c.localIp), findsNothing);
      await t.tap(find.text('设备列表'));
      await _advance(t);
      expect(find.text('添加设备'), findsOneWidget);
      expect(find.text('已连接'), findsOneWidget);
      await t.tap(find.byTooltip('收起侧栏'));
      await _advance(t);
      expect(focus.hasFocus, isFalse);
      expect(t.testTextInput.isVisible, isFalse);
      await t.tap(field);
      await _advance(t);
      await t.dragFrom(const Offset(1, 355), const Offset(312, 0));
      await _advance(t);
      expect(focus.hasFocus, isFalse);
      await t.binding.handlePopRoute();
      await _advance(t);
      expect(focus.hasFocus, isFalse);
      expect(t.testTextInput.isVisible, isFalse);
      await t.tap(field);
      await _advance(t);
      expect(focus.hasFocus, isTrue);
      await t.tap(find.byTooltip('展开侧栏'));
      await _advance(t);
      await t.tap(find.text('设置'));
      await _advance(t);
      expect(find.text('个人资料'), findsOneWidget);
      expect(find.text('设备管理'), findsNothing);
      expect(find.text('阅后时长'), findsOneWidget);
      expect(find.text('存储'), findsOneWidget);
      await t.tap(find.text('取消'));
      await _advance(t);
      expect(focus.hasFocus, isFalse);
    });
  }, variant: mobile);

  for (final desktop in [false, true]) {
    testWidgets('暂存图片、视频和文档，逐项移除后连同文字一次发送 desktop=$desktop', (t) async {
      await _paired(t, (pc, phone) async {
        final client = desktop ? pc : phone;
        final other = desktop ? phone : pc;
        final photo = File('assets/avatar.png')
            .copySync(p.join(client.home.path, '照片.png'));
        final clip = File(p.join(client.home.path, '小片段.mp4'))
          ..writeAsStringSync('video');
        final doc = File(p.join(client.home.path, '说明文档.pdf'))
          ..writeAsStringSync('document');
        final messenger = t.binding.defaultBinaryMessenger;
        var pick = [photo.path, clip.path, doc.path];
        var thumbs = 0;
        messenger.setMockMethodCallHandler(PlatformBridge.channel, (
          call,
        ) async {
          switch (call.method) {
            case 'pickFiles':
              return pick;
            case 'videoThumbnail':
              thumbs++;
              expect(call.arguments['path'], clip.path);
              return photo.readAsBytesSync();
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
        );
        t.view.physicalSize = desktop
            ? const Size(1460, 900)
            : const Size(360, 792);
        await t.pumpWidget(AirSubApp(controller: client, autoStart: false));
        await _advance(t, 12);
        const content = '这是一起发送的说明';
        await t.enterText(find.byType(TextField), content);
        await t.tap(find.byTooltip('添加文件'));
        await _advance(t);
        final tray = find.byKey(const ValueKey('attachment-tray'));
        final send = find.byKey(const ValueKey('send-message'));
        expect(tray, findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('说明文档.pdf'), findsOneWidget);
        expect(
          t.getBottomLeft(find.byKey(const ValueKey('draft-media'))).dy,
          lessThanOrEqualTo(
            t.getTopLeft(find.byKey(const ValueKey('draft-documents'))).dy,
          ),
        );
        expect(
          find.descendant(of: send, matching: find.text('发送')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: send, matching: find.byIcon(Icons.send_rounded)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: tray, matching: find.byType(IconButton)),
          findsNWidgets(3),
        );
        expect(
          t.getBottomLeft(tray).dy,
          lessThanOrEqualTo(
            t.getTopLeft(find.byKey(const ValueKey('composer-panel'))).dy,
          ),
        );
        for (final item in [photo, clip]) {
          await _until(
            t,
            () => find
                .byKey(ValueKey('thumbnail-${item.path}'))
                .evaluate()
                .isNotEmpty,
            '显示媒体缩略图 ${item.path}',
          );
        }
        expect(thumbs, 1);
        expect(client.messages.length, 2);
        expect(other.messages.length, 2);
        if (!desktop) {
          client.incoming['test-data'] = (1024, 204800);
          client.chooseReply(client.messages.first);
          await _advance(t);
          for (final inset in [
            120.0,
            280.0,
            398.0,
            451.0,
            506.0,
            542.0,
            558.0,
            588.0,
            240.0,
            0.0,
          ]) {
            t.view.viewInsets = FakeViewPadding(bottom: inset);
            await t.pump(const Duration(milliseconds: 50));
            expect(t.takeException(), isNull, reason: '键盘高度 $inset');
            expect(
              t.getBottomLeft(send).dy,
              lessThanOrEqualTo(792 - inset + 1),
            );
          }
          client.incoming.clear();
          client.chooseReply(null);
          await _advance(t);
        }
        final remove = find.byKey(ValueKey('remove-attachment-${clip.path}'));
        await t.ensureVisible(remove);
        await t.tap(remove);
        await _advance(t);
        expect(clip.existsSync(), isTrue);
        expect(remove, findsNothing);
        pick = [photo.path];
        await t.tap(find.byTooltip('添加图片或视频'));
        await _advance(t);
        expect(
          find.descendant(of: send, matching: find.text('发送')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: tray, matching: find.byType(IconButton)),
          findsNWidgets(2),
        );
        await t.tap(send);
        await t.tap(send);
        await _until(t, () => other.messages.length >= 5, '文字和两个附件送达');
        await _advance(t, 15);
        expect(client.messages, hasLength(5));
        expect(other.messages, hasLength(5));
        expect(other.messages[2].text, content);
        expect(other.messages[3].fileName, '照片.png');
        expect(other.messages.last.fileName, '说明文档.pdf');
        expect(File(other.messages.last.path!).readAsStringSync(), 'document');
        expect(tray, findsNothing);
        expect(find.text('发送'), findsOneWidget);
        expect(
          t.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty,
        );
        expect(photo.existsSync() && doc.existsSync(), isTrue);
        await t.tap(find.byTooltip('添加图片或视频'));
        await _advance(t);
        await t.tap(send);
        await _until(t, () => other.messages.length == 6, '没有文字也能单独发送附件');
        await _advance(t);
        expect(other.messages.last.picture, isTrue);
      });
    });
  }

  testWidgets('Windows 选择器慢响应、取消、原生失败后保留输入并可继续添加', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(1460, 900);
      final file = File(p.join(pc.home.path, '重新选择.txt'))
        ..writeAsStringSync('data');
      final picker = Completer<List<String>>();
      int opens = 0;
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
        if (call.method != 'pickFiles') return null;
        opens++;
        if (opens == 1) return picker.future;
        if (opens == 2) {
          throw PlatformException(
            code: 'picker',
            message: 'test-secret',
            details: -2147024891,
          );
        }
        return [file.path, file.path];
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      await t.pumpWidget(AirSubApp(controller: pc, autoStart: false));
      await _advance(t, 12);
      await t.enterText(find.byType(TextField), '不丢草稿');
      await t.tap(find.byTooltip('添加图片或视频'));
      await t.pump();
      await t.tap(find.byTooltip('添加文件'));
      await _advance(t);
      expect(opens, 1);
      expect(PlatformBridge.dialogActive, isTrue);
      picker.complete([]);
      await _advance(t);
      expect(find.text('导出日志'), findsNothing);
      expect(PlatformBridge.dialogActive, isFalse);
      await t.tap(find.byTooltip('添加文件'));
      await _advance(t);
      expect(find.text('导出日志'), findsOneWidget);
      expect(find.textContaining('test-secret'), findsNothing);
      expect(PlatformBridge.dialogActive, isFalse);
      await t.pump(const Duration(seconds: 9));
      await _advance(t);
      await t.tap(find.byTooltip('添加文件'));
      await _advance(t);
      expect(opens, 3);
      expect(find.text('重新选择.txt'), findsOneWidget);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        '不丢草稿',
      );
      expect(phone.messages.length, 2);
    });
  });

  testWidgets('Windows 拖入先暂存，切换设备隔离草稿，点通知回到聊天且不自动发送', (t) async {
    await _paired(t, (pc, phone) async {
      final key = pc.chatKey!;
      final doc = File(p.join(pc.home.path, '工作文档.txt'))
        ..writeAsStringSync('keep');
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
        return call.method == 'isForeground' ? true : null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      t.view.physicalSize = const Size(1460, 900);
      await t.pumpWidget(AirSubApp(controller: pc, autoStart: true));
      await _advance(t, 12);
      Future<void> signal(String action, Object value) async {
        var handled = false;
        unawaited(
          messenger.handlePlatformMessage(
            PlatformBridge.channel.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall(action, value),
            ),
            (_) {
              handled = true;
            },
          ),
        );
        await _until(t, () => handled, action);
        await _advance(t, 12);
      }

      await signal('foregroundChanged', true);
      await signal('dropFiles', [pc.home.path, doc.path, doc.path]);
      expect(find.textContaining('已跳过文件夹'), findsOneWidget);
      expect(find.text('工作文档.txt'), findsOneWidget);
      expect(pc.messages, hasLength(2));
      expect(pc.showingNewest!(), isTrue);
      await t.enterText(find.byType(TextField), '收起托盘保留输入');
      await signal('windowHidden', true);
      expect(find.byKey(const ValueKey('composer-panel')), findsOneWidget);
      await t.pump(const Duration(seconds: 27));
      await t.pump();
      expect(find.byKey(const ValueKey('composer-panel')), findsNothing);
      expect(pc.link.online, isTrue);
      await signal('windowHidden', false);
      expect(find.text('工作文档.txt'), findsOneWidget);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        '收起托盘保留输入',
      );
      expect(find.byKey(const ValueKey('composer-panel')), findsOneWidget);
      await t.tap(find.text('剪贴板'));
      await _advance(t);
      expect(pc.showingNewest!(), isFalse);
      expect(find.text('工作文档.txt'), findsNothing);
      await signal('openNotification', key);
      expect(find.text('工作文档.txt'), findsOneWidget);
      expect(pc.showingNewest!(), isTrue);
      await signal('openNotification', 'unknown-device');
      expect(pc.chatKey, key);
      unawaited(pc.selectDevice(null));
      await _until(t, () => pc.chatKey == null && !pc.switching, '进入配对页');
      await _advance(t);
      expect(find.text('工作文档.txt'), findsNothing);
      unawaited(pc.selectDevice(key));
      await _until(t, () => pc.chatKey == key && !pc.switching, '切回原会话');
      await _advance(t);
      expect(find.text('工作文档.txt'), findsOneWidget);
      expect(phone.messages, hasLength(2));
      await t.tap(find.byTooltip('移除 工作文档.txt'));
      await _advance(t);
      expect(find.text('工作文档.txt'), findsNothing);
      expect(doc.readAsStringSync(), 'keep');
    });
  });

  for (final desktop in [true, false]) {
    testWidgets('三张起叠放，两端可以展开、收起、查看，控制不挤压发送按钮 desktop=$desktop', (t) async {
      await _paired(t, (pc, phone) async {
        final client = desktop ? pc : phone;
        final other = desktop ? phone : pc;
        final samples = [
          for (int i = 0; i < 6; i++)
            File('assets/avatar.png')
                .copySync(p.join(client.home.path, '第$i张.jpg'))
                .path,
        ];
        final messenger = t.binding.defaultBinaryMessenger;
        var pick = samples.take(2).toList();
        final dragged = <String>[];
        messenger.setMockMethodCallHandler(PlatformBridge.channel, (
          call,
        ) async {
          if (call.method == 'dragFile') {
            dragged.add(call.arguments['path'] as String);
            return true;
          }
          return call.method == 'pickFiles' ? pick : null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
        );
        t.view.physicalSize = desktop
            ? const Size(1460, 900)
            : const Size(360, 792);
        await t.pumpWidget(AirSubApp(controller: client, autoStart: false));
        await _advance(t);
        final add = find.byTooltip('添加图片或视频');
        final merge = find.byKey(const ValueKey('merge-photos'));
        await t.tap(add);
        await _advance(t);
        expect(merge, findsNothing);
        pick = [samples[2]];
        await t.tap(add);
        await _advance(t);
        expect(merge, findsOneWidget);
        expect(find.text('发送'), findsOneWidget);
        if (!desktop) {
          for (final width in [320.0, 360.0, 400.0]) {
            t.view.physicalSize = Size(width, 792);
            await _advance(t, 3);
            expect(t.takeException(), isNull);
          }
        }
        await t.tap(find.byKey(const ValueKey('send-message')));
        await _until(
          t,
          () =>
              other.messages.length == 5 &&
              client.messages.last.delivery == Delivery.sent,
          '三张发送',
        );
        await _advance(t);
        expect(find.text('展开 3'), findsOneWidget);
        expect(merge, findsNothing);
        final groupId = client.messages.last.photoGroup!.id;
        final toggle = find.byKey(ValueKey('toggle-photos-$groupId'));
        final front = find.byKey(
          ValueKey('album-photo-${client.messages[2].id}'),
        );
        final start = t.getRect(front);
        if (desktop && Platform.isWindows) {
          final drag = await t.startGesture(
            start.center,
            kind: PointerDeviceKind.mouse,
          );
          await drag.moveBy(const Offset(-2, 0));
          await t.pump();
          expect(dragged, isEmpty);
          await drag.moveBy(const Offset(-50, 0));
          await t.pump();
          await drag.up();
          await _until(t, () => dragged.isNotEmpty, '拖出叠放照片');
          expect(dragged, [client.messages[2].path]);
        }
        await t.tap(toggle);
        await t.pump();
        await t.pump(const Duration(milliseconds: 110));
        final middle = t.getRect(front);
        await _advance(t);
        final end = t.getRect(front);
        expect(middle, isNot(start));
        expect(middle, isNot(end));
        expect(find.text('收起'), findsOneWidget);
        await t.tap(toggle);
        await _advance(t);
        expect(t.getRect(front), start);
        await t.pumpWidget(const SizedBox.shrink());
        t.view.physicalSize = desktop
            ? const Size(360, 792)
            : const Size(1460, 900);
        await t.pumpWidget(AirSubApp(controller: other, autoStart: false));
        await _advance(t, 15);
        expect(find.text('展开 3'), findsOneWidget);
        await t.tap(toggle);
        await _advance(t);
        final second = find.byKey(
          ValueKey('album-photo-${other.messages[3].id}'),
        );
        await t.tap(second);
        await _until(
          t,
          () => find.byType(InteractiveViewer).evaluate().isNotEmpty,
          '点开单张',
        );
        await _advance(t);
        await t.tap(find.byType(CloseButton));
        await _advance(t);
        expect(find.text('收起'), findsOneWidget);
        await t.tap(toggle);
        await _advance(t);
        expect(find.text('展开 3'), findsOneWidget);
      });
    });
  }

  testWidgets('折叠照片左右滑动，展开超过九张可以翻页，封底未查看不发已读', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(360, 792);
      final group = newId();
      final photo = File('assets/avatar.png').absolute;
      phone.messages.clear();
      for (int i = 0; i < 11; i++) {
        phone.messages.add(
          Entry(
            id: newId(),
            mine: false,
            date: DateTime.now(),
            path: photo.path,
            fileName: '第$i张.png',
            canReceipt: true,
            peerKey: phone.chatKey,
            photoGroup: PhotoGroup(group, i, 11),
          ),
        );
      }
      await t.pumpWidget(AirSubApp(controller: phone, autoStart: false));
      await _advance(t);
      Finder member(int i) => find
          .byKey(ValueKey('album-photo-${phone.messages[i].id}'))
          .hitTestable();
      expect(member(0), findsOneWidget);
      expect(member(1), findsNothing);
      expect(phone.messages[1].readAt, isNull);
      await t.drag(member(0), const Offset(-68, 0));
      await _advance(t);
      expect(member(1), findsOneWidget);
      await t.tap(find.text('展开 11'));
      await _advance(t);
      expect(find.text('1/2'), findsOneWidget);
      expect(member(8), findsOneWidget);
      await t.tap(find.byTooltip('下一组'));
      await _advance(t);
      expect(find.text('2/2'), findsOneWidget);
      expect(member(10), findsOneWidget);
      await t.tap(find.text('收起'));
      await _advance(t);
      expect(member(9), findsOneWidget);
      expect(member(10), findsNothing);
    });
  });

  testWidgets('普通视频点击封面后才创建播放器，关闭预览释放播放器', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(1220, 800);
      const channel = MethodChannel('airsub/video');
      final messenger = t.binding.defaultBinaryMessenger;
      final calls = <String>[];
      final poster = File('assets/avatar.png').readAsBytesSync();
      final movie = File(p.join(pc.home.path, '测试.mp4'))
        ..writeAsBytesSync([1, 2, 3]);
      messenger.setMockMethodCallHandler(
        PlatformBridge.channel,
        (call) async => call.method == 'videoThumbnail' ? poster : null,
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'create') {
          return {'id': 135, 'width': 320, 'height': 180};
        }
        return true;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(PlatformBridge.channel, null);
        messenger.setMockMethodCallHandler(channel, null);
      });
      final entry = Entry(
        id: newId(),
        mine: true,
        date: DateTime.now(),
        path: movie.path,
        fileName: '测试.MP4',
        peerKey: pc.chatKey,
      );
      pc.messages.add(entry);
      await t.pumpWidget(AirSubApp(controller: pc, autoStart: false));
      await _advance(t);
      await _until(
        t,
        () => find
            .byKey(ValueKey('thumbnail-${movie.path}'))
            .evaluate()
            .isNotEmpty,
        '缩略图就绪',
      );
      expect(calls, isEmpty);
      await t.tap(find.byKey(ValueKey('media-bubble-${entry.id}')));
      await _until(t, () => calls.contains('play'), '点击后播放');
      await _advance(t);
      expect(find.byType(Texture), findsOneWidget);
      await t.tap(find.byType(CloseButton));
      await _advance(t);
      expect(calls, orderedEquals(['create', 'play', 'dispose']));
      await t.tap(find.text('全部文件'));
      await _advance(t);
      await t.tap(find.text('视频'));
      await _advance(t);
      expect(find.text('测试.MP4'), findsOneWidget);
      await t.tap(find.text('其他'));
      await _advance(t);
      expect(find.text('测试.MP4'), findsNothing);
    });
  });

  testWidgets('等待发送时图和视频直接显示缩略图，压缩包用图标，操作和状态不重复', (t) async {
    await _paired(t, (pc, phone) async {
      await t.runAsync(pc.pause);
      final photo = File('assets/avatar.png').absolute;
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        PlatformBridge.channel,
        (call) async =>
            call.method == 'videoThumbnail' ? photo.readAsBytesSync() : null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      t.view.physicalSize = const Size(1460, 1100);
      pc.messages.clear();
      for (final name in ['屏幕.JPG', '视频.MP4', '备份.7z']) {
        pc.messages.add(
          Entry(
            id: newId(),
            mine: true,
            date: DateTime.now(),
            fileName: name,
            path: name.endsWith('JPG') ? photo.path : name,
            delivery: Delivery.queued,
            peerKey: pc.chatKey,
          ),
        );
      }
      await t.pumpWidget(AirSubApp(controller: pc, autoStart: false));
      await _advance(t, 12);
      for (final e in pc.messages) {
        final action = find.byKey(ValueKey('transfer-action-${e.id}'));
        final bubble = find.byKey(ValueKey('bubble-${e.id}'));
        expect(t.getRect(bubble).contains(t.getCenter(action)), isTrue);
        if (e.picture || e.video) {
          await _until(
            t,
            () => find
                .byKey(ValueKey('thumbnail-${e.path}'))
                .evaluate()
                .isNotEmpty,
            '预览',
          );
          expect(find.byKey(ValueKey('file-bubble-${e.id}')), findsNothing);
        }
      }
      expect(find.text('7Z'), findsNothing);
      expect(find.byKey(const ValueKey('file-symbol-archive')), findsOneWidget);
      expect(find.text('取消发送'), findsNothing);
      expect(find.text('等待连接'), findsNWidgets(3));
      final cancel = find.byKey(
        ValueKey('transfer-action-${pc.messages.last.id}'),
      );
      await t.tap(cancel);
      await _advance(t);
      expect(pc.messages.last.delivery, Delivery.cancelled);
      expect(find.byTooltip('重试'), findsOneWidget);
    });
  });

  testWidgets('文件失效时保留文字和待发送项，移除后可用 Enter 重试', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(1200, 800);
      final good = File(p.join(pc.home.path, '保留.txt'))
        ..writeAsStringSync('sample');
      final missing = File(p.join(pc.home.path, '已移走.txt'))
        ..writeAsStringSync('sample');
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
        if (call.method == 'pickFiles') return [good.path, missing.path];
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      await t.pumpWidget(AirSubApp(controller: pc, autoStart: false));
      await _advance(t);
      await t.tap(find.byTooltip('添加文件'));
      await _advance(t);
      await t.tap(find.byKey(const ValueKey('compose-burn')));
      await _advance(t);
      expect(pc.burnMode, isFalse);
      missing.deleteSync();
      const content = '发送前校验';
      await t.enterText(find.byType(TextField), content);
      await t.tap(find.byKey(const ValueKey('send-message')));
      await _until(
        t,
        () => find.text('无法读取「已移走.txt」，请移除或重新选择').evaluate().isNotEmpty,
        '失效提示',
      );
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        content,
      );
      expect(pc.messages, hasLength(2));
      expect(phone.messages, hasLength(2));
      expect(find.text('发送'), findsOneWidget);
      expect(find.byTooltip('移除 保留.txt'), findsOneWidget);
      await t.tap(find.byTooltip('移除 已移走.txt'));
      await _advance(t);
      await t.tap(find.byType(TextField));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await _until(
        t,
        () =>
            phone.messages.length == 4 &&
            pc.messages.last.delivery == Delivery.sent,
        'Enter 一次发送剩余项',
      );
      expect(phone.messages[2].text, content);
      expect(phone.messages.last.fileName, '保留.txt');
      expect(good.readAsStringSync(), 'sample');
    });
  });

  testWidgets('两端原位揭开，发送方预览不计时，收件人点击才已读，阅后回复隐藏正文', (t) async {
    await _paired(t, (pc, phone) async {
      const text = '只看一次的内容';
      t.view.physicalSize = const Size(360, 792);
      await t.pumpWidget(AirSubApp(controller: phone, autoStart: false));
      await _advance(t, 14);
      final toggle = find.byKey(const ValueKey('compose-burn'));
      await t.longPress(toggle);
      await _advance(t);
      await t.tap(find.byTooltip('增加 1 秒'));
      await _advance(t);
      await t.tap(find.text('保存'));
      await _advance(t);
      expect(phone.burnDuration, 11);
      expect(phone.burnMode, isFalse);
      await t.tap(toggle);
      await _advance(t);
      await t.enterText(find.byType(TextField), text);
      await t.tap(find.byKey(const ValueKey('send-message')));
      await _until(t, () => pc.messages.length == 3, '阅后消息送达');
      await _advance(t);
      expect(phone.burnMode, isTrue);
      expect(phone.messages.last.burnSeconds, 11);
      expect(find.text(text), findsNothing);
      final cover = find.byType(ParticleVeil);
      await t.tap(cover);
      await _until(t, () => find.text(text).evaluate().isNotEmpty, '发送方原位预览');
      expect(phone.messages.last.readAt, isNull);
      await _advance(t, 6);
      expect(find.text('对方点开后计时'), findsNothing);
      await t.tap(find.byTooltip('隐藏'));
      await _advance(t);
      expect(find.text(text), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
      t.view.physicalSize = const Size(1460, 900);
      await t.pumpWidget(AirSubApp(controller: pc, autoStart: false));
      await _advance(t, 15);
      expect(pc.messages.last.readAt, isNull);
      await t.tap(cover);
      await _until(
        t,
        () =>
            phone.messages.last.readAt != null &&
            find.text(text).evaluate().isNotEmpty,
        '接收方原位查看',
      );
      await _advance(t);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byTooltip('提前销毁'), findsOneWidget);
      expect(find.byKey(const ValueKey('send-message')), findsOneWidget);
      await t.tap(
        find.text(text),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await _advance(t, 6);
      final window = find.byKey(const ValueKey('bubble-menu'));
      expect(window, findsOneWidget);
      for (final forbidden in ['收藏', '复制', '另存为', '阅后即焚']) {
        expect(
          find.descendant(of: window, matching: find.text(forbidden)),
          findsNothing,
        );
      }
      await t.tap(find.text('回复'));
      await _advance(t);
      expect(find.text('阅后即焚消息'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('reply-draft')),
          matching: find.text('对方'),
        ),
        findsOneWidget,
      );
      final destroyedId = pc.messages.last.id;
      await t.tap(find.byTooltip('提前销毁'));
      await t.pump();
      expect(find.byKey(ValueKey('avatar-$destroyedId')), findsNothing);
      expect(cover, findsNothing);
      expect(find.byType(RemovalEffect), findsNothing);
      expect(find.text(text), findsNothing);
      await _until(
        t,
        () => pc.messages.length == 2 && phone.messages.length == 2,
        '提前销毁',
      );
      await _advance(t, 13);
      expect(find.text(text), findsNothing);
      expect(cover, findsNothing);
      expect(pc.replyTo, isNull);
    });
  });

  testWidgets('同一编辑器适应横屏输入法与回复，不重复预留键盘高度', (t) async {
    await _paired(t, (pc, c) async {
      t.view.physicalSize = const Size(792, 360);
      if (c.ios) {
        t.view.viewPadding = const FakeViewPadding(
          left: 44,
          right: 44,
          bottom: 21,
        );
        t.view.padding = const FakeViewPadding(left: 44, right: 44, bottom: 21);
      }
      await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
      await _advance(t);
      c.chooseReply(c.messages.first);
      await t.enterText(find.byType(TextField), '未发送草稿');
      final focus = t.widget<TextField>(find.byType(TextField)).focusNode!;
      for (final bottom in [
        30.0,
        75.0,
        100.0,
        139.0,
        188.0,
        232.0,
        200.0,
        180.0,
        140.0,
        18.0,
        0.0,
      ]) {
        t.view.viewInsets = FakeViewPadding(bottom: bottom);
        await t.pump(const Duration(milliseconds: 32));
        final box = t.getRect(find.byKey(const ValueKey('composer-panel')));
        expect(box.bottom, lessThanOrEqualTo(360 - bottom + .5));
        expect(focus.hasFocus, isTrue);
        expect(t.takeException(), isNull);
      }
      expect(c.draft, '未发送草稿');
      expect(c.replyTo, isNotNull);
    });
  }, variant: mobile);

  for (final desktop in [true, false]) {
    testWidgets('标题打开侧栏设备列表，当前设备菜单提供连接操作 desktop=$desktop', (t) async {
      t.view.physicalSize = desktop
          ? const Size(1460, 900)
          : const Size(360, 792);
      await _paired(t, (pc, phone) async {
        final c = desktop ? pc : phone;
        await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
        await _advance(t, 15);
        if (desktop) {
          await t.tap(find.byTooltip('收起侧栏'));
          await _advance(t);
        }
        await t.tap(find.text(c.peer).first);
        await _advance(t);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('设备连接'), findsNothing);
        expect(find.text('设备列表'), findsOneWidget);
        expect(find.text('添加设备'), findsOneWidget);
        final selected = find.byKey(
          ValueKey('select-device-${c.link.peerKey}'),
        );
        expect(selected, findsOneWidget);
        await t.tap(find.byKey(const ValueKey('device-actions')));
        await _advance(t);
        expect(find.text('复制本机地址'), findsOneWidget);
        expect(find.text('复制对方地址'), findsOneWidget);
        await t.tap(find.text('解除配对'));
        await _advance(t);
        expect(find.text('解除与${c.peer}的配对？'), findsOneWidget);
        await t.tap(find.text('取消'));
        await _advance(t);
        expect(c.link.paired, isTrue);
        await t.tap(selected);
        await _advance(t);
        if (!desktop) expect(find.text('设备列表'), findsNothing);
        await t.tap(find.byTooltip('更多'));
        await _advance(t);
        expect(find.text('暂停连接'), findsOneWidget);
        expect(find.text('设备连接'), findsNothing);
        await t.tap(find.text('设置'));
        await _advance(t);
        expect(find.text('设备管理'), findsNothing);
        expect(find.text('解除配对'), findsNothing);
        expect(find.text('复制本机地址'), findsNothing);
        expect(find.text('聊天'), findsOneWidget);
        expect(find.text('通知'), findsOneWidget);
        expect(find.text('存储'), findsOneWidget);
        await t.tap(find.text('取消'));
        await _advance(t);
        expect(find.byType(AlertDialog), findsNothing);
      });
    });
  }

  for (final desktop in [true, false]) {
    testWidgets(
      '普通消息长按选字，双击全选中文、表情和换行 desktop=$desktop',
      (t) async {
        await _paired(t, (pc, phone) async {
          final c = desktop ? pc : phone;
          t.view.physicalSize = desktop
              ? const Size(1220, 810)
              : const Size(414, 832);
          const message = 'hello world 同频\n选字🙂结束';
          c.messages.add(
            Entry(
              id: newId(),
              mine: true,
              text: message,
              date: DateTime.now(),
              peerKey: c.chatKey,
            ),
          );
          String? copied;
          final messenger = t.binding.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(SystemChannels.platform, (
            call,
          ) async {
            if (call.method == 'Clipboard.setData') {
              copied = call.arguments['text'] as String;
            }
            return null;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            ),
          );
          await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
          await _advance(t);
          final paragraph = t.renderObject<RenderParagraph>(
            find.descendant(
              of: find.text(message),
              matching: find.byType(RichText),
            ),
          );
          Offset at(int index, double fraction) {
            final box = paragraph
                .getBoxesForSelection(
                  TextSelection(baseOffset: index, extentOffset: index + 1),
                )
                .first
                .toRect();
            return paragraph.localToGlobal(
              Offset(box.left + box.width * fraction, box.center.dy),
            );
          }

          Future<void> copySelection() async {
            if (desktop) {
              await t.tapAt(
                at(7, .5),
                kind: PointerDeviceKind.mouse,
                buttons: kSecondaryMouseButton,
              );
              await _advance(t, 4);
            }
            expect(find.text('复制'), findsOneWidget);
            await t.tap(find.text('复制'));
            await _advance(t, 6);
          }

          if (desktop) {
            final gesture = await t.startGesture(
              at(6, .1),
              kind: PointerDeviceKind.mouse,
            );
            await t.pump(const Duration(milliseconds: 450));
            expect(find.byKey(const ValueKey('selection-count')), findsNothing);
            await gesture.moveTo(at(7, .1));
            await t.pump();
            await gesture.moveTo(at(10, .9));
            await t.pump();
            await gesture.up();
          } else {
            await t.longPressAt(at(8, .5));
          }
          await _advance(t, 4);
          await copySelection();
          expect(copied, 'world');
          final kind = desktop
              ? PointerDeviceKind.mouse
              : PointerDeviceKind.touch;
          await t.tapAt(at(7, .5), kind: kind);
          await t.pump(const Duration(milliseconds: 85));
          await t.tapAt(at(7, .5), kind: kind);
          await _advance(t, 4);
          await copySelection();
          expect(copied, message);
          expect(find.byKey(const ValueKey('selection-count')), findsNothing);
          if (desktop) {
            await t.tapAt(
              at(7, .5),
              kind: kind,
              buttons: kSecondaryMouseButton,
            );
          } else {
            await t.longPressAt(at(7, .5));
          }
          await _advance(t, 5);
          expect(find.text('复制'), findsOneWidget);
          await t.tapAt(const Offset(70, 205), kind: kind);
          await _advance(t, 5);
          expect(find.text('复制'), findsNothing);
        });
      },
      variant: desktop
          ? TargetPlatformVariant.only(TargetPlatform.windows)
          : mobile,
    );
  }

  testWidgets('电脑附件左击独立窗口、右键复制和鼠标向外拖动互不冲突', (t) async {
    await _paired(t, (pc, _) async {
      t.view.physicalSize = const Size(1400, 1800);
      final calls = <MethodCall>[];
      final messenger = t.binding.defaultBinaryMessenger;
      final bytes = File('assets/avatar.png').readAsBytesSync();
      messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
        if (call.method == 'videoThumbnail') return bytes;
        calls.add(call);
        return true;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      Entry attachment(String name, {bool burn = false}) {
        final path = p.join(pc.home.path, name);
        File(path).writeAsBytesSync(bytes);
        return Entry(
          id: newId(),
          mine: true,
          date: DateTime.now(),
          fileName: burn ? null : name,
          path: path,
          peerKey: pc.chatKey,
          burnSeconds: burn ? 60 : 0,
          imageOnly: burn,
        );
      }

      final photo = attachment('甲.png'), video = attachment('乙.mp4');
      final doc = attachment('丙.txt'),
          hidden = attachment('私密.png', burn: true);
      pc.messages.addAll([hidden, photo, video, doc]);
      await t.pumpWidget(AirSubApp(controller: pc, autoStart: false));
      await _advance(t);
      for (final e in [photo, video, doc]) {
        final bubble = find.byKey(ValueKey('bubble-${e.id}'));
        await t.ensureVisible(bubble);
        await _advance(t);
        await t.tap(
          bubble,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await _advance(t, 5);
        final menu = find.byKey(const ValueKey('desktop-menu'));
        expect(menu, findsOneWidget);
        expect(find.text('用窗口打开'), e == doc ? findsNothing : findsOneWidget);
        expect(find.text('另存为…'), findsOneWidget);
        expect(find.text('打开方式…'), findsOneWidget);
        expect(find.text('在文件夹中显示'), findsOneWidget);
        await t.tap(find.text('复制'));
        await _until(
          t,
          () => calls.any(
            (v) =>
                v.method == 'copyAttachment' && v.arguments['path'] == e.path,
          ),
          '复制附件',
        );
        await _advance(t);
        final drag = await t.startGesture(
          t.getCenter(bubble),
          kind: PointerDeviceKind.mouse,
        );
        await t.pump(const Duration(milliseconds: 440));
        await drag.moveBy(const Offset(-44, 10));
        await t.pump();
        await drag.up();
        await _until(
          t,
          () => calls.any(
            (v) => v.method == 'dragFile' && v.arguments['path'] == e.path,
          ),
          '外拖附件',
        );
        expect(find.byKey(const ValueKey('selection-count')), findsNothing);
        expect(find.byType(Dialog), findsNothing);
      }
      expect(calls.where((v) => v.method == 'openMediaWindow'), isEmpty);
      final b = find.byKey(ValueKey('bubble-${photo.id}'));
      await t.ensureVisible(b);
      await _advance(t);
      await t.tap(b, kind: PointerDeviceKind.mouse);
      await _until(
        t,
        () => calls.any((v) => v.method == 'openMediaWindow'),
        '点击打开窗口',
      );
      final open = calls.singleWhere((v) => v.method == 'openMediaWindow');
      expect(open.arguments['id'], photo.id);
      expect((open.arguments['items'] as List).map((e) => e['path']), [
        photo.path,
        video.path,
      ]);
      expect(find.byType(Dialog), findsNothing);
      expect(calls.where((v) => v.method == 'dragFile'), hasLength(3));
      pc.onChatReset?.call();
      await _advance(t, 3);
      expect(calls.where((v) => v.method == 'closeMediaWindow'), isEmpty);
      pc.onMediaRemoved?.call(video);
      await _advance(t, 3);
      expect(
        calls.singleWhere((v) => v.method == 'discardMedia').arguments['id'],
        video.id,
      );
      pc.onSealing?.call(photo);
      await _advance(t, 3);
      expect(calls.where((v) => v.method == 'closeMediaWindow'), hasLength(1));
    });
  }, skip: !Platform.isWindows);

  testWidgets('编辑独立于原图，转发先暂存，仅发送编辑结果且关闭后拒收过期请求', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(1300, 850);
      final original = File('assets/avatar.png').absolute;
      final edited = File('assets/cat.png').readAsBytesSync();
      final entry = Entry(
        id: newId(),
        mine: true,
        date: DateTime.now(),
        fileName: '原图.png',
        path: original.path,
        peerKey: pc.chatKey,
      );
      pc.messages.add(entry);
      final calls = <MethodCall>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
        calls.add(call);
        if ([
          'isForeground',
          'openPhotoEditor',
          'openMediaWindow',
        ].contains(call.method)) {
          return true;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
      );
      await t.pumpWidget(AirSubApp(controller: pc, autoStart: true));
      await _advance(t);
      Future<Object?> signal(String method, Object args) async {
        var ready = false;
        Object? value;
        const codec = StandardMethodCodec();
        unawaited(
          messenger.handlePlatformMessage(
            PlatformBridge.channel.name,
            codec.encodeMethodCall(MethodCall(method, args)),
            (data) {
              if (data != null) value = codec.decodeEnvelope(data);
              ready = true;
            },
          ),
        );
        await _until(t, () => ready, method);
        await _advance(t, 3);
        return value;
      }

      final photo = find.byKey(ValueKey('media-bubble-${entry.id}'));
      await t.tap(photo, kind: PointerDeviceKind.mouse);
      await _until(
        t,
        () => calls.any((m) => m.method == 'openMediaWindow'),
        '查看原图',
      );
      final session = calls
          .singleWhere((m) => m.method == 'openMediaWindow')
          .arguments['session'];
      expect(
        await signal('requestEditor', {
          'session': session,
          'id': entry.id,
          'turns': 1,
        }),
        true,
      );
      final open = calls
          .singleWhere((m) => m.method == 'openPhotoEditor')
          .arguments;
      expect(open['path'], original.path);
      expect(open['turns'], 1);
      await t.tap(
        photo,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await _advance(t, 5);
      await t.tap(find.text('编辑'));
      await _until(
        t,
        () => calls.where((m) => m.method == 'openPhotoEditor').length == 2,
        '同一图片重新激活编辑器',
      );
      expect(
        calls
            .lastWhere((m) => m.method == 'openPhotoEditor')
            .arguments['session'],
        open['session'],
      );
      final active = open['session'];
      expect(
        await signal('requestEditor', {
          'session': -1,
          'id': entry.id,
          'turns': 0,
        }),
        false,
      );
      final targets =
          await signal('editorTargets', {'session': active}) as List;
      expect(targets.single['key'], pc.chatKey);
      final args = {'session': active, 'target': pc.chatKey, 'png': edited};
      expect(await signal('forwardEdited', args), true);
      expect(phone.messages, hasLength(2));
      expect(find.byKey(const ValueKey('attachment-tray')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('send-message')));
      await _until(
        t,
        () =>
            phone.messages.length == 3 &&
            pc.messages.last.delivery == Delivery.sent,
        '发送副本',
      );
      expect(phone.messages.last.fileName, '图片标注.png');
      expect(File(phone.messages.last.path!).readAsBytesSync(), edited);
      expect(pc.messages.last.path, isNot(original.path));
      expect(File(pc.messages.last.path!).readAsBytesSync(), edited);
      expect(original.readAsBytesSync(), isNot(edited));
      await signal('editorClosed', active);
      expect(await signal('forwardEdited', args), false);
      expect(find.byKey(const ValueKey('attachment-tray')), findsNothing);
      expect(calls.where((m) => m.method == 'closeMediaWindow'), isEmpty);
    });
  }, skip: !Platform.isWindows);

  testWidgets('电脑在气泡外长按划选、撤回范围、自动滚动、松手和退出', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(1460, 900);
      await t.runAsync(() async {
        for (int i = 0; i < 27; i++) {
          await pc.enqueueText('拖动范围 $i');
        }
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await t.pumpWidget(AirSubApp(controller: pc, autoStart: false));
      await _advance(t, 16);
      final chat = find.byKey(const PageStorageKey('conversation'));
      final box = t.getRect(chat);
      final start = Offset(box.center.dx, t.getCenter(find.text('拖动范围 26')).dy);
      final drag = await t.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryMouseButton,
      );
      await t.pump(const Duration(milliseconds: 345));
      await _advance(t, 4);
      expect(find.text('已选 1 条'), findsOneWidget);
      expect(find.byKey(const ValueKey('bubble-menu')), findsNothing);
      await drag.moveTo(t.getCenter(find.text('拖动范围 23')));
      await _advance(t, 4);
      expect(find.text('已选 4 条'), findsOneWidget);
      await drag.moveTo(t.getCenter(find.text('拖动范围 25')));
      await _advance(t, 4);
      expect(find.text('已选 2 条'), findsOneWidget);
      await drag.moveTo(box.topCenter + const Offset(0, 3));
      for (int i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      final controller = t.widget<ListView>(chat).controller!;
      expect(controller.offset, greaterThan(200));
      await drag.up();
      await _advance(t, 5);
      final stopped = controller.offset;
      final count = t
          .widget<Text>(find.byKey(const ValueKey('selection-count')))
          .data!;
      expect(int.parse(count.split(' ')[1]), greaterThan(5));
      await _advance(t, 6);
      expect(controller.offset, closeTo(stopped, .1));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await _advance(t);
      expect(find.byKey(const ValueKey('selection-count')), findsNothing);
    });
  });

  testWidgets('手机悬浮菜单选择消息，按时间复制、批量收藏和删除，不包含阅后内容', (t) async {
    await _paired(t, (pc, c) async {
      t.view.physicalSize = const Size(360, 792);
      String? copied;
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = call.arguments['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await t.runAsync(() async {
        await pc.enqueueBurnText('不准复制');
      });
      await _until(t, () => c.messages.length == 3, '收到阅后');
      await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
      await _advance(t, 12);
      final a = c.messages[0], b = c.messages[1], hidden = c.messages[2];
      Future<void> start() async {
        await t.longPress(find.byKey(ValueKey('bubble-${b.id}')));
        await _advance(t, 6);
        await t.tap(find.text('多选'));
        await _advance(t, 7);
        expect(find.text('已选 1 条'), findsOneWidget);
        await t.tap(find.byKey(ValueKey('message-row-${a.id}')));
        await _advance(t, 5);
        expect(find.text('已选 2 条'), findsOneWidget);
      }

      await start();
      await t.tapAt(t.getCenter(find.byType(ParticleVeil)));
      await _advance(t, 6);
      expect(find.text('已选 3 条'), findsOneWidget);
      expect(hidden.readAt, isNull);
      for (final label in ['复制', '收藏']) {
        expect(
          t.widget<TextButton>(find.byKey(ValueKey('batch-$label'))).onPressed,
          isNull,
        );
      }
      expect(find.text('不准复制'), findsNothing);
      await t.tap(find.byKey(ValueKey('message-row-${hidden.id}')));
      await _advance(t, 5);
      await t.tap(find.byKey(const ValueKey('batch-复制')));
      await _advance(t, 9);
      expect(copied, '${a.text}\n${b.text}');
      await _advance(t, 38);
      await start();
      await t.tap(find.byKey(const ValueKey('batch-收藏')));
      await _until(t, () => a.star && b.star, '收藏两条');
      await _until(
        t,
        () => find.byKey(const ValueKey('selection-count')).evaluate().isEmpty,
        '收藏结束',
      );
      await _advance(t);
      expect(hidden.star, isFalse);
      await start();
      await t.tap(find.byKey(const ValueKey('batch-删除')));
      await _advance(t, 7);
      expect(find.text('确定要删除选中的 2 条消息吗？'), findsOneWidget);
      expect(
        t.widget<Checkbox>(find.byKey(const ValueKey('delete-for-both'))).value,
        isFalse,
      );
      await t.tap(find.byKey(const ValueKey('confirm-delete')));
      await _until(t, () => c.messages.length == 1, '本机批量删除');
      await _advance(t, 14);
      expect(pc.messages.length, 3);
      expect(c.messages.single, hidden);
      expect(hidden.readAt, isNull);
    });
  }, variant: mobile);

  for (final desktop in [true, false]) {
    testWidgets('剪贴板直拷不弹窗，清空仅移除本机当前会话确认过的文字 desktop=$desktop', (t) async {
      await _paired(t, (pc, phone) async {
        final c = desktop ? pc : phone;
        final other = desktop ? phone : pc;
        t.view.physicalSize = desktop
            ? const Size(1460, 900)
            : const Size(360, 792);
        String? copied;
        final messenger = t.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied = call.arguments['text'] as String;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await t.runAsync(() async {
          await c.favorite(c.messages.first);
          await c.enqueueBurnText('阅后留在聊天');
        });
        await _until(t, () => other.messages.length == 3, '收到阅后');
        await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
        await _advance(t);
        await t.tap(find.text('剪贴板'));
        await _advance(t);
        expect(find.text('阅后留在聊天'), findsNothing);
        await t.tap(find.text('周末出发'));
        await _advance(t);
        expect(copied, '周末出发');
        expect(find.byType(AlertDialog), findsNothing);
        await t.longPress(find.text('我来带相机'));
        await _advance(t);
        expect(find.byKey(const ValueKey('bubble-menu')), findsNothing);
        if (desktop) {
          await t.tap(
            find.text('周末出发'),
            kind: PointerDeviceKind.mouse,
            buttons: kSecondaryMouseButton,
          );
          await _advance(t);
          expect(find.byKey(const ValueKey('bubble-menu')), findsNothing);
        }
        final beforeClear = copied;
        Future<void> openClear() async {
          expect(find.byKey(const ValueKey('clear-clipboard')), findsNothing);
          await t.tap(find.byTooltip('更多').first);
          await _advance(t);
          expect(find.text('添加设备'), findsNothing);
          expect(find.text('暂停连接'), findsNothing);
          expect(find.text('打开接收目录'), findsNothing);
          await t.tap(find.byKey(const ValueKey('clear-clipboard')));
          await _advance(t);
        }

        await openClear();
        await t.tap(find.text('取消'));
        await _advance(t);
        expect(c.clipboardEntries.length, 2);
        await openClear();
        await t.runAsync(() async {
          await other.enqueueText('确认之后收到');
        });
        await _until(t, () => c.messages.length == 4, '有新增');
        await t.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('清空全部'),
          ),
        );
        await _until(t, () => c.messages.length == 2, '清空已确认的两条');
        await _advance(t);
        expect(c.clipboardEntries.single.text, '确认之后收到');
        expect(c.messages.any((e) => e.ephemeral), isTrue);
        expect(other.messages, hasLength(4));
        expect(copied, beforeClear);
        await t.runAsync(() async {
          expect(await c.library.read(), hasLength(2));
        });
      });
    });
  }

  for (final desktop in [true, false]) {
    testWidgets('右上角菜单只列出当前页面的专属操作 desktop=$desktop', (t) async {
      await _paired(t, (pc, phone) async {
        final c = desktop ? pc : phone;
        t.view.physicalSize = desktop
            ? const Size(1460, 900)
            : const Size(360, 792);
        await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
        await _advance(t);
        for (var i = 0; i < 4; i++) {
          if (i > 0) {
            final tab = (desktop
                ? const ['', '全部文件', '剪贴板', '我的收藏']
                : const ['', '文件', '剪贴板', '收藏'])[i];
            await t.tap(find.text(tab).first);
            await _advance(t);
          }
          expect(find.text('清空全部'), findsNothing);
          await t.tap(find.byTooltip('更多').first);
          await _advance(t);
          expect(find.text('清空全部'), i == 2 ? findsOneWidget : findsNothing);
          expect(
            find.text('打开接收目录'),
            i == 1 && desktop ? findsOneWidget : findsNothing,
          );
          expect(find.text('添加设备'), i == 0 ? findsOneWidget : findsNothing);
          expect(find.text('暂停连接'), i == 0 ? findsOneWidget : findsNothing);
          await t.binding.handlePopRoute();
          await _advance(t);
        }
      });
    });
  }

  testWidgets('倒计时连续进度，十秒切到九秒时圆环位置保持不变', (t) async {
    await _paired(t, (pc, phone) async {
      t.view.physicalSize = const Size(360, 792);
      final now = DateTime.now();
      pc.messages.add(
        Entry(
          id: 'clock',
          mine: true,
          peerKey: pc.link.peerKey,
          readAt: now,
          date: now,
          burnSeconds: 10,
        ),
      );
      await t.pumpWidget(AirSubApp(controller: pc, autoStart: false));
      await t.pump(const Duration(milliseconds: 105));
      final ring = find.byKey(const ValueKey('expiry-ring'));
      final x = t.getCenter(ring).dx;
      expect(find.byKey(const ValueKey('expiry-digit-10')), findsOneWidget);
      await t.pump(const Duration(milliseconds: 951));
      await t.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('expiry-digit-9')), findsOneWidget);
      expect(find.byKey(const ValueKey('expiry-digit-10')), findsOneWidget);
      await t.pump(const Duration(milliseconds: 205));
      expect(find.byKey(const ValueKey('expiry-digit-10')), findsNothing);
      expect(t.getCenter(ring).dx, closeTo(x, .1));
      expect(find.byKey(const ValueKey('expiry-digit-9')), findsOneWidget);
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('expiry-digit-8')), findsOneWidget);
    });
  });
}
