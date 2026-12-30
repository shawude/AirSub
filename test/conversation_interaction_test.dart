import 'dart:async';
import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show SystemChannels, LogicalKeyboardKey;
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
        home: dir,
        inbox: dir,
        library: await Library.open(dir),
        loopback: true,
        testPort: port,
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
    for (
      var i = 0;
      i < 250 && (pc.messages.length != 2 || phone.messages.length != 2);
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 12));
    }
  });
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  try {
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
        for (final item in c.messages) {
          final name = t.getRect(find.byKey(ValueKey('nickname-${item.id}')));
          final avatar = t.getRect(find.byKey(ValueKey('avatar-${item.id}')));
          expect(name.bottom, lessThan(avatar.top));
          expect(name.center.dx, closeTo(avatar.center.dx, .5));
        }
        final mine = c.messages.firstWhere((e) => e.mine);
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
          final window = find.byKey(const ValueKey('bubble-menu'));
          expect(window, findsOneWidget);
          expect(
            t.getRect(window).bottom,
            lessThanOrEqualTo(t.getRect(bubble).top + .1),
          );
        }

        await menu(mine);
        final floating = find.byKey(const ValueKey('bubble-menu'));
        for (final label in ['复制', '收藏', '阅后即焚', '回复', '删除']) {
          expect(
            find.descendant(of: floating, matching: find.text(label)),
            findsOneWidget,
          );
        }
        await t.tap(find.descendant(of: floating, matching: find.text('回复')));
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
        expect(panel.bottom, closeTo(792 - (inset > 103 ? inset : 103), 1));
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
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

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
      await t.tap(find.byTooltip('提前销毁'));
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
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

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

  testWidgets('电脑左键长按划选、撤回范围、自动滚动、松手和退出', (t) async {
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
      final start = t.getCenter(find.text('拖动范围 26'));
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
        await t.tap(find.text('选择'));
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
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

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
