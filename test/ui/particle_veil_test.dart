import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:airsub/src/ui/app.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const capture = ValueKey('covered-fixture');
  const payload = Text('private content must never be built while covered');
  Widget host({
    bool reveal = false,
    bool ticker = true,
    bool reduce = false,
    bool mine = false,
    bool image = false,
    bool dark = false,
  }) {
    return MaterialApp(
      theme: makeTheme(dark),
      home: Scaffold(
        body: Center(
          child: MediaQuery(
            data: MediaQueryData(disableAnimations: reduce),
            child: TickerMode(
              enabled: ticker,
              child: RepaintBoundary(
                key: capture,
                child: ParticleVeil(
                  mine: mine,
                  image: image,
                  seconds: 15,
                  revealed: reveal,
                  // Deliberately supply a child even for a sealed message.
                  child: payload,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets(
    'The cover never mounts private content and reseals mid-animation',
    (tester) async {
      await tester.pumpWidget(host());
      await tester.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      expect(find.byWidget(payload, skipOffstage: false), findsNothing);
      expect(find.text('15 秒'), findsOneWidget);
      await tester.pumpWidget(host(reveal: true));
      await tester.pump(const Duration(milliseconds: 70));
      expect(find.byWidget(payload), findsOneWidget);
      await tester.pumpWidget(host());
      expect(find.byWidget(payload, skipOffstage: false), findsNothing);
      await tester.pumpWidget(host(reveal: true));
      await tester.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      expect(find.text('15 秒'), findsNothing);
      expect(find.byWidget(payload), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Visible cover flows, TickerMode and reduced motion freeze it', (
    tester,
  ) async {
    Future<Uint8List> coveredPixels() async {
      final box = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(capture),
      );
      return (await tester.runAsync(() async {
        final image = await box.toImage();
        try {
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          return bytes!.buffer.asUint8List();
        } finally {
          image.dispose();
        }
      }))!;
    }

    for (final disabled in ['none', 'ticker', 'reduce']) {
      await tester.pumpWidget(
        host(
          ticker: disabled != 'ticker',
          reduce: disabled == 'reduce',
          mine: true,
          dark: true,
          image: true,
        ),
      );
      await tester.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2),
      );
      final before = await coveredPixels();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final after = await coveredPixels();
      var changed = 0;
      for (var i = 0; i < before.length; i += 4) {
        if (before[i] != after[i]) changed++;
      }
      expect(changed, disabled == 'none' ? greaterThan(100) : 0);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
