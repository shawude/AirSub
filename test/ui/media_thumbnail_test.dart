import 'dart:async';
import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/photo_group.dart';
import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/private_link.dart';

class _Link extends PrivateLink {
  @override
  String get peerKey => 'pair';
  @override
  String get peerName => '手机';
  @override
  String get peerIp => '127.0.0.1';
  @override
  Uint8List? get peerAvatar => null;
  @override
  List<String> get localIps => [peerIp];
  @override
  bool get paired => true;
  @override
  bool get online => true;
  @override
  bool get supportsBurn => true;
  @override
  bool get supportsReceipts => false;
  @override
  String? get code => null;
  @override
  Future<void> stop() async {}
}

class _Store extends Fake implements Library {
  @override
  Future<void> writePrefs(Map<String, Object?> settings) async {}
  @override
  Future<void> close() async {}
}

Future<void> _wait(WidgetTester t, bool Function() ready) async {
  for (int i = 0; i < 150 && !ready(); i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await t.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
}

void main() {
  const portrait = 'docs/images/android-group-chat.png';
  const landscape = 'docs/images/windows-chat.png';
  const small = 'assets/cat.png';
  const size = Size(1260, 870);
  Finder thumb(String path) => find.byKey(ValueKey('thumbnail-$path'));
  RawImage image(WidgetTester t, String path) =>
      t.widget<RawImage>(thumb(path));
  TransferController client(WidgetTester t) {
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(t.view.reset);
    final c =
        TransferController(
            desktop: true,
            home: Directory.systemTemp,
            inbox: Directory.systemTemp,
            library: _Store(),
            loopback: true,
          )
          ..link = _Link()
          ..ready = true;
    addTearDown(c.shutdown);
    return c;
  }

  testWidgets('竖屏截图和宽图解码后能覆盖相册，展开复用封面，切换 DPI 后更新', (t) async {
    final c = client(t);
    const paths = [portrait, landscape, small, 'assets/avatar.png'];
    for (var i = 0; i < paths.length; i++) {
      c.messages.add(
        Entry(
          id: 'p$i',
          mine: false,
          peerKey: c.chatKey,
          date: DateTime.now(),
          path: paths[i],
          fileName: '$i.png',
          photoGroup: PhotoGroup('photos', i, paths.length),
        ),
      );
    }
    await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
    await t.pumpAndSettle();
    await _wait(
      t,
      () => paths.take(3).every((p) => thumb(p).evaluate().isNotEmpty),
    );
    expect(thumb(paths.last), findsNothing);
    final cover = image(t, portrait).image!;
    expect(cover.width, greaterThan(t.getSize(thumb(portrait)).width));
    expect(cover.height / cover.width, closeTo(1950 / 900, .01));
    expect(
      image(t, landscape).image!.height,
      greaterThan(t.getSize(thumb(landscape)).height),
    );
    expect(image(t, small).image!.width, 160);
    await t.tap(find.text('展开 4'));
    await t.pumpAndSettle();
    await _wait(t, () => thumb(paths.last).evaluate().isNotEmpty);
    expect(image(t, portrait).image, same(cover));
    final initialWidth = cover.width;
    t.view
      ..physicalSize = size * 3
      ..devicePixelRatio = 3;
    await t.pump();
    await _wait(t, () => image(t, portrait).image!.width > initialWidth);
    final frame = image(t, portrait).image!;
    expect(
      frame.width,
      greaterThanOrEqualTo(t.getSize(thumb(portrait)).width * 3),
    );
    expect(frame.height, lessThanOrEqualTo(1280));
    expect(frame.width * frame.height, lessThan(600000));
    await t.pumpWidget(const SizedBox.shrink());
    expect(frame.debugDisposed, isTrue);
  });

  testWidgets('DPI 变化时丢弃仍在解码的旧视频封面，按新尺寸请求', (t) async {
    final c = client(t);
    const movie = 'test.mp4';
    c.messages.add(
      Entry(
        id: 'video',
        mine: true,
        peerKey: c.chatKey,
        date: DateTime.now(),
        fileName: movie,
        path: movie,
      ),
    );
    final first = Completer<Uint8List>();
    final edges = <int>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
      if (call.method != 'videoThumbnail') return null;
      edges.add(call.arguments['edge'] as int);
      return edges.length == 1
          ? first.future
          : File(portrait).readAsBytesSync();
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
    );
    await t.pumpWidget(AirSubApp(controller: c, autoStart: false));
    await t.pump();
    expect(edges, hasLength(1));
    t.view
      ..physicalSize = size * 2
      ..devicePixelRatio = 2;
    await t.pump();
    first.complete(File(landscape).readAsBytesSync());
    await _wait(t, () => thumb(movie).evaluate().isNotEmpty);
    expect(edges, hasLength(2));
    expect(edges.last, greaterThan(edges.first));
    expect(edges.last, lessThanOrEqualTo(1280));
    final poster = image(t, movie).image!;
    expect(poster.height, greaterThan(poster.width));
    expect(
      poster.width,
      greaterThanOrEqualTo(t.getSize(thumb(movie)).width * 2),
    );
    await t.pumpWidget(const SizedBox.shrink());
  });
}
