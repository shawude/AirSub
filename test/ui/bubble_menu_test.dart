import 'package:airsub/src/ui/app.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _body = ValueKey('message-feed');
const _panel = ValueKey('bubble-menu');
const _actions = [
  BubbleAction('copy', '复制', Icons.copy_outlined),
  BubbleAction('reply', '回复', Icons.reply_outlined),
  BubbleAction('favorite', '收藏', Icons.star_border_rounded),
  BubbleAction('burn', '阅后即焚', Icons.local_fire_department_outlined),
  BubbleAction('delete', '删除', Icons.delete_outline, danger: true),
];

Future<void> _mount(
  WidgetTester tester, {
  Size size = const Size(1024, 730),
  bool dark = false,
  double title = 0,
  double keyboard = 0,
  double statusBar = 0,
  double scale = 1,
  bool reducedMotion = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: makeTheme(dark),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          padding: EdgeInsets.only(top: statusBar),
          viewInsets: EdgeInsets.only(bottom: keyboard),
          textScaler: TextScaler.linear(scale),
          disableAnimations: reducedMotion,
        ),
        child: Overlay.wrap(
          child: Column(
            children: [
              SizedBox(height: title),
              Expanded(child: child!),
            ],
          ),
        ),
      ),
      home: const Scaffold(body: SizedBox.expand(key: _body)),
    ),
  );
  await tester.pumpAndSettle();
}

Future<String?> _open(
  WidgetTester tester,
  Rect anchor, {
  bool mine = false,
  List<BubbleAction> items = _actions,
}) => showBubbleMenu(
  tester.element(find.byKey(_body)),
  anchor: anchor,
  mine: mine,
  items: items,
);

void main() {
  for (final mine in [false, true]) {
    testWidgets(
      'Aligns to the ${mine ? "right" : "left"} above the bubble under a desktop caption',
      (tester) async {
        await _mount(tester, dark: mine, title: 42);
        final bubble = Rect.fromLTWH(mine ? 720 : 130, 375, 161, 46);
        final selected = _open(tester, bubble, mine: mine);
        await tester.pumpAndSettle();
        final menu = tester.getRect(find.byKey(_panel));
        expect(menu.bottom, closeTo(bubble.top - 5, .1));
        expect(
          mine ? menu.right : menu.left,
          closeTo(mine ? bubble.right : bubble.left, .1),
        );
        expect(
          tester.getCenter(find.text('复制')).dy,
          tester.getCenter(find.text('删除')).dy,
        );
        expect(
          tester.widget<Text>(find.text('回复')).style!.color,
          gray(mine ? 239 : 24),
        );
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer();
        final reply = tester.getCenter(find.text('回复'));
        await mouse.moveTo(reply);
        await tester.pumpAndSettle();
        await mouse.down(reply);
        await mouse.up();
        await mouse.removePointer();
        await tester.pumpAndSettle();
        expect(await selected, 'reply');
        expect(find.byKey(_panel), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'A narrow phone wraps six actions below the top bubble and above the IME',
    (tester) async {
      await _mount(
        tester,
        size: const Size(320, 660),
        keyboard: 280,
        statusBar: 28,
      );
      const anchor = Rect.fromLTWH(0, 35, 83, 48);
      final selected = _open(
        tester,
        anchor,
        items: const [BubbleAction('save', '另存为', Icons.download), ..._actions],
      );
      await tester.pumpAndSettle();
      final menu = tester.getRect(find.byKey(_panel));
      expect(menu.left, greaterThan(0));
      expect(menu.right, lessThan(320));
      expect(menu.top, greaterThan(anchor.bottom));
      expect(menu.bottom, lessThan(380));
      expect(
        tester.getCenter(find.text('删除')).dy,
        greaterThan(tester.getCenter(find.text('另存为')).dy),
      );
      await tester.tap(find.text('另存为'));
      await tester.pumpAndSettle();
      expect(await selected, 'save');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Large text remains reachable above the keyboard at the right edge',
    (tester) async {
      await _mount(
        tester,
        size: const Size(300, 530),
        keyboard: 265,
        scale: 2,
        dark: true,
      );
      final selected = _open(
        tester,
        const Rect.fromLTWH(249, 187, 50, 63),
        mine: true,
      );
      await tester.pumpAndSettle();
      final menu = tester.getRect(find.byKey(_panel));
      expect(menu.right, lessThan(300));
      expect(menu.left, greaterThanOrEqualTo(0));
      expect(menu.top, greaterThan(0));
      expect(menu.bottom, lessThan(187));
      await tester.ensureVisible(find.text('删除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(await selected, 'delete');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Outside press, Escape and system back dismiss only the menu', (
    tester,
  ) async {
    await _mount(tester, title: 39);
    for (final method in ['outside', 'escape', 'back']) {
      final selected = _open(tester, const Rect.fromLTWH(680, 480, 135, 52));
      await tester.pumpAndSettle();
      switch (method) {
        case 'outside':
          await tester.tapAt(const Offset(140, 150));
        case 'escape':
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        case 'back':
          await tester.binding.handlePopRoute();
      }
      await tester.pumpAndSettle();
      expect(find.byKey(_panel), findsNothing);
      expect(await selected, isNull);
      expect(find.byKey(_body), findsOneWidget);
    }
  });

  testWidgets('Reduced motion, semantics, focus traversal and an empty menu', (
    tester,
  ) async {
    await _mount(tester, reducedMotion: true);
    const anchor = Rect.fromLTWH(200, 200, 90, 44);
    expect(await _open(tester, anchor, items: const []), isNull);
    final result = _open(tester, anchor);
    await tester.pump();
    expect(find.byKey(_panel), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('复制'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(_panel), findsNothing);
    expect(await result, 'reply');
  });
}
