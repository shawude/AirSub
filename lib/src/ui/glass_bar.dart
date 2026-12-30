part of 'app.dart';

/// One bounded backdrop sits below the moving lens and the four tab labels.
class GlassBar extends StatefulWidget {
  const GlassBar({
    super.key,
    required this.index,
    required this.select,
    required this.blur,
    required this.liquid,
    required this.tilt,
  });
  final int index;
  final ValueChanged<int> select;
  final bool blur, liquid, tilt;
  static double floor(BuildContext context) {
    final inset = MediaQuery.viewPaddingOf(context).bottom;
    return inset > 0 ? inset + 8 : 28;
  }

  @override
  State<GlassBar> createState() => _GlassBarState();
}

class _GlassBarState extends State<GlassBar> with TickerProviderStateMixin {
  static const _motionChannel = EventChannel('airsub/tilt');
  static final _program = ui.FragmentProgram.fromAsset('shaders/glass.frag');
  static const _icons = [
    Icons.chat_bubble_rounded,
    Icons.folder_rounded,
    Icons.content_paste_rounded,
    Icons.star_rounded,
  ];
  late final _position = AnimationController.unbounded(
    vsync: this,
    value: widget.index.toDouble(),
  )..addListener(_updateTabs);
  late final _width = AnimationController.unbounded(vsync: this);
  late final _height = AnimationController.unbounded(vsync: this)
    ..addListener(_updateTabs);
  late final _offset = AnimationController.unbounded(vsync: this);
  late final _trackMotion = Listenable.merge([_height, _offset]);
  final _tilt = ValueNotifier(Offset.zero);
  late final _lens = _Lens(_position, _width, _height, _tilt);
  late final _chosen = List.generate(
    4,
    (i) => ValueNotifier(i == widget.index),
  );
  final _scales = List.generate(4, (_) => ValueNotifier(1.0));
  StreamSubscription<dynamic>? _motion;
  ui.FragmentShader? _background;
  Timer? _release;
  int? _pointer;
  late int _destination;
  double _anchor = 0, _lastX = 0, _speed = 0;
  Duration _lastTime = Duration.zero;
  bool _still = false, _loading = false, _drag = false;

  @override
  void initState() {
    super.initState();
    _destination = widget.index;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    if (_still) {
      _release?.cancel();
      _width.value = _height.value = _offset.value = 0;
      if (_pointer == null) _position.value = _destination.toDouble();
    }
    _setup();
  }

  @override
  void didUpdateWidget(GlassBar old) {
    super.didUpdateWidget(old);
    if (widget.index != old.index &&
        widget.index != _destination &&
        _pointer == null) {
      _destination = widget.index;
      _spring(_position, widget.index.toDouble(), 450, 26);
    }
    if (old.tilt != widget.tilt ||
        old.liquid != widget.liquid ||
        old.blur != widget.blur) {
      _updateTabs();
      _setup();
    }
  }

  bool get _liquid => widget.blur && widget.liquid;
  void _setup() {
    if (_liquid &&
        ui.ImageFilter.isShaderFilterSupported &&
        _background == null &&
        !_loading) {
      _loading = true;
      _load();
    }
    if (_liquid &&
        widget.tilt &&
        !MediaQuery.disableAnimationsOf(context) &&
        (Theme.of(context).platform == TargetPlatform.android ||
            Theme.of(context).platform == TargetPlatform.iOS)) {
      _motion ??= _motionChannel.receiveBroadcastStream().listen((v) {
        if (!mounted || _motion == null || v is! List || v.length < 2) return;
        final tilt = Offset((v[0] as num).toDouble(), (v[1] as num).toDouble());
        if ((_tilt.value - tilt).distanceSquared > .000196) {
          _tilt.value = Offset.lerp(_tilt.value, tilt, .42)!;
        }
      }, onError: (_) {});
    } else {
      _motion?.cancel();
      _motion = null;
      _tilt.value = Offset.zero;
    }
  }

  Future<void> _load() async {
    try {
      final program = await _program;
      if (mounted) {
        setState(() {
          _background = program.fragmentShader();
        });
      }
    } catch (_) {
      /* Glass highlights and drag still work on the blur-only backend. */
    }
  }

  @override
  void dispose() {
    _release?.cancel();
    _motion?.cancel();
    for (final c in [_position, _width, _height, _offset]) {
      c.dispose();
    }
    _tilt.dispose();
    for (final value in [..._chosen, ..._scales]) {
      value.dispose();
    }
    _background?.dispose();

    super.dispose();
  }

  void _spring(
    AnimationController control,
    double end,
    double stiffness,
    double damping, [
    double? velocity,
  ]) {
    final speed = velocity ?? control.velocity;
    if (_still || (end == control.value && speed == 0)) {
      if (control.isAnimating || end != control.value) control.value = end;
      return;
    }
    control.animateWith(
      SpringSimulation(
        SpringDescription(mass: 1, stiffness: stiffness, damping: damping),
        control.value,
        end,
        speed,
        tolerance: const Tolerance(distance: .0008, velocity: .009),
        snapToEnd: true,
      ),
    );
  }

  void _lift() {
    _release?.cancel();
    if (_still) return;
    _spring(_width, 1, 365, 21);
    _spring(_height, 1, 310, 20);
  }

  void _land() {
    if (!mounted || _pointer != null) return;
    _spring(_width, 0, 370, 17);
    _spring(_height, 0, 315, 17.5);
    _spring(_offset, 0, 310, 20);
  }

  void _select(int index, {double velocity = 0, bool commit = true}) {
    _pointer = null;
    _destination = index;
    final dx = index - _position.value;
    _spring(
      _position,
      index.toDouble(),
      465,
      dx.abs() > 1.3 ? 29 : 24,
      velocity.clamp(-7.5, 7.5),
    );
    _release?.cancel();
    if (_still) {
      _land();
    } else {
      // Keep the press legible even for a quick tap down/up within one frame.
      final held = _height.lastElapsedDuration?.inMilliseconds ?? 142;
      final delay = _drag ? 0 : math.max(0, 142 - held);
      if (delay == 0) {
        _land();
      } else {
        _release = Timer(Duration(milliseconds: delay), _land);
      }
    }
    if (commit && index != widget.index) {
      HapticFeedback.selectionClick();
      widget.select(index);
    }
    _drag = false;
  }

  int _indexAt(double x, double step) => ((x - 4) / step).floor().clamp(0, 3);
  void _down(PointerDownEvent e, double step) {
    if (_pointer != null || e.buttons != 1) return;
    _pointer = e.pointer;
    _drag = false;
    _lastTime = e.timeStamp;
    _anchor = _lastX = e.localPosition.dx;
    _speed = 0;
    _lift();
    final destination = _indexAt(_anchor, step);
    _spring(_position, destination.toDouble(), 545, 30);
  }

  void _move(PointerMoveEvent e, double step) {
    if (e.pointer != _pointer) return;
    final x = e.localPosition.dx;
    if (!_drag && (x - _anchor).abs() < 3) return;
    _drag = true;
    final dt = (e.timeStamp - _lastTime).inMicroseconds / 1000000;
    if (dt > 0) {
      _speed = .6 * _speed + .4 * ((x - _lastX) / step / dt).clamp(-15, 15);
    }
    _lastTime = e.timeStamp;
    _lastX = x;
    final raw = (x - 4) / step - .5;
    final pos = raw.clamp(0.0, 3.0);
    final over = _still
        ? 0.0
        : (math.atan((raw - pos) * 1.5) * 5).clamp(-6.0, 6.0);
    if (_offset.isAnimating || _offset.value != over) _offset.value = over;
    // A new spring on every packet keeps restarting at elapsed time zero.
    // During contact the finger drives the lens; only release needs physics.
    if (_position.isAnimating || _position.value != pos) _position.value = pos;
  }

  void _up(PointerUpEvent e, double step) {
    if (_pointer != e.pointer) return;
    final speed = _drag && (e.timeStamp - _lastTime).inMilliseconds < 80
        ? _speed
        : 0.0;
    _select(_indexAt(e.localPosition.dx, step), velocity: speed);
  }

  void _updateTabs() {
    final pos = _position.value;
    final current = pos.round().clamp(0, 3);
    final magnification =
        _height.value.clamp(-.25, 1.0) * (_liquid ? .20 : .11);
    for (var i = 0; i < _scales.length; i++) {
      // A ValueNotifier skips unchanged values on the two distant tabs.
      _chosen[i].value = i == current;
      _scales[i].value =
          1 + (1 - (pos - i).abs()).clamp(0.0, 1.0) * magnification;
    }
  }

  Widget _backdrop(double length, bool dark) {
    final tint = ColoredBox(
      color: (dark ? const Color(0xff303033) : const Color(0xfff2f2f4))
          .withValues(alpha: widget.blur ? (dark ? .49 : .54) : 1),
    );
    if (!widget.blur) return tint;
    const blur = ImageFilterConfig.blur(sigmaX: 4, sigmaY: 4, bounded: true);
    final shader = _background;
    if (!_liquid || shader == null) {
      return BackdropFilter(filterConfig: blur, child: tint);
    }
    // Only the Impeller displacement pass needs the moving lens coordinates.
    // Keep the clip, its child, shadow and labels outside this builder.
    return AnimatedBuilder(
      animation: _lens.changed,
      child: tint,
      builder: (_, child) {
        final bounds = _lens.bounds(length, true);
        shader
          ..setFloat(2, _tilt.value.dx)
          ..setFloat(3, _tilt.value.dy)
          ..setFloat(4, _lens.lift)
          ..setFloat(5, bounds.center.dx / length)
          ..setFloat(6, bounds.width / length);
        return BackdropFilter(
          filterConfig: ImageFilterConfig.compose(
            outer: ImageFilterConfig(
              ui.ImageFilter.shader(
                shader,
                filterQuality: ui.FilterQuality.low,
              ),
            ),
            inner: blur,
          ),
          child: child,
        );
      },
    );
  }

  Widget _tabsRow() {
    final scaler = TextScaler.linear(
      MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.25),
    );
    final active = context.ink, inactive = gray(context.dark ? 191 : 79);
    return Row(
      children: [
        for (int i = 0; i < 4; i++)
          Expanded(
            child: ValueListenableBuilder<bool>(
              valueListenable: _chosen[i],
              builder: (_, chosen, _) => Semantics(
                button: true,
                selected: chosen,
                label: _phoneTabLabels[i],
                onTap: () {
                  _lift();
                  _select(i);
                },
                child: ExcludeSemantics(
                  child: ValueListenableBuilder<double>(
                    valueListenable: _scales[i],
                    builder: (_, scale, glyph) =>
                        Transform.scale(scale: scale, child: glyph),
                    child: RepaintBoundary(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            chosen ? _icons[i] : _tabs[i].$2,
                            color: chosen ? active : inactive,
                            size: 23,
                          ),
                          const SizedBox(height: 1),
                          Text(
                            _phoneTabLabels[i],
                            maxLines: 1,
                            textScaler: scaler,
                            style: TextStyle(
                              fontSize: 11,
                              height: 1.28,
                              fontWeight: chosen
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: chosen ? active : inactive,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = context.dark;
    final margin = MediaQuery.sizeOf(context).width < 360 ? 16.0 : 28.0;
    const shape = BorderRadius.all(Radius.circular(60));
    return Padding(
      padding: EdgeInsets.fromLTRB(margin, 11, margin, GlassBar.floor(context)),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: SizedBox(
            height: 64,
            child: LayoutBuilder(
              builder: (ctx, b) {
                final length = b.maxWidth;
                if (length <= 8) return const SizedBox.shrink();
                final tab = (length - 8) / 4;
                // Claim only touches inside the track, never the surrounding
                // drawer edge or system inset. The raw listener keeps sub-slop
                // movement responsive without waiting for long-press recognition.
                return RawGestureDetector(
                  excludeFromSemantics: true,
                  behavior: HitTestBehavior.opaque,
                  gestures: {
                    EagerGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<
                          EagerGestureRecognizer
                        >(
                          () => EagerGestureRecognizer(
                            allowedButtonsFilter: (buttons) => buttons == 1,
                          ),
                          (_) {},
                        ),
                  },
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (event) => _down(event, tab),
                    onPointerMove: (event) => _move(event, tab),
                    onPointerCancel: (event) {
                      if (_pointer == event.pointer) {
                        _select(widget.index, commit: false);
                      }
                    },
                    onPointerUp: (event) => _up(event, tab),
                    child: RepaintBoundary(
                      child: AnimatedBuilder(
                        animation: _trackMotion,
                        builder: (_, track) => Transform.translate(
                          offset: Offset(
                            _offset.value,
                            _liquid ? -_lens.lift * 1.5 : 0,
                          ),
                          child: Transform.scale(
                            scale:
                                1 +
                                (_liquid
                                        ? _height.value.clamp(-.25, 1.0)
                                        : 0.0) *
                                    14 /
                                    length,
                            child: track,
                          ),
                        ),
                        child: Stack(
                          clipBehavior: Clip.none,
                          fit: StackFit.expand,
                          children: [
                            RepaintBoundary(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: shape,
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: dark ? .36 : .14,
                                      ),
                                      blurRadius: 15,
                                      blurStyle: BlurStyle.outer,
                                      offset: const Offset(0, 4),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            RepaintBoundary(
                              child: ClipRRect(
                                borderRadius: shape,
                                child: _backdrop(length, dark),
                              ),
                            ),
                            if (_liquid)
                              RepaintBoundary(
                                child: CustomPaint(
                                  painter: _GlassRim(
                                    dark,
                                    _motion == null ? null : _tilt,
                                  ),
                                ),
                              ),
                            Positioned(
                              left: -_LensPaint.padX,
                              right: -_LensPaint.padX,
                              top: -_LensPaint.padY,
                              bottom: -_LensPaint.padY,
                              child: RepaintBoundary(
                                child: CustomPaint(
                                  painter: _LensPaint(
                                    _lens,
                                    dark,
                                    _liquid,
                                    _motion != null,
                                  ),
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.all(4),
                              child: _tabsRow(),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Same bounds for the physical backdrop refraction and its visible outline.
class _Lens {
  _Lens(this.position, this.width, this.height, this.tilt);
  final AnimationController position, width, height;
  final ValueNotifier<Offset> tilt;
  late final changed = Listenable.merge([position, width, height, tilt]);

  double get lift => height.value.clamp(0.0, 1.0);
  Rect bounds(double length, bool liquid) {
    final slot = (length - 8) / 4;
    final x = position.value.clamp(-.09, 3.09);
    final speed = (position.velocity.abs() / 10).clamp(0.0, 1.0);
    return Rect.fromCenter(
      center: Offset(4 + slot * (x + .5 + (position.value - x) * .12), 32),
      width: slot * (1 + width.value * (liquid ? .285 : .08) + .16 * speed),
      height: 56 * (1 + height.value * (liquid ? .38 : .1) - .065 * speed),
    );
  }
}

// Thin opposing highlights follow gravity only. A tap never sweeps a light
// across the bar or changes the light source.
class _GlassRim extends CustomPainter {
  _GlassRim(this.dark, this.tilt) : super(repaint: tilt);
  final bool dark;
  final ValueNotifier<Offset>? tilt;

  static void stroke(Canvas canvas, RRect rim, bool dark, Offset? tilt) {
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1;
    if (tilt == null) {
      pen.color = Colors.white.withValues(alpha: dark ? .16 : .46);
      canvas.drawRRect(rim, pen);
      return;
    }
    final angle = (tilt.dx * .6 + tilt.dy * .25).clamp(-1.0, 1.0);
    final edge = SweepGradient(
      transform: GradientRotation(angle * .58),
      colors: [
        Colors.black12,
        Colors.white.withValues(alpha: dark ? .44 : .83),
        Colors.transparent,
        Colors.black12,
        Colors.transparent,
        Colors.white.withValues(alpha: dark ? .54 : .92),
        Colors.transparent,
        Colors.black12,
      ],
      stops: const [0, .087, .21, .36, .46, .59, .72, 1],
    );
    canvas.drawRRect(rim, pen..shader = edge.createShader(rim.outerRect));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(.6);
    final rim = RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2));
    final gradient = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Colors.white.withValues(alpha: dark ? .12 : .45),
        Colors.transparent,
        Colors.transparent,
        Colors.black.withValues(alpha: .045),
      ],
      stops: const [0, .21, .85, 1],
    );
    canvas.drawRRect(rim, Paint()..shader = gradient.createShader(rect));
    stroke(canvas, rim, dark, tilt?.value);
  }

  @override
  bool shouldRepaint(_GlassRim old) => old.dark != dark || old.tilt != tilt;
}

/// The lens moves by painting only. No positioned children are relaid out on
/// pointer updates, and the lifted shape has enough room inside its paint box.
class _LensPaint extends CustomPainter {
  _LensPaint(this.lens, this.dark, this.liquid, this.dynamicRim)
    : super(repaint: lens.changed);
  static const padX = 36.0, padY = 18.0;
  final _Lens lens;
  final bool dark, liquid, dynamicRim;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = lens
        .bounds(size.width - padX * 2, liquid)
        .shift(const Offset(padX, padY));
    final rim = RRect.fromRectAndRadius(
      rect.deflate(.6),
      Radius.circular(rect.height / 2),
    );
    final lift = liquid ? lens.lift : 0.0;
    if (lift > 0) {
      canvas.drawDRRect(
        rim.inflate(1.8).shift(Offset(0, 1.2 * lift)),
        rim,
        Paint()..color = Colors.black.withValues(alpha: .095 * lift),
      );
    }
    canvas.drawRRect(
      rim,
      Paint()
        ..color = (dark ? Colors.white : Colors.black).withValues(
          alpha: (dark ? .145 : .10) * (1 - .76 * lift),
        ),
    );
    if (liquid) {
      _GlassRim.stroke(canvas, rim, dark, dynamicRim ? lens.tilt.value : null);
    }
  }

  @override
  bool shouldRepaint(_LensPaint old) =>
      old.dark != dark ||
      old.liquid != liquid ||
      old.dynamicRim != dynamicRim ||
      old.lens != lens;
}
