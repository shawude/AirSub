import 'package:airsub/src/ui/app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets(
      '240dp selector steps and drags within 5–60 seconds, dark=$dark',
      (tester) async {
        var seconds = 5;
        await tester.pumpWidget(
          MaterialApp(
            theme: makeTheme(dark),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 240,
                  child: StatefulBuilder(
                    builder: (context, update) => DurationSelector(
                      seconds: seconds,
                      onChanged: (value) => update(() => seconds = value),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final buttons = find.byType(IconButton);
        expect(tester.widget<IconButton>(buttons.first).onPressed, isNull);
        await tester.tap(buttons.last);
        await tester.pumpAndSettle();
        expect(seconds, 6);
        final slider = find.byType(Slider);
        final bounds = tester.getRect(slider);
        await tester.dragFrom(
          bounds.centerLeft + const Offset(20, 0),
          Offset(bounds.width, 0),
        );
        await tester.pumpAndSettle();
        expect(seconds, 60);
        expect(tester.widget<IconButton>(buttons.last).onPressed, isNull);
        await tester.tap(buttons.first);
        await tester.pumpAndSettle();
        expect(seconds, 59);
        expect(find.text('59'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final burn in [false, true]) {
    testWidgets('Removal effect completes exactly once, burn=$burn', (
      tester,
    ) async {
      var completed = 0;
      Widget host({required bool reduced}) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Center(
            child: SizedBox(
              width: 180,
              height: 56,
              child: RemovalEffect(
                key: ValueKey(reduced),
                burn: burn,
                mine: burn,
                onFinished: () => completed++,
                child: const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      );
      await tester.pumpWidget(host(reduced: false));
      await tester.pump(const Duration(milliseconds: 160));
      expect(completed, 0);
      expect(
        find.descendant(
          of: find.byType(RemovalEffect),
          matching: find.byType(ShaderMask),
        ),
        burn ? findsOneWidget : findsNothing,
      );
      await tester.pump(const Duration(milliseconds: 340));
      expect(completed, 1);
      await tester.pumpWidget(host(reduced: true));
      expect(completed, 2);
      await tester.pumpAndSettle();
      expect(completed, 2);
      expect(tester.takeException(), isNull);
    });
  }
}
