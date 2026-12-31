part of 'app.dart';

class _ViewerPhoto extends StatefulWidget {
  const _ViewerPhoto({super.key, required this.item, this.editor});
  final _ViewerItem item;
  final GlobalKey<_PhotoMarkupState>? editor;

  @override
  State<_ViewerPhoto> createState() => _ViewerPhotoState();
}

class _ViewerPhotoState extends State<_ViewerPhoto> {
  late ImageProvider _source;
  late ImageStream _stream;
  late final _listener = ImageStreamListener(_frame, onError: _failed);
  ImageInfo? _image;
  Size _viewport = Size.zero;
  double _ratio = 1;
  double? _scale;
  int _turns = 0;
  bool _error = false, _showZoom = false;
  Offset _pan = Offset.zero;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(_ViewerPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item == widget.item) return;
    _release();
    _load();
  }

  void _load() {
    _error = _showZoom = false;
    _turns = 0;
    _scale = null;
    _pan = Offset.zero;
    _source = ResizeImage(
      FileImage(File(widget.item.path)),
      policy: ResizeImagePolicy.fit,
      width: 8192,
      height: 8192,
    );
    _stream = _source.resolve(ImageConfiguration.empty)..addListener(_listener);
  }

  void _release() {
    _timer?.cancel();
    _stream.removeListener(_listener);
    _image?.dispose();
    _image = null;
    unawaited(_source.evict());
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  void _frame(ImageInfo image, bool synchronous) {
    _image?.dispose();
    setState(() => _image = image);
  }

  void _failed(Object _, StackTrace? stack) => setState(() => _error = true);

  Size get _pixels {
    final image = _image!.image;
    final size = Size(image.width.toDouble(), image.height.toDouble());
    return _turns.isEven ? size : size.flipped;
  }

  double get _fit => math.min(
    1 / _ratio,
    math.min(
      _viewport.width / _pixels.width,
      _viewport.height / _pixels.height,
    ),
  );
  double get _actual => 1 / _ratio;
  double get _current => _scale ?? _fit;

  void _hint() {
    _timer?.cancel();
    _showZoom = true;
    _timer = Timer(const Duration(milliseconds: 850), () {
      if (mounted) setState(() => _showZoom = false);
    });
  }

  Offset _bounded(Offset pan) {
    final dx = math.max(0.0, (_pixels.width * _current - _viewport.width) / 2);
    final dy = math.max(
      0.0,
      (_pixels.height * _current - _viewport.height) / 2,
    );
    return Offset(pan.dx.clamp(-dx, dx), pan.dy.clamp(-dy, dy));
  }

  void zoom(double factor, [Offset? at]) {
    if (_image == null || _viewport.isEmpty) return;
    final old = _current;
    final pan = _bounded(_pan);
    final next = (old * factor)
        .clamp(math.min(_fit, .05), 16 / _ratio)
        .toDouble();
    final anchor =
        (at ?? _viewport.center(Offset.zero)) - _viewport.center(Offset.zero);
    setState(() {
      _scale = next;
      _pan = _bounded(anchor - (anchor - pan) * (next / old));
      _hint();
    });
  }

  void fit() => setState(() {
    _scale = null;
    _pan = Offset.zero;
    _hint();
  });

  void actual() => setState(() {
    _scale = _actual;
    _pan = Offset.zero;
    _hint();
  });

  void toggleFit([Offset? at]) {
    if (_image == null) return;
    if (_scale != null) {
      fit();
    } else {
      zoom(_fit == _actual ? 2 : _actual / _fit, at);
    }
  }

  void rotate() => setState(() {
    _turns = (_turns + 1) % 4;
    _pan = Offset.zero;
    _scale = null;
  });

  @override
  Widget build(BuildContext context) {
    if (_error) {
      return const Center(child: Text('无法预览这张图片，请检查原文件或尝试其他打开方式'));
    }
    if (_image == null) {
      return const Center(
        child: SizedBox.square(
          dimension: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (widget.editor case final editor?) {
      return _PhotoMarkup(
        key: editor,
        image: _image!.image,
        item: widget.item,
        turns: _turns,
      );
    }
    _ratio = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        _viewport = box.biggest;
        final display = _pixels * _current;
        final center = _viewport.center(_bounded(_pan));
        final movable =
            display.width > _viewport.width ||
            display.height > _viewport.height;
        return MouseRegion(
          cursor: movable ? SystemMouseCursors.grab : SystemMouseCursors.zoomIn,
          child: Listener(
            onPointerSignal: (e) {
              if (e is PointerScrollEvent && e.scrollDelta.dy != 0) {
                GestureBinding.instance.pointerSignalResolver.register(e, (_) {
                  zoom(e.scrollDelta.dy < 0 ? 1.2 : 1 / 1.2, e.localPosition);
                });
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onDoubleTapDown: (d) => toggleFit(d.localPosition),
              onDoubleTap: () {},
              onPanUpdate: movable
                  ? (d) => setState(
                      () => _pan = _bounded(_bounded(_pan) + d.delta),
                    )
                  : null,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fromRect(
                    rect: Rect.fromCenter(
                      center: center,
                      width: display.width,
                      height: display.height,
                    ),
                    child: RotatedBox(
                      quarterTurns: _turns,
                      child: RawImage(
                        image: _image!.image,
                        fit: BoxFit.fill,
                        filterQuality: FilterQuality.medium,
                      ),
                    ),
                  ),
                  if (_showZoom)
                    Positioned(
                      bottom: 24,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: .68),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 13,
                              vertical: 5,
                            ),
                            child: Text(
                              '${(_current * _ratio * 100).round()}%',
                              style: const TextStyle(
                                fontSize: 13,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
