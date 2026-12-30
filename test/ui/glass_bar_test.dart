import 'package:airsub/src/ui/app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'Quick tap raises the lens, then compresses and settles without a page change',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            bottomNavigationBar: GlassBar(
              index: 0,
              select: (_) => calls++,
              blur: true,
              liquid: true,
              tilt: false,
            ),
          ),
        ),
      );
      final item = find.byIcon(Icons.chat_bubble_rounded);
      double scale() =>
          tester.renderObject<RenderBox>(item).getTransformTo(null).entry(1, 1);
      final rest = scale();
      await tester.tap(item);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 105));
      expect(scale(), greaterThan(rest * 1.09));
      await tester.pump(const Duration(milliseconds: 45));
      await tester.pump(const Duration(milliseconds: 180));
      expect(scale(), lessThan(rest));
      await tester.pumpAndSettle();
      expect(scale(), closeTo(rest, .002));
      expect(calls, 0);
    },
  );

  testWidgets(
    'Long press and drag keep all glyphs above one clipped backdrop',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            extendBody: true,
            body: const Center(child: Text('周末出行清单')),
            bottomNavigationBar: GlassBar(
              index: 0,
              select: (_) {},
              blur: true,
              liquid: true,
              tilt: false,
            ),
          ),
        ),
      );
      void checkOrder() {
        final track = find
            .descendant(of: find.byType(GlassBar), matching: find.byType(Stack))
            .first;
        final layers = tester.widget<Stack>(track).children;
        expect(layers.last, isA<Padding>());
        final foreground = find.byWidget(layers.last);
        for (final name in ['同频', '文件', '剪贴板', '收藏']) {
          expect(
            find.descendant(of: foreground, matching: find.text(name)),
            findsOneWidget,
          );
        }
        final filter = find.descendant(
          of: track,
          matching: find.byType(BackdropFilter),
        );
        expect(filter, findsOneWidget);
        expect(
          find.ancestor(of: filter, matching: find.byType(ClipRRect)),
          findsWidgets,
        );
        expect(tester.widget<BackdropFilter>(filter).filterConfig, isNotNull);
      }

      final touch = await tester.startGesture(
        tester.getCenter(find.text('同频')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      checkOrder();
      await touch.moveTo(tester.getCenter(find.text('剪贴板')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      checkOrder();
      await touch.up();
      await tester.pumpAndSettle();
      checkOrder();
    },
  );
}
