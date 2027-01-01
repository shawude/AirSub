part of 'app.dart';

const _inkColors = [
  Color(0xfffa5151),
  Color(0xffffa429),
  Color(0xffffd666),
  Color(0xff30cc78),
  Color(0xff3b91ff),
  Color(0xffa67aff),
  Colors.white,
  Colors.black,
];
const _stickers = [
  '🙂',
  '😂',
  '😃',
  '😍',
  '😲',
  '😭',
  '😅',
  '😎',
  '👍',
  '👏',
  '❤️',
  '🎉',
  '✅',
  '❌',
  '⭐',
  '🔥',
];

IconData _toolIcon(_MarkTool tool) => switch (tool) {
  _MarkTool.box => Icons.crop_square_rounded,
  _MarkTool.ellipse => Icons.circle_outlined,
  _MarkTool.emoji => Icons.sentiment_satisfied_alt_outlined,
  _MarkTool.arrow => Icons.north_east_rounded,
  _MarkTool.pen => Icons.edit_outlined,
  _MarkTool.mosaic => Icons.grid_on_outlined,
  _MarkTool.text => Icons.title_rounded,
  _MarkTool.crop => Icons.crop_rounded,
};

/// A uniform thin stroke keeps the compact editing strip legible next to
/// the Windows caption buttons at both 100% and high display scales.
class _ToolGlyph extends CustomPainter {
  const _ToolGlyph(this.tool, this.color);
  final _MarkTool tool;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25;
    void line(double x1, double y1, double x2, double y2) =>
        canvas.drawLine(Offset(x1, y1), Offset(x2, y2), p);
    void border() => canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(2, 2, 16, 16),
        const Radius.circular(1.2),
      ),
      p,
    );
    switch (tool) {
      case _MarkTool.box:
        border();
      case _MarkTool.ellipse:
        canvas.drawCircle(const Offset(9, 9), 7.4, p);
      case _MarkTool.emoji:
        canvas.drawCircle(const Offset(9, 9), 7.5, p);
        canvas.drawPath(
          Path()
            ..moveTo(5.5, 10.2)
            ..quadraticBezierTo(9, 15, 12.5, 10.2),
          p,
        );
        p.style = PaintingStyle.fill;
        canvas.drawCircle(const Offset(6.5, 6.8), .95, p);
        canvas.drawCircle(const Offset(11.5, 6.8), .95, p);
      case _MarkTool.arrow:
        line(3.5, 14.5, 14, 4);
        line(7.5, 4, 14, 4);
        line(14, 4, 14, 10.5);
      case _MarkTool.pen:
        canvas.drawPath(
          Path()
            ..moveTo(2.5, 15.5)
            ..lineTo(3.2, 12)
            ..lineTo(12.9, 2.3)
            ..quadraticBezierTo(13.7, 1.5, 15.1, 2.9)
            ..quadraticBezierTo(16.5, 4.3, 15.7, 5.1)
            ..lineTo(6, 14.8)
            ..close(),
          p,
        );
        line(11.4, 3.9, 14.1, 6.6);
      case _MarkTool.mosaic:
        border();
        p.style = PaintingStyle.fill;
        for (int y = 0; y < 5; y++) {
          for (int x = y % 2; x < 5; x += 2) {
            canvas.drawRect(
              Rect.fromLTWH(3.5 + x * 2.2, 3.5 + y * 2.2, 2.2, 2.2),
              p,
            );
          }
        }
      case _MarkTool.text:
        border();
        line(5.7, 5.7, 12.3, 5.7);
        line(9, 5.7, 9, 12.7);
      case _MarkTool.crop:
        line(4, 1, 4, 14);
        line(4, 14, 17, 14);
        line(1, 4, 14, 4);
        line(14, 4, 14, 17);
    }
  }

  @override
  bool shouldRepaint(_ToolGlyph oldDelegate) =>
      oldDelegate.tool != tool || oldDelegate.color != color;
}

Widget _editButton(
  String label,
  IconData icon,
  VoidCallback? action, {
  double side = 36,
  bool active = false,
  Widget? glyph,
}) => IconButton(
  tooltip: label,
  onPressed: action,
  icon: glyph ?? Icon(icon, size: 18),
  style: IconButton.styleFrom(
    foregroundColor: active ? const Color(0xff37dc94) : const Color(0xffc5c5c7),
    disabledForegroundColor: const Color(0xff737375),
    backgroundColor: active ? Colors.white.withValues(alpha: .075) : null,
    minimumSize: Size.square(side),
    maximumSize: Size.square(side),
    padding: EdgeInsets.zero,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.standard,
  ),
);

const _divider = VerticalDivider(
  indent: 11,
  endIndent: 11,
  width: 14,
  thickness: 1,
  color: Color(0xff535356),
);

extension _PhotoTools on _PhotoEditorState {
  Widget _mobileEditor(BuildContext context) {
    final image = _image;
    final ready = image != null && _busy == null;
    return PopScope<bool>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _escape();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(
            children: [
              Row(
                children: [
                  TextButton(
                    onPressed: requestClose,
                    child: const Text(
                      '取消',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                  const Spacer(),
                  _editButton(
                    '撤销',
                    Icons.undo_rounded,
                    ready &&
                            (image.history.isNotEmpty ||
                                _crop != null ||
                                _textAt != null)
                        ? () => _history()
                        : null,
                    side: 44,
                  ),
                  _editButton(
                    '重做',
                    Icons.redo_rounded,
                    ready && image.redo.isNotEmpty
                        ? () => _history(redo: true)
                        : null,
                    side: 44,
                  ),
                  const Spacer(),
                  FilledButton(
                    key: const ValueKey('mobile-editor-save'),
                    style: FilledButton.styleFrom(
                      backgroundColor: _editGreen,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                    onPressed: ready
                        ? () => _export(_ExportPhoto.finish)
                        : null,
                    child: _busy == null
                        ? const Text('保存副本')
                        : const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                  ),
                  const SizedBox(width: 10),
                ],
              ),
              Expanded(
                child: image == null
                    ? Center(
                        child: _failed
                            ? const Text(
                                '无法编辑这张图片',
                                style: TextStyle(color: Colors.white),
                              )
                            : const CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                      )
                    : _canvas(image),
              ),
              if (_message case final message?)
                Padding(
                  padding: const EdgeInsets.all(6),
                  child: Text(
                    message,
                    style: const TextStyle(color: Colors.white),
                    maxLines: 2,
                  ),
                ),
              SizedBox(
                height: 56,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final tool in _MarkTool.values)
                        _editButton(
                          tool.label,
                          _toolIcon(tool),
                          ready
                              ? () => _choose(
                                  tool,
                                  MediaQuery.sizeOf(context).width / 2,
                                )
                              : null,
                          side: 46,
                          active: tool == _tool,
                          glyph: CustomPaint(
                            size: const Size.square(21),
                            painter: _ToolGlyph(
                              tool,
                              tool == _tool
                                  ? const Color(0xff37dc94)
                                  : Colors.white,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pin() async {
    final next = !_pinned;
    if (await PlatformBridge.accepted('pinViewer', {'pinned': next})) {
      _refresh(() => _pinned = next);
    }
  }

  void _measureTools() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.frame.custom) return;
      final width = _tools.currentContext?.size?.width.ceil();
      if (width == null || _lastWidth == width) return;
      _lastWidth = width;
      // Reserve the fixed right-hand Done button before the caption buttons.
      unawaited(
        PlatformBridge.call('toolbarWidth', {'width': width, 'trailing': 76}),
      );
    });
  }

  Future<void> _toolList(BuildContext ctx) async {
    _commitText();
    _refresh(() => _palette = false);
    final render = ctx.findRenderObject()! as RenderBox;
    final at = render.localToGlobal(Offset(0, render.size.height));
    final picked = await showBubbleMenu(
      context,
      anchor: Rect.fromLTWH(at.dx, at.dy, 1, 1),
      desktopPosition: at,
      mine: false,
      items: [
        for (final tool in _MarkTool.values)
          BubbleAction(tool.name, tool.label, _toolIcon(tool)),
      ],
    );
    if (picked != null && mounted) {
      _choose(_MarkTool.values.byName(picked), at.dx);
    }
  }

  Widget _toolbar() => LayoutBuilder(
    builder: (context, box) {
      _measureTools();
      final frame = widget.frame;
      final condensed = box.maxWidth < 660;
      final side = box.maxWidth >= 730 ? 36.0 : 30.0;
      final doc = _image;
      final ready = _busy == null && doc != null;
      return Material(
        color: const Color(0xff39393b),
        child: SizedBox(
          height: frame.captionHeight.toDouble(),
          child: Row(
            children: [
              Row(
                key: _tools,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(width: 8),
                  _editButton(
                    _pinned ? '取消置顶' : '置顶',
                    _pinned ? Icons.push_pin : Icons.push_pin_outlined,
                    _pin,
                    side: side,
                    active: _pinned,
                  ),
                  _divider,
                  if (condensed)
                    Builder(
                      builder: (ctx) => _editButton(
                        '编辑工具',
                        Icons.expand_more,
                        ready ? () => _toolList(ctx) : null,
                        side: side,
                        active: _tool != null,
                        glyph: Icon(
                          _tool == null
                              ? Icons.more_horiz_rounded
                              : _toolIcon(_tool!),
                          size: 18,
                        ),
                      ),
                    )
                  else
                    for (final tool in _MarkTool.values)
                      Builder(
                        builder: (ctx) => _editButton(
                          tool.label,
                          _toolIcon(tool),
                          ready
                              ? () {
                                  final render =
                                      ctx.findRenderObject()! as RenderBox;
                                  final at = render.localToGlobal(
                                    render.size.center(Offset.zero),
                                  );
                                  _choose(tool, at.dx);
                                }
                              : null,
                          side: side,
                          active: _tool == tool,
                          glyph: Builder(
                            builder: (iconContext) => CustomPaint(
                              size: const Size.square(18),
                              painter: _ToolGlyph(
                                tool,
                                IconTheme.of(iconContext).color ??
                                    Colors.white70,
                              ),
                            ),
                          ),
                        ),
                      ),
                  _divider,
                  _editButton(
                    '撤销',
                    Icons.undo_rounded,
                    ready &&
                            (doc.history.isNotEmpty ||
                                _crop != null ||
                                _textAt != null)
                        ? () {
                            if (_textAt != null) {
                              _commitText(cancel: true);
                            } else {
                              _history();
                            }
                          }
                        : null,
                    side: side,
                  ),
                  _editButton(
                    '另存为',
                    Icons.save_alt_rounded,
                    ready ? () => _export(_ExportPhoto.save) : null,
                    side: side,
                  ),
                  _editButton(
                    '转发',
                    Icons.reply_rounded,
                    ready ? () => _export(_ExportPhoto.forward) : null,
                    side: side,
                    glyph: Transform.flip(
                      flipX: true,
                      child: const Icon(Icons.reply_rounded, size: 19),
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
              ),
              const Spacer(),
              SizedBox(
                width: 76,
                child: Row(
                  children: [
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 54,
                      height: 24,
                      child: FilledButton(
                        key: const ValueKey('editor-done'),
                        onPressed: ready
                            ? () => _export(_ExportPhoto.finish)
                            : null,
                        style: FilledButton.styleFrom(
                          minimumSize: Size.zero,
                          padding: EdgeInsets.zero,
                          foregroundColor: Colors.white,
                          backgroundColor: _editGreen,
                          disabledBackgroundColor: gray(82),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(6),
                          ),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: _busy == null
                            ? const Text(
                                '完成',
                                style: TextStyle(
                                  fontSize: 13,
                                  letterSpacing: 0,
                                  fontWeight: FontWeight.w600,
                                  height: 1.1,
                                ),
                              )
                            : const SizedBox.square(
                                dimension: 13,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.6,
                                  color: Colors.white,
                                ),
                              ),
                      ),
                    ),
                    _divider,
                  ],
                ),
              ),
              if (frame.custom)
                ListenableBuilder(
                  listenable: frame,
                  builder: (ctx, _) => Row(
                    children: [
                      _CaptionButton(
                        frame: frame,
                        action: 'minimize',
                        label: '最小化',
                      ),
                      _CaptionButton(
                        frame: frame,
                        action: 'maximize',
                        label: frame.maximized ? '还原' : '最大化',
                      ),
                      _CaptionButton(
                        frame: frame,
                        action: 'close',
                        label: '关闭',
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );

  Widget _settings(double available) {
    final tool = _tool!;
    final emoji = tool == _MarkTool.emoji;
    final palette = tool != _MarkTool.mosaic && !emoji;
    final naturalWidth = emoji
        ? 322.0
        : palette
        ? 326.0
        : 112.0;
    final width = math.min(naturalWidth, math.max(1.0, available - 12));
    final left = (_anchor - width / 2).clamp(
      6.0,
      math.max(6.0, available - width - 6),
    );
    final large = emoji || tool == _MarkTool.text || tool == _MarkTool.mosaic;
    return Positioned(
      key: const ValueKey('editor-settings'),
      left: left.toDouble(),
      top: 5,
      width: width,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox(
          width: naturalWidth,
          child: Material(
            elevation: 6,
            color: const Color(0xff39393b),
            shape: RoundedRectangleBorder(
              side: const BorderSide(color: Color(0xff535356)),
              borderRadius: BorderRadius.circular(7),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 32,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < 3; i++)
                          _editButton(
                            (large
                                ? const ['小号', '中号', '大号']
                                : const ['细线', '中线', '粗线'])[i],
                            Icons.circle,
                            () => _refresh(() => _sizes[tool] = i),
                            side: 28,
                            active: _weight == i,
                            glyph: Icon(Icons.circle, size: 6.0 + i * 4),
                          ),
                        if (palette) ...[
                          _divider,
                          for (var i = 0; i < _inkColors.length; i++)
                            _editButton(
                              const [
                                '红色',
                                '橙色',
                                '黄色',
                                '绿色',
                                '蓝色',
                                '紫色',
                                '白色',
                                '黑色',
                              ][i],
                              Icons.circle,
                              () => _refresh(() => _color = _inkColors[i]),
                              side: 26,
                              glyph: Container(
                                width: 18,
                                height: 18,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _inkColors[i],
                                  border: Border.all(
                                    color: Colors.white38,
                                    width: .6,
                                  ),
                                ),
                                child: _color == _inkColors[i]
                                    ? Icon(
                                        Icons.check_rounded,
                                        size: 13,
                                        color: _color.computeLuminance() > .45
                                            ? Colors.black87
                                            : Colors.white,
                                      )
                                    : null,
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                  if (emoji)
                    Wrap(
                      spacing: 2,
                      children: [
                        for (final icon in _stickers)
                          _editButton(
                            icon,
                            Icons.emoji_emotions_outlined,
                            () => _refresh(() {
                              _emoji = icon;
                              _palette = false;
                            }),
                            active: icon == _emoji,
                            side: 36,
                            glyph: Text(
                              icon,
                              style: TextStyle(
                                fontSize: 21,
                                fontFamily: AppEmoji.usesAppleSystem
                                    ? null
                                    : AppEmoji.family,
                                height: 1.16,
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
