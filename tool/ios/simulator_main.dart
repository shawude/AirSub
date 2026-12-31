// Exercise the actual iOS renderer after the normal app cold start. A string
// can survive the editing controller and transport yet paint no pixels.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:airsub/main.dart' as app;
import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:material_ui/material_ui.dart';

Future<void> main() async {
  await app.main();
  await WidgetsBinding.instance.endOfFrame;
  final home = await PlatformBridge.directory('dataDir');
  final marker = File('${home.path}/ios-text-check.txt');
  try {
    if (!Platform.isIOS || !AppEmoji.usesAppleSystem) {
      throw StateError('Expected native iOS fonts');
    }
    for (final dark in [false, true]) {
      final theme = makeTheme(dark);
      await _verifyGlyphs(theme.textTheme.bodyMedium!);
      await _verifyGlyphs(theme.textTheme.labelSmall!);
    }
    await marker.writeAsString('ok', flush: true);
  } catch (error) {
    await marker.writeAsString('failed: $error', flush: true);
    rethrow;
  }
}

Future<void> _verifyGlyphs(TextStyle style) async {
  const symbols = [
    '0',
    '1',
    '2',
    '3',
    '4',
    '5',
    '6',
    '7',
    '8',
    '9',
    '#',
    '*',
    '🙂',
    '😍',
    '👍🏽',
    '1️⃣',
  ];
  const cell = 56;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  for (int i = 0; i < symbols.length; i++) {
    final text = TextPainter(
      text: TextSpan(
        text: symbols[i],
        style: style.copyWith(fontSize: 32, height: 1.2, color: Colors.white),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    text.paint(
      canvas,
      Offset(i * cell + (cell - text.width) / 2, (cell - text.height) / 2),
    );
    text.dispose();
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(symbols.length * cell, cell);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) throw StateError('Cannot read rendered text');
    for (int i = 0; i < symbols.length; i++) {
      var ink = 0, color = 0;
      for (int y = 0; y < cell; y++) {
        for (int x = 0; x < cell; x++) {
          final at = (y * image.width + i * cell + x) * 4;
          if (data.getUint8(at + 3) <= 80) continue;
          ink++;
          if ((data.getUint8(at) - data.getUint8(at + 2)).abs() > 20) color++;
        }
      }
      if (ink < 10 || (i >= 12 && color < 8)) {
        throw StateError(
          'Invisible glyph ${symbols[i]} (ink=$ink, color=$color)',
        );
      }
    }
  } finally {
    image.dispose();
  }
}
