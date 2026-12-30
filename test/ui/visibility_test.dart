import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/network/lan_link.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _VisibleLink extends Fake implements LanLink {
  final sent = <Receipt>[];
  @override
  String get peerKey => 'paired-device';
  @override
  String get peerName => '另一台设备';
  @override
  Uint8List? get peerAvatar => null;
  @override
  String get peerIp => '127.0.0.1';
  @override
  List<String> get localIps => ['127.0.0.1'];
  @override
  String? get code => null;
  @override
  bool get paired => true;
  @override
  bool get online => true;
  @override
  bool get running => true;
  @override
  bool get supportsReceipts => true;
  @override
  bool get supportsBurn => true;
  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
  @override
  void discover() {}
  @override
  Future<void> sendReceipt(String id, String type, DateTime at) async {
    sent.add(Receipt(id, peerKey, type, at));
  }
}

class _ReceiptStore extends Fake implements Library {
  final written = <Receipt>[];
  final completed = <Receipt>[];
  @override
  Future<void> changeWithReceipt(
    Entry e,
    Receipt r, {
    bool remove = false,
  }) async {
    expect(remove, isFalse);
    expect(e.id, r.id);
    expect(e.readAt, r.at);
    written.add(r);
  }

  @override
  Future<void> completeReceipt(Receipt r) async => completed.add(r);
  @override
  Future<void> writePrefs(Map<String, Object?> settings) async {}
  @override
  Future<void> close() async {}
}

void main() {
  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.android,
    TargetPlatform.iOS,
  ]) {
    final desktop = platform == TargetPlatform.windows;
    final ios = platform == TargetPlatform.iOS;
    testWidgets(
      '${platform.name} issues one receipt only for sustained foreground visibility',
      (tester) async {
        final store = _ReceiptStore();
        final link = _VisibleLink();
        final c =
            TransferController(
                desktop: desktop,
                ios: ios,
                home: Directory.systemTemp,
                inbox: Directory.systemTemp,
                library: store,
                loopback: true,
              )
              ..link = link
              ..ready = true
              ..name = '本机';
        final date = DateTime(2026, 1, 2, 3, 4, 5);
        Entry incoming(int i) => Entry(
          id: 'incoming-$i',
          text: '收到的消息 $i',
          date: date.subtract(Duration(seconds: 32 - i)),
          peerKey: link.peerKey,
          mine: false,
          canReceipt: true,
        );
        final history = List.generate(30, incoming);
        final fromMe = Entry(
          id: 'outgoing',
          text: '此前发出的消息',
          date: date.subtract(const Duration(seconds: 2)),
          readAt: DateTime(2026, 1, 2, 3, 7, 8),
          peerKey: link.peerKey,
          mine: true,
          canReceipt: true,
        );
        final sealed = Entry(
          id: 'private',
          date: date.subtract(const Duration(seconds: 1)),
          peerKey: link.peerKey,
          mine: false,
          burnSeconds: 10,
          canReceipt: true,
        );
        final latest = incoming(32);
        c.messages.addAll([...history, fromMe, sealed, latest]);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = desktop
            ? const Size(1180, 800)
            : const Size(390, 844);
        addTearDown(tester.view.reset);

        final messenger = tester.binding.defaultBinaryMessenger;
        const bridge = PlatformBridge.channel;
        var active = false, checks = 0, secureChecks = 0;
        messenger.setMockMethodCallHandler(bridge, (call) async {
          if (call.method == 'secureViewer') {
            if (call.arguments['enabled'] == true) secureChecks++;
            return false;
          }
          if (call.method == 'isForeground') {
            checks++;
            return active;
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
        Future<void> foreground(bool value) async {
          await messenger.handlePlatformMessage(
            bridge.name,
            bridge.codec.encodeMethodCall(
              MethodCall('foregroundChanged', value),
            ),
            null,
          );
          expect(c.foreground, value);
        }

        // Advance frames separately, so each sample can await native focus
        // and storage replies before the next visibility check.
        Future<void> waitSamples(int count) async {
          for (var i = 0; i < count; ++i) {
            await tester.pump(const Duration(milliseconds: 160));
          }
        }

        Future<void> tap(Finder finder) async {
          await tester.tap(finder);
          await tester.pump();
          for (int i = 0; i < 7; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
        }

        try {
          // autoStart intentionally stays on to exercise the native focus
          // event and query. Only the network and local store are substitutes.
          await tester.pumpWidget(AirSubApp(controller: c));
          await foreground(false);
          await waitSamples(6);
          final chat = find.byKey(const PageStorageKey('conversation'));
          final viewport = tester.getRect(chat);
          final scroll = tester.widget<ListView>(chat).controller!;
          expect(
            viewport.contains(tester.getCenter(find.text(latest.text!))),
            isTrue,
          );
          expect(find.text('2026-01-02 03:04:05'), findsOneWidget);
          expect(find.byTooltip('已读  2026-01-02 03:07:08'), findsOneWidget);
          final cover = find.byKey(const ValueKey('sealed-private'));
          expect(viewport.contains(tester.getCenter(cover)), isTrue);
          expect(find.text('10 秒'), findsOneWidget);
          expect(checks, 0);
          expect(store.written, isEmpty);

          // A cached row has a real render object. Its existence alone must
          // never count as a read, even when all the active rows are marked.
          Finder textOf(Entry e) => find.text(e.text!, skipOffstage: false);
          final cached = history.reversed.firstWhere((e) {
            final text = textOf(e);
            return text.evaluate().isNotEmpty &&
                tester.getRect(text).bottom < viewport.top - 12;
          });
          await foreground(true);
          await waitSamples(6);
          expect(checks, greaterThan(0));
          expect(link.sent, isEmpty);
          expect(latest.readAt, isNull);

          if (ios) {
            await tap(cover);
            expect(secureChecks, 1);
            expect(find.text('停止录屏或镜像后再查看'), findsOneWidget);
            expect(sealed.expiresAt, isNull);
            expect(sealed.readAt, isNull);
            expect(link.sent, isEmpty);
          }
          await tap(find.byTooltip('更多'));
          await tap(find.text('设置'));
          expect(
            find.byKey(const ValueKey('profile-nickname')),
            findsOneWidget,
          );
          active = true;
          await waitSamples(6);
          expect(store.written, isEmpty);
          expect(latest.readAt, isNull);
          active = false;
          await tap(find.text('取消'));
          await waitSamples(1);
          active = true;
          await waitSamples(2);
          expect(link.sent, isEmpty);
          // An interrupted glance must not be combined with a later glance.
          await foreground(false);
          await foreground(true);
          await waitSamples(2);
          expect(link.sent, isEmpty);
          await waitSamples(4);
          expect(latest.readAt, isNotNull);
          expect(link.sent.where((r) => r.id == latest.id), hasLength(1));
          expect(cached.readAt, isNull);
          expect(history.first.readAt, isNull);
          expect(sealed.readAt, isNull);
          expect(sealed.expiresAt, isNull);

          // The list is reversed. Move the previously cached bubble to its
          // center, then return to the newest messages to check deduplication.
          scroll.jumpTo(
            viewport.center.dy - tester.getCenter(textOf(cached)).dy,
          );
          await tester.pump();
          expect(viewport.contains(tester.getCenter(textOf(cached))), isTrue);
          await waitSamples(6);
          expect(cached.readAt, isNotNull);
          scroll.jumpTo(0);
          await tester.pump();
          await waitSamples(7);
          expect(history.first.readAt, isNull);
          expect(sealed.readAt, isNull);
          expect(link.sent.every((r) => r.type == 'read'), isTrue);
          final ids = link.sent.map((r) => r.id).toList();
          expect(ids.toSet(), hasLength(ids.length));
          expect(ids, containsAll([latest.id, cached.id]));
          expect(ids, isNot(contains(fromMe.id)));
          expect(ids, isNot(contains(sealed.id)));
          expect(store.written.map((r) => r.id), orderedEquals(ids));
          expect(store.completed.map((r) => r.id), orderedEquals(ids));
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await c.shutdown();
          c.dispose();
        }
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }
}
