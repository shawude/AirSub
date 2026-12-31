part of 'app.dart';

enum _MarkTool { pen, ellipse, box }

class _Mark {
  _Mark(this.tool, this.color, this.width, Offset start) : points = [start];
  final _MarkTool tool;
  final Color color;
  final double width;
  final List<Offset> points;

  void paint(Canvas canvas) {
    final pen = Paint()
      ..color = color
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final bounds = Rect.fromPoints(points.first, points.last);
    switch (tool) {
      case _MarkTool.ellipse:
        canvas.drawOval(bounds, pen);
      case _MarkTool.box:
        canvas.drawRect(bounds, pen);
      case _MarkTool.pen:
        if (points.length == 1) {
          canvas.drawCircle(
            points.first,
            width / 2,
            pen..style = PaintingStyle.fill,
          );
        } else {
          canvas.drawPath(Path()..addPolygon(points, false), pen);
        }
    }
  }
}

/// Store strokes in the rotated image's coordinate system. Window resizing
/// never changes the saved drawing, and controls stay out of the exported PNG.
class _PhotoMarkup extends StatefulWidget {
  const _PhotoMarkup({
    super.key,
    required this.image,
    required this.item,
    required this.turns,
  });
  final ui.Image image;
  final _ViewerItem item;
  final int turns;
  @override
  State<_PhotoMarkup> createState() => _PhotoMarkupState();
}

class _PhotoMarkupState extends State<_PhotoMarkup> {
  final List<_Mark> _marks = [];
  static const _colors = [
    Color(0xffff4545),
    Color(0xffffc43d),
    Color(0xff3c9bff),
    Colors.white,
  ];
  Color _color = _colors.first;
  _MarkTool _tool = _MarkTool.pen;
  bool _saving = false;
  late final ui.Image _frame = widget.image.clone();

  Size get _size {
    final size = Size(_frame.width.toDouble(), _frame.height.toDouble());
    return widget.turns.isEven ? size : size.flipped;
  }

  @override
  void dispose() {
    _frame.dispose();
    super.dispose();
  }

  void undo() {
    if (_marks.isNotEmpty && !_saving) setState(_marks.removeLast);
  }

  _MarkupPainter get _painter => _MarkupPainter(_frame, widget.turns, _marks);

  Future<void> save() async {
    if (_saving) return;
    setState(() => _saving = true);
    void notice(String message) {
      if (!mounted) return;
      context.findAncestorStateOfType<_MediaViewerState>()?._notice(message);
    }

    ui.Picture? picture;
    ui.Image? output;
    try {
      final pixels = _size;
      final recorder = ui.PictureRecorder();
      final scale = math.min(
        1.0,
        math.sqrt(24000000 / pixels.width / pixels.height),
      );
      _painter.paint(Canvas(recorder)..scale(scale), pixels);
      picture = recorder.endRecording();
      output = await picture.toImage(
        math.max(1, (pixels.width * scale).round()),
        math.max(1, (pixels.height * scale).round()),
      );
      if (!mounted) return;
      final data = await output.toByteData(format: ui.ImageByteFormat.png);
      if (!mounted || data == null) return;
      final saved = await PlatformBridge.accepted('saveAs', {
        'path': widget.item.path,
        'name': '${p.basenameWithoutExtension(widget.item.name)}-标注.png',
        'png': data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      });
      if (saved) notice('标注副本已保存');
    } catch (_) {
      notice('保存失败，请选择和原图不同的文件名或位置');
    } finally {
      output?.dispose();
      picture?.dispose();
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Expanded(
        child: LayoutBuilder(
          builder: (ctx, box) {
            final scale = math.min(
              box.maxWidth / _size.width,
              box.maxHeight / _size.height,
            );
            return Center(
              child: FittedBox(
                fit: BoxFit.contain,
                child: MouseRegion(
                  cursor: SystemMouseCursors.precise,
                  child: GestureDetector(
                    key: const ValueKey('markup-canvas'),
                    behavior: HitTestBehavior.opaque,
                    onPanDown: _saving
                        ? null
                        : (d) => setState(() {
                            _marks.add(
                              _Mark(
                                _tool,
                                _color,
                                3 / math.max(.01, scale),
                                d.localPosition,
                              ),
                            );
                          }),
                    onPanUpdate: _saving
                        ? null
                        : (d) => setState(() {
                            if (_marks.isNotEmpty) {
                              _marks.last.points.add(d.localPosition);
                            }
                          }),
                    onPanCancel: undo,
                    child: CustomPaint(size: _size, painter: _painter),
                  ),
                ),
              ),
            );
          },
        ),
      ),
      Material(
        color: gray(48),
        child: SizedBox(
          height: 52,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (final pair in const [
                (_MarkTool.pen, '画笔', Icons.edit_outlined),
                (_MarkTool.ellipse, '椭圆', Icons.circle_outlined),
                (_MarkTool.box, '矩形', Icons.crop_square_rounded),
              ])
                IconButton(
                  tooltip: pair.$2,
                  style: IconButton.styleFrom(
                    backgroundColor: _tool == pair.$1 ? gray(82) : null,
                  ),
                  onPressed: () => setState(() => _tool = pair.$1),
                  icon: Icon(pair.$3, size: 18),
                ),
              const SizedBox(width: 12),
              for (final color in _colors)
                IconButton(
                  tooltip: const [
                    '红色',
                    '黄色',
                    '蓝色',
                    '白色',
                  ][_colors.indexOf(color)],
                  constraints: const BoxConstraints.tightFor(
                    width: 30,
                    height: 36,
                  ),
                  style: IconButton.styleFrom(
                    padding: EdgeInsets.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => setState(() => _color = color),
                  icon: Icon(
                    color == _color ? Icons.check_circle : Icons.circle,
                    size: 20,
                    color: color,
                  ),
                ),
              const SizedBox(width: 16),
              FilledButton(
                onPressed: _saving ? null : save,
                child: Text(_saving ? '保存中…' : '保存副本'),
              ),
            ],
          ),
        ),
      ),
    ],
  );
}

class _MarkupPainter extends CustomPainter {
  const _MarkupPainter(this.frame, this.turns, this.marks);
  final ui.Image frame;
  final int turns;
  final List<_Mark> marks;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.rotate(turns * math.pi / 2);
    canvas.drawImage(
      frame,
      Offset(-frame.width / 2, -frame.height / 2),
      Paint()..filterQuality = FilterQuality.medium,
    );
    canvas.restore();
    for (final mark in marks) {
      mark.paint(canvas);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkupPainter oldDelegate) => true;
}
