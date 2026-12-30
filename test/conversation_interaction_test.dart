import 'dart:async';
import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/gestures.dart';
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
        expect(find.text('仅为自己删除'), findsOneWidget);
        expect(find.text('为双方删除'), findsOneWidget);
        await t.tap(find.text('取消'));
        await _advance(t);
        expect(c.messages, contains(mine));
        await menu(mine);
        await t.tap(find.descendant(of: floating, matching: find.text('删除')));
        await _advance(t);
        await t.tap(find.text('为双方删除'));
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
      expect(find.text('设备管理'), findsOneWidget);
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
    testWidgets('标题打开侧栏设备列表，连接控件归入设置 desktop=$desktop', (t) async {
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
        await t.tap(selected);
        await _advance(t);
        if (!desktop) expect(find.text('设备列表'), findsNothing);
        await t.tap(find.byTooltip('更多'));
        await _advance(t);
        expect(find.text('暂停连接'), findsOneWidget);
        expect(find.text('设备连接'), findsNothing);
        await t.tap(find.text('设置'));
        await _advance(t);
        expect(find.text('设备管理'), findsOneWidget);
        expect(find.byKey(const ValueKey('copy-lan-address')), findsOneWidget);
        expect(find.byKey(const ValueKey('network-switch')), findsOneWidget);
        expect(find.text('解除配对'), findsOneWidget);
        expect(find.text('聊天'), findsOneWidget);
        expect(find.text('通知'), findsOneWidget);
        expect(find.text('存储'), findsOneWidget);
        await t.ensureVisible(find.text('解除配对'));
        await _advance(t);
        await t.tap(find.text('解除配对'));
        await _advance(t);
        expect(find.text('解除与${c.peer}的配对？'), findsOneWidget);
        await t.tap(find.text('取消').last);
        await _advance(t);
        expect(c.link.paired, isTrue);
        await t.tap(find.text('取消'));
        await _advance(t);
        expect(find.byType(AlertDialog), findsNothing);
      });
    });
  }
}
