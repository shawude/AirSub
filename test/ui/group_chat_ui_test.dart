import 'dart:async';
import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

Future<void> _advance(WidgetTester t, [int frames = 12]) async {
  for (int i = 0; i < frames; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _wait(WidgetTester t, bool Function() done, String note) async {
  for (var i = 0; i < 250 && !done(); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 14)),
    );
    await t.pump(const Duration(milliseconds: 36));
  }
  expect(done(), isTrue, reason: note);
}

void main() {
  testWidgets(
    '创建群聊、收发、查看成员、编辑、私聊切换与解散',
    (t) async {
      final desktop = defaultTargetPlatform == TargetPlatform.windows;
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = desktop
          ? const Size(1200, 812)
          : const Size(360, 792);
      addTearDown(t.view.reset);
      final dir = Directory.systemTemp.createTempSync('airsub-group-ui-');
      final clients = <TransferController>[];
      late TransferController a, b, c;
      await t.runAsync(() async {
        Future<TransferController> device(String name, [int? port]) async {
          final folder = Directory(p.join(dir.path, name));
          final app = TransferController(
            desktop: port == null && desktop,
            ios: defaultTargetPlatform == TargetPlatform.iOS,
            home: folder,
            inbox: folder,
            loopback: true,
            library: await Library.open(folder),
            testPeerPort: port,
          );
          clients.add(app);
          await app.init();
          app.name = name;
          app.link.rename(name);
          app.appearance = desktop ? Appearance.light : Appearance.dark;
          await app.start();
          return app;
        }

        Future<void> pair(TransferController app) async {
          await app.link.connectQr(a.link.pairingQr!);
          for (int i = 0; i < 250 && !a.link.qrRequest; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 14));
          }
          await a.link.confirm();
          for (
            int i = 0;
            i < 250 && (!a.link.online || !app.link.online);
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 14));
          }
          expect(a.link.online && app.link.online, isTrue);
        }

        a = await device('书房电脑');
        b = await device('随身手机', a.link.port);
        await pair(b);
        await a.selectDevice(null);
        c = await device('客厅平板', a.link.port);
        await pair(c);
      });
      try {
        final direct = a.chatKey!;
        a.draft = '私聊草稿';
        await t.pumpWidget(AirSubApp(controller: a, autoStart: false));
        await _advance(t);
        await t.tap(find.byTooltip('更多'));
        await _advance(t);
        await t.tap(find.text('发起群聊').last);
        await _advance(t);
        final submit = find.byKey(const ValueKey('submit-group'));
        expect(t.widget<FilledButton>(submit).onPressed, isNull);
        await t.enterText(find.byKey(const ValueKey('group-name')), '周末徒步');
        if (!desktop) {
          t.view.viewInsets = const FakeViewPadding(bottom: 304);
          await _advance(t);
          expect(t.getBottomRight(submit).dy, lessThan(792 - 304));
          t.view.physicalSize = const Size(740, 340);
          t.view.viewInsets = const FakeViewPadding(bottom: 214);
          await _advance(t);
          expect(t.takeException(), isNull);
          t.view.physicalSize = const Size(360, 792);
          t.view.resetViewInsets();
          await _advance(t);
          expect(
            t
                .widget<TextField>(find.byKey(const ValueKey('group-name')))
                .controller!
                .text,
            '周末徒步',
          );
        }
        for (final device in a.link.pairedDevices) {
          await t.tap(find.byKey(ValueKey('invite-${device.key}')));
          await _advance(t, 3);
        }
        expect(find.text('已选 2'), findsOneWidget);
        await t.tap(submit);
        await _wait(
          t,
          () =>
              a.currentGroup != null &&
              b.groups.isNotEmpty &&
              c.groups.isNotEmpty,
          '自动入群',
        );
        await _advance(t);
        final room = a.currentGroup!;
        expect(find.text('和群成员打个招呼'), findsOneWidget);
        expect(a.draft, isEmpty);
        expect(a.burnMode, isFalse);
        expect(find.text('阅后即焚'), findsNothing);
        await t.runAsync(() async {
          await b.selectChat(room.key);
          await c.selectChat(room.key);
          await b.enqueueText('周六八点集合，可以吗？');
        });
        await _wait(t, () => a.messages.isNotEmpty, '收到群聊消息');
        await _advance(t);
        final chat = find.byKey(const PageStorageKey('conversation'));
        expect(
          find.descendant(of: chat, matching: find.text('随身手机')),
          findsOneWidget,
        );
        await t.enterText(find.byType(TextField).first, '我带相机。');
        await t.tap(find.byKey(const ValueKey('send-message')));
        await _wait(
          t,
          () =>
              a.messages.length == 2 &&
              a.messages.last.delivery == Delivery.sent,
          '界面发送群消息',
        );
        await _advance(t);
        expect(a.messages.last.status, '全部送达');
        await _wait(
          t,
          () => find.text('全部送达').evaluate().isNotEmpty,
          '刷新全员送达状态',
        );
        await _advance(t);
        await t.tap(find.text('全部送达'));
        await _advance(t);
        expect(find.text('发送详情'), findsOneWidget);
        expect(find.text('已送达'), findsNWidgets(2));
        await t.tap(find.text('完成'));
        await _advance(t);
        await t.tap(find.byTooltip('群聊信息'));
        await _advance(t);
        expect(find.text('群主 · 在线'), findsOneWidget);
        await t.tap(find.text('编辑群聊'));
        await _advance(t, 18);
        await t.enterText(find.byKey(const ValueKey('group-name')), '周末徒步队');
        await _advance(t, 2);
        expect(t.widget<FilledButton>(submit).onPressed, isNotNull);
        await t.tap(submit);
        await _wait(t, () => c.peer == '周末徒步队', '群名同步');
        await _advance(t);
        await t.enterText(find.byType(TextField).first, '群草稿');
        await t.tap(find.text('周末徒步队').last);
        await _advance(t);
        final privateTile = find.byKey(ValueKey('select-device-$direct'));
        await t.ensureVisible(privateTile);
        await t.tap(privateTile);
        await _wait(t, () => a.chatKey == direct && !a.switching, '切回私聊');
        await _advance(t);
        expect(a.draft, '私聊草稿');
        expect(a.messages, isEmpty);
        await t.tap(find.text(a.peer).last);
        await _advance(t);
        final groupTile = find.byKey(ValueKey('select-group-${room.key}'));
        await t.ensureVisible(groupTile);
        await t.tap(groupTile);
        await _wait(t, () => a.currentGroup != null && !a.switching, '切回群聊');
        await _advance(t);
        expect(a.draft, '群草稿');
        await t.tap(find.byTooltip('群聊信息'));
        await _advance(t);
        await t.tap(find.text('解散群聊'));
        await _advance(t, 18);
        expect(find.text('解散「周末徒步队」？'), findsOneWidget);
        await t.tap(find.text('解散群聊').last);
        await _wait(t, () => a.groups.isEmpty, '群主本机解散');
        await _wait(t, () => clients.every((app) => app.groups.isEmpty), '解散');
        await _advance(t);
        expect(a.chatKey, direct);
        expect(a.draft, '私聊草稿');
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        await _advance(t);
        var done = false;
        await t.runAsync(() async {
          unawaited(() async {
            await Future.wait(clients.map((app) => app.shutdown()));
            await dir.delete(recursive: true);
            done = true;
          }());
        });
        await _wait(t, () => done, '关闭本机测试节点');
      }
    },
    variant: TargetPlatformVariant({
      TargetPlatform.windows,
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
