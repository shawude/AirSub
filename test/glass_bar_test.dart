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
}
