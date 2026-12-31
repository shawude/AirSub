import 'dart:io';
import 'dart:ui' as ui;

import 'package:airsub/src/ui/app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('iPhone 使用平台文字和表情字体，普通数字及混排原文不丢失', (t) async {
    const text = '123 0123456789 192.168.1.10 v0.1.4 10 秒 0 B 🙂😍 1️⃣';
    final editor = TextEditingController(text: text);
    addTearDown(editor.dispose);
    for (final dark in [false, true]) {
      final theme = makeTheme(dark);
      expect(AppEmoji.usesAppleSystem, isTrue);
      for (final style in [
        theme.textTheme.bodyMedium!,
        theme.textTheme.labelSmall!,
        theme.textTheme.titleLarge!,
      ]) {
        expect(style.fontFamily, isNot(AppEmoji.family));
        expect(
          style.fontFamilyFallback ?? const <String>[],
          isNot(contains(AppEmoji.family)),
        );
      }
      await t.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(body: TextField(controller: editor)),
        ),
      );
      final field = t.widget<EditableText>(find.byType(EditableText));
      expect(
        field.style.fontFamilyFallback ?? const <String>[],
        isNot(contains(AppEmoji.family)),
      );
      expect(field.controller.text, text);
    }
    await t.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  // The iOS simulator tests its own native fonts in tool/ios/simulator_main.dart.
  testWidgets('Windows 与安卓位图 Emoji 保留彩色字形、复合序列和输入框原文', (t) async {
    await t.runAsync(() async {
      final data = File('assets/airsub-emoji.ttf').readAsBytesSync();
      await (FontLoader(
        AppEmoji.family,
      )..addFont(Future.value(ByteData.sublistView(data)))).load();
    });

    final style = makeTheme(false).textTheme.bodyMedium!;
    expect(style.fontFamily, isNot(AppEmoji.family));
    expect(style.fontFamilyFallback!.first, AppEmoji.family);
    const symbols = [
      '🙂',
      '👍🏽',
      '🇨🇳',
      '👩🏽‍💻',
      '👨‍👩‍👧‍👦',
      '❤️‍🔥',
      '1️⃣',
    ];
    for (final symbol in symbols) {
      final painter = TextPainter(
        text: TextSpan(
          text: symbol,
          style: const TextStyle(
            fontFamily: AppEmoji.family,
            fontSize: 40,
            height: 1,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      expect(painter.width, closeTo(40, 1), reason: 'One glyph for $symbol');
      final recorder = ui.PictureRecorder();
      painter.paint(Canvas(recorder), const Offset(4, 4));
      final picture = recorder.endRecording();
      await t.runAsync(() async {
        final image = await picture.toImage(48, 48);
        final pixels = (await image.toByteData())!.buffer.asUint8List();
        var colors = 0;
        for (int i = 0; i < pixels.length; i += 4) {
          if (pixels[i + 3] > 80 && (pixels[i] - pixels[i + 2]).abs() > 24) {
            colors++;
          }
        }
        expect(colors, greaterThan(12), reason: 'Colored pixels for $symbol');
        image.dispose();
      });
      picture.dispose();
      painter.dispose();
    }
    const text = '号码 0123456789 * #   #️⃣ 3️⃣ 👩🏾‍🚀 你好';
    final editor = TextEditingController();
    await t.pumpWidget(
      MaterialApp(
        theme: makeTheme(true),
        home: Scaffold(body: TextField(controller: editor)),
      ),
    );
    await t.enterText(find.byType(TextField), text);
    expect(editor.text.codeUnits, text.codeUnits);
    expect(editor.selection.extentOffset, text.length);
    await t.pumpWidget(const SizedBox.shrink());
    editor.dispose();
  }, skip: Platform.isMacOS || Platform.isIOS);
}
