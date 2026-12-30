import 'package:airsub/src/ui/app.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('六个表情逐位显示，保留前导零与重复项，切换会话后隐藏旧版数字', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 568);
    t.binding.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(t.view.reset);
    addTearDown(t.binding.platformDispatcher.clearTextScaleFactorTestValue);
    Future<void> show(String value, {bool dark = false}) => t.pumpWidget(
      MaterialApp(
        theme: makeTheme(dark),
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: PairingComparison(code: value),
            ),
          ),
        ),
      ),
    );
    const key = ValueKey('pairing-comparison');
    String? spoken() => t.widget<Semantics>(find.byKey(key)).properties.label;
    await show('002958');
    expect(find.text('002958'), findsNothing);
    expect(spoken(), '配对码，从左到右，月亮，月亮，熊猫，西瓜，火箭，气球');
    final row = find.descendant(
      of: find.byKey(key),
      matching: find.byType(Image),
    );
    List<String> symbols() => t
        .widgetList<Image>(row)
        .map((image) => (image.image as AssetImage).assetName)
        .toList();
    expect(symbols(), [
      for (final id in ['1f319', '1f319', '1f43c', '1f349', '1f680', '1f388'])
        'assets/pairing-$id.png',
    ]);
    expect(find.text('月亮'), findsNothing);
    expect(find.text('熊猫'), findsNothing);
    expect(t.getCenter(row.at(2)).dx, lessThan(t.getCenter(row.at(3)).dx));
    final toggle = find.byKey(const ValueKey('pairing-toggle-code'));
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(find.text('002958'), findsOneWidget);
    expect(spoken(), '数字配对码，0，0，2，9，5，8');
    await show('134567', dark: true);
    await t.pumpAndSettle();
    expect(find.text('134567'), findsNothing);
    expect(symbols(), [
      for (final id in ['1f34e', '1f697', '1f3b8', '1f680', '1f34c', '1f422'])
        'assets/pairing-$id.png',
    ]);
    expect(find.text('汽车'), findsNothing);
    expect(spoken(), '配对码，从左到右，苹果，汽车，吉他，火箭，香蕉，乌龟');
    expect(t.takeException(), isNull);
  });
}
