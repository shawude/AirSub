part of 'app.dart';

enum _MarkTool {
  box('矩形'),
  ellipse('椭圆'),
  emoji('表情'),
  arrow('箭头'),
  pen('画笔'),
  mosaic('马赛克'),
  text('文字'),
  crop('裁剪');

  const _MarkTool(this.label);
  final String label;
}

sealed class _Edit {}

class _Crop extends _Edit {
  _Crop(this.bounds);
  final Rect bounds;
}

/// All geometry uses pixels in the upright source, including after cropping.
/// Only committed strokes enter the undo stack.
class _Mark extends _Edit {
  _Mark(
    this.tool,
    this.color,
    this.width,
    Offset start, {
    this.text = '',
    this.textWidth,
  }) : points = [start];
  final _MarkTool tool;
  final Color color;
  final double width;
  final String text;
  final double? textWidth;
  final List<Offset> points;
  final _cells = <int>{};
  final _mask = Path();

  void extend(Offset at, _EditImage image) {
    final last = points.last;
    if (tool == _MarkTool.mosaic) {
      final block = image.block;
      final count = math.max(1, ((at - last).distance / (block * .5)).ceil());
      final radius = math.max(block * .72, width / 2);
      for (var i = 0; i <= count; i++) {
        final p = Offset.lerp(last, at, i / count)!;
        final left = ((p.dx - radius) / block).floor().clamp(
          0,
          image.tiles.width - 1,
        );
        final right = ((p.dx + radius) / block).floor().clamp(
          0,
          image.tiles.width - 1,
        );
        final top = ((p.dy - radius) / block).floor().clamp(
          0,
          image.tiles.height - 1,
        );
        final bottom = ((p.dy + radius) / block).floor().clamp(
          0,
          image.tiles.height - 1,
        );
        for (int y = top; y <= bottom; y++) {
          for (int x = left; x <= right; x++) {
            if (_cells.add(y * image.tiles.width + x)) {
              _mask.addRect(Rect.fromLTWH(x * block, y * block, block, block));
            }
          }
        }
      }
    }
    if (tool == _MarkTool.pen || points.length == 1) {
      points.add(at);
    } else {
      points.last = at;
    }
  }

  void paint(Canvas canvas, _EditImage image) {
    final pen = Paint()
      ..color = color
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final start = points.first, end = points.last;
    final bounds = Rect.fromPoints(start, end);
    switch (tool) {
      case _MarkTool.ellipse:
        canvas.drawOval(bounds, pen);
      case _MarkTool.box:
        canvas.drawRect(bounds, pen);
      case _MarkTool.arrow:
        final length = (end - start).distance;
        if (length == 0) return;
        final dir = (end - start) / length;
        final head = math.min(width * 5.5, length * .52);
        final base = end - dir * head;
        final normal = Offset(-dir.dy, dir.dx) * (head * .44);
        canvas.drawLine(start, base, pen);
        canvas.drawPath(
          Path()..addPolygon([end, base + normal, base - normal], true),
          pen..style = PaintingStyle.fill,
        );
      case _MarkTool.pen:
        if (points.length == 1) {
          canvas.drawCircle(start, width / 2, pen..style = PaintingStyle.fill);
        } else {
          canvas.drawPath(Path()..addPolygon(points, false), pen);
        }
      case _MarkTool.mosaic:
        canvas.save();
        canvas.clipPath(_mask, doAntiAlias: false);
        // Replace whole cells. No source pixels, EXIF, or original file link
        // are attached to the flattened clipboard or saved PNG.
        canvas.drawImageRect(
          image.tiles,
          Rect.fromLTWH(
            0,
            0,
            image.tiles.width.toDouble(),
            image.tiles.height.toDouble(),
          ),
          Rect.fromLTWH(
            0,
            0,
            image.tiles.width * image.block,
            image.tiles.height * image.block,
          ),
          Paint()
            ..filterQuality = FilterQuality.none
            ..blendMode = BlendMode.src,
        );
        canvas.restore();
      case _MarkTool.text || _MarkTool.emoji:
        final emoji = tool == _MarkTool.emoji;
        final label =
            TextPainter(
              text: TextSpan(
                text: text,
                style: TextStyle(
                  color: color,
                  fontSize: width,
                  height: 1.2,
                  fontFamily: AppEmoji.usesAppleSystem
                      ? null
                      : emoji
                      ? AppEmoji.family
                      : Platform.isWindows
                      ? 'Microsoft YaHei UI'
                      : null,
                  fontFamilyFallback: emoji || AppEmoji.usesAppleSystem
                      ? null
                      : AppEmoji.fallback,
                  fontWeight: emoji ? FontWeight.normal : FontWeight.w600,
                  shadows: emoji
                      ? null
                      : [
                          Shadow(
                            color: Colors.black45,
                            blurRadius: width * .08,
                          ),
                        ],
                ),
              ),
              textDirection: TextDirection.ltr,
            )..layout(
              maxWidth: emoji
                  ? double.infinity
                  : textWidth ?? math.max(1, image.frame.width - start.dx),
            );
        label.paint(
          canvas,
          emoji ? end - label.size.center(Offset.zero) : start,
        );
        label.dispose();
      case _MarkTool.crop:
        break;
    }
  }
}

/// Keep just the original and a low-resolution pixelation texture. Undo never
/// stores copies of a whole camera image.
class _EditImage {
  _EditImage(this.frame, this.tiles, this.block);
  final ui.Image frame, tiles;
  final double block;
  final List<_Edit> history = [];
  final List<_Edit> redo = [];
  _Edit? saved;

  Rect get full =>
      Rect.fromLTWH(0, 0, frame.width.toDouble(), frame.height.toDouble());
  Rect get area =>
      history.reversed.whereType<_Crop>().firstOrNull?.bounds ?? full;
  bool get dirty => !identical(saved, history.lastOrNull);

  void add(_Edit edit) {
    history.add(edit);
    redo.clear();
  }

  void dispose() {
    tiles.dispose();
    frame.dispose();
  }

  static Future<_EditImage> load(
    String path,
    int turns, {
    bool mobile = false,
  }) async {
    final buffer = await _photoBuffer(path, 3000);
    ui.ImageDescriptor? source;
    ui.Codec? codec;
    ui.Image? frame;
    try {
      source = await ui.ImageDescriptor.encoded(buffer);
      final w = source.width, h = source.height;
      if (w <= 0 || h <= 0 || w * h > 120000000) throw const FormatException();
      final scale = math.min(
        1.0,
        math.min(
          (mobile ? 4096 : 8192) / math.max(w, h),
          math.sqrt((mobile ? 10000000 : 24000000) / (w * h)),
        ),
      );
      codec = await source.instantiateCodec(
        targetWidth: math.max(1, (w * scale).round()),
        targetHeight: math.max(1, (h * scale).round()),
      );
      frame = (await codec.getNextFrame()).image;
      if (turns % 4 != 0) {
        final width = turns.isOdd ? frame.height : frame.width;
        final height = turns.isOdd ? frame.width : frame.height;
        final recorder = ui.PictureRecorder();
        Canvas(recorder)
          ..translate(width / 2, height / 2)
          ..rotate(turns * math.pi / 2)
          ..drawImage(
            frame,
            Offset(-frame.width / 2, -frame.height / 2),
            Paint(),
          );
        final rotated = await _raster(recorder, width, height);
        frame.dispose();
        frame = rotated;
      }
      final block = math.max(
        4.0,
        (math.max(frame.width, frame.height) / 96).ceilToDouble(),
      );
      final width = (frame.width / block).ceil(),
          height = (frame.height / block).ceil();
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..scale(1 / block)
        ..drawImage(
          frame,
          Offset.zero,
          Paint()..filterQuality = FilterQuality.medium,
        );
      final tiles = await _raster(recorder, width, height);
      final document = _EditImage(frame, tiles, block);
      frame = null;
      return document;
    } finally {
      frame?.dispose();
      codec?.dispose();
      source?.dispose();
      buffer.dispose();
    }
  }

  static Future<ui.Image> _raster(
    ui.PictureRecorder recorder,
    int w,
    int h,
  ) async {
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(w, h);
    } finally {
      picture.dispose();
    }
  }

  void draw(Canvas canvas, Rect area, [_Mark? pending]) {
    canvas.save();
    canvas.translate(-area.left, -area.top);
    canvas.clipRect(area, doAntiAlias: false);
    canvas.drawImage(
      frame,
      Offset.zero,
      Paint()..filterQuality = FilterQuality.medium,
    );
    for (final mark in history.whereType<_Mark>()) {
      mark.paint(canvas, this);
    }
    pending?.paint(canvas, this);
    canvas.restore();
  }

  Future<Uint8List> png() async {
    final region = area;
    final recorder = ui.PictureRecorder();
    draw(Canvas(recorder), region);
    final result = await _raster(
      recorder,
      region.width.round(),
      region.height.round(),
    );
    try {
      final data = await result.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw const FormatException('无法导出编辑结果');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      result.dispose();
    }
  }
}

class _MarkupPainter extends CustomPainter {
  const _MarkupPainter(this.image, this.pending);
  final _EditImage image;
  final _Mark? pending;
  @override
  void paint(Canvas canvas, Size size) {
    final area = image.area;
    canvas.scale(size.width / area.width, size.height / area.height);
    image.draw(canvas, area, pending);
  }

  @override
  bool shouldRepaint(_MarkupPainter oldDelegate) => true;
}
