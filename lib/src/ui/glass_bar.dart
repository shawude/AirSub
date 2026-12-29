part of 'app.dart';

/// Android's floating navigation surface. The outer filter samples the page,
/// the moving lens samples the already composited tab icons and type.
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
  static const _labels = ['互传', '文件', '剪贴板', '收藏'];
  late final _position = AnimationController.unbounded(
    vsync: this,
    value: widget.index.toDouble(),
  );
  late final _width = AnimationController.unbounded(vsync: this);
  late final _height = AnimationController.unbounded(vsync: this);
  late final _offset = AnimationController.unbounded(vsync: this);
  late final _glint = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 650),
    value: 1,
  );
  late final _changes = Listenable.merge([
    _position,
    _width,
    _height,
    _offset,
    _glint,
  ]);
  StreamSubscription<dynamic>? _motion;
  ui.FragmentShader? _background, _lens;
  Offset _tilt = Offset.zero;
  Timer? _release;
  int? _pointer;
  late int _destination = widget.index;
  double _anchor = 0, _lastX = 0, _speed = 0, _touchY = 0;
  Duration _lastTime = Duration.zero;
  bool _still = false, _loading = false, _drag = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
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
    if (Platform.isAndroid && _liquid && widget.tilt && !_still) {
      _motion ??= _motionChannel.receiveBroadcastStream().listen((v) {
        if (!mounted || v is! List || v.length < 2) return;
        final tilt = Offset((v[0] as num).toDouble(), (v[1] as num).toDouble());
        if ((_tilt - tilt).distance > .014) {
          setState(() => _tilt = Offset.lerp(_tilt, tilt, .42)!);
        }
      }, onError: (_) {});
    } else {
      _motion?.cancel();
      _motion = null;
      _tilt = Offset.zero;
    }
  }

  Future<void> _load() async {
    try {
      final program = await _program;
      if (mounted) {
        setState(() {
          _background = program.fragmentShader();
          _lens = program.fragmentShader();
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
    for (final c in [_position, _width, _height, _offset, _glint]) {
      c.dispose();
    }
    _background?.dispose();
    _lens?.dispose();
    super.dispose();
  }

  void _spring(
    AnimationController control,
    double end,
    double stiffness,
    double damping, [
    double? velocity,
  ]) {
    if (_still) {
      control.value = end;
      return;
    }
    control.animateWith(
      SpringSimulation(
        SpringDescription(mass: 1, stiffness: stiffness, damping: damping),
        control.value,
        end,
        velocity ?? control.velocity,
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
    _glint.forward(from: 0);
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
      final held = (_glint.value * 650).round();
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
    if (_pointer != null) return;
    _pointer = e.pointer;
    _drag = false;
    _lastTime = e.timeStamp;
    _anchor = _lastX = e.localPosition.dx;
    _speed = 0;
    _touchY = (e.localPosition.dy - 32) / 32;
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
    _touchY = ((e.localPosition.dy - 32) / 32).clamp(-1, 1);
    final raw = (x - 4) / step - .5;
    final pos = raw.clamp(0.0, 3.0);
    _offset.value = (math.atan((raw - pos) * 1.5) * 5).clamp(-6, 6);
    _spring(_position, pos, 1380, 55, _position.velocity.clamp(-15, 15));
  }

  void _up(PointerUpEvent e, double step) {
    if (_pointer != e.pointer) return;
    final speed = _drag && (e.timeStamp - _lastTime).inMilliseconds < 80
        ? _speed
        : 0.0;
    _select(_indexAt(e.localPosition.dx, step), velocity: speed);
  }

  ui.ImageFilter _surfaceFilter(
    ui.FragmentShader? shader,
    double press,
    bool thumb,
  ) {
    final blur = ui.ImageFilter.blur(
      sigmaX: 4,
      sigmaY: 4,
      tileMode: TileMode.clamp,
    );
    if (shader == null || !_liquid) return blur;
    shader
      ..setFloat(2, _tilt.dx)
      ..setFloat(3, _tilt.dy)
      ..setFloat(4, press)
      ..setFloat(5, thumb ? 1 : 0);
    final bend = ui.ImageFilter.shader(
      shader,
      filterQuality: ui.FilterQuality.low,
    );
    return thumb ? bend : ui.ImageFilter.compose(outer: bend, inner: blur);
  }

  Widget _tabsRow(double pos, double touch) {
    final chosen = pos.round().clamp(0, 3);
    return Row(
      children: [
        for (int i = 0; i < 4; i++)
          Expanded(
            child: Semantics(
              button: true,
              selected: i == chosen,
              label: _labels[i],
              onTap: () {
                _lift();
                _select(i);
              },
              child: ExcludeSemantics(
                child: Transform.scale(
                  scale:
                      1 +
                      (1 - (pos - i).abs()).clamp(0.0, 1.0) *
                          touch *
                          (_lens == null ? 0.20 : .11),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        i == chosen ? _icons[i] : _tabs[i].$2,
                        color: chosen == i
                            ? context.ink
                            : gray(context.dark ? 191 : 79),
                        size: 23,
                      ),
                      const SizedBox(height: 1),
                      Text(
                        _labels[i],
                        maxLines: 1,
                        textScaler: TextScaler.linear(
                          MediaQuery.textScalerOf(context)
                              .scale(1)
                              .clamp(1.0, 1.25),
                        ),
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.28,
                          fontWeight: i == chosen
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: chosen == i
                              ? context.ink
                              : gray(context.dark ? 191 : 79),
                        ),
                      ),
                    ],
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
                final tab = (b.maxWidth - 8) / 4;
                return Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (event) => _down(event, tab),
                  onPointerMove: (event) => _move(event, tab),
                  onPointerCancel: (event) {
                    if (_pointer == event.pointer) {
                      _select(widget.index, commit: false);
                    }
                  },
                  onPointerUp: (event) => _up(event, tab),
                  child: AnimatedBuilder(
                    animation: _changes,
                    builder: (ctx, _) {
                      final pos = _position.value.clamp(-.09, 3.09);
                      final touch = _height.value.clamp(-.25, 1.0);
                      final velocity = (_position.velocity / 10).clamp(
                        -1.0,
                        1.0,
                      );
                      final lift = _liquid ? math.max(0.0, touch) : 0.0;
                      final scaleX =
                          1 +
                          _width.value * (_liquid ? 0.285 : .08) +
                          .16 * velocity.abs();
                      final scaleY =
                          1 +
                          _height.value * (_liquid ? 0.38 : .1) -
                          .065 * velocity.abs();
                      final point = Offset(
                        _tilt.dx + .42 * (pos / 1.5 - 1) + velocity * .48,
                        _tilt.dy + _touchY * lift,
                      );
                      final sweep = _still ? 1.0 : _glint.value;
                      final track = dark
                          ? const Color(0xff303033)
                          : const Color(0xfff2f2f4);
                      final pill = dark ? Colors.white : Colors.black;
                      final thickness = tab * scaleX;
                      final displacement = (_position.value - pos) * tab * .12;
                      final center = 4 + tab * (pos + .5) + displacement;
                      return Transform.translate(
                        offset: Offset(_offset.value, -lift * 1.5),
                        child: Transform.scale(
                          scale: 1 + (_liquid ? touch : 0.0) * 14 / b.maxWidth,
                          child: Stack(
                            clipBehavior: Clip.none,
                            fit: StackFit.expand,
                            children: [
                              CustomPaint(
                                painter: _GlassPaint(
                                  dark,
                                  point,
                                  lift,
                                  sweep,
                                  shadow: true,
                                ),
                              ),
                              ClipRRect(
                                borderRadius: shape,
                                child: BackdropFilter(
                                  enabled: widget.blur,
                                  filter: _surfaceFilter(
                                    _background,
                                    lift,
                                    false,
                                  ),
                                  child: ColoredBox(
                                    color: track.withValues(
                                      alpha: widget.blur
                                          ? (dark ? 0.49 : .54)
                                          : 1,
                                    ),
                                  ),
                                ),
                              ),
                              if (_liquid)
                                CustomPaint(
                                  painter: _GlassPaint(
                                    dark,
                                    point,
                                    lift,
                                    sweep,
                                  ),
                                ),
                              Positioned(
                                left: center - thickness / 2,
                                top: 32 - scaleY * 28,
                                width: thickness,
                                height: scaleY * 56,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: pill.withValues(
                                      alpha: (dark ? 0.145 : .10) * (1 - lift),
                                    ),
                                    borderRadius: shape,
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(4),
                                child: _tabsRow(pos, touch),
                              ),
                              if (_liquid)
                                Positioned(
                                  left: center - thickness / 2,
                                  top: 32 - scaleY * 28,
                                  width: thickness,
                                  height: scaleY * 56,
                                  child: IgnorePointer(
                                    child: Stack(
                                      fit: StackFit.expand,
                                      clipBehavior: Clip.none,
                                      children: [
                                        CustomPaint(
                                          painter: _GlassPaint(
                                            dark,
                                            point,
                                            lift,
                                            sweep,
                                            thumb: true,
                                            shadow: true,
                                          ),
                                        ),
                                        if (_lens != null && lift > .002)
                                          ClipRRect(
                                            borderRadius: shape,
                                            child: BackdropFilter(
                                              filter: _surfaceFilter(
                                                _lens,
                                                lift,
                                                true,
                                              ),
                                              child: const SizedBox.expand(),
                                            ),
                                          ),
                                        CustomPaint(
                                          painter: _GlassPaint(
                                            dark,
                                            point,
                                            lift,
                                            sweep,
                                            thumb: true,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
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

/// Two opposing light sources make glints slide along the rim. Only paint
/// shadows outside the glass, otherwise they darken its sampled background.
class _GlassPaint extends CustomPainter {
  const _GlassPaint(
    this.dark,
    this.tilt,
    this.lift,
    this.sweep, {
    this.thumb = false,
    this.shadow = false,
  });
  final bool dark, thumb, shadow;
  final Offset tilt;
  final double lift, sweep;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final radius = size.height / 2;
    final shape = RRect.fromRectAndRadius(
      rect.deflate(.7),
      Radius.circular(radius),
    );
    final alpha = thumb ? 0.28 + .72 * lift : 1.0;
    Color light(double v) =>
        Colors.white.withValues(alpha: (v * alpha).clamp(0, 1));
    Color shade(double v) =>
        Colors.black.withValues(alpha: (v * alpha).clamp(0, 1));
    if (shadow) {
      canvas.save();
      canvas.clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(rect.inflate(30))
          ..addRRect(shape),
      );
      canvas.drawRRect(
        shape.shift(Offset(0, thumb ? 4 : 5)),
        Paint()
          ..color = shade(
            thumb
                ? 0.24 * lift
                : dark
                ? 0.36
                : .14,
          )
          ..maskFilter = ui.MaskFilter.blur(BlurStyle.normal, thumb ? 6 : 9),
      );
      canvas.restore();
      return;
    }
    canvas.save();
    canvas.clipRRect(shape);
    final v = (tilt.dx * .65 + tilt.dy * .25).clamp(-1.2, 1.2);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment(-.025 + v * .07, -1),
          end: Alignment(.035 + v * .07, 1),
          colors: [
            light(dark ? 0.18 : .65),
            light(dark ? 0.026 : .105),
            Colors.transparent,
            shade(.025),
            light(dark ? 0.085 : .31),
          ],
          stops: const [0, .13, .43, .79, 1],
        ).createShader(rect),
    );
    // Reflections of the light source on the left and right shoulders.
    for (final direction in [-1.0, 1.0]) {
      final p = Offset(direction < 0 ? radius : rect.width - radius, radius);
      final angle = (direction < 0 ? 3.9 : .73) + v * (thumb ? 0.57 : .42);
      final focus = p + Offset(math.cos(angle), math.sin(angle)) * radius;
      canvas.drawCircle(
        focus,
        radius * 1.6,
        Paint()
          ..shader = ui.Gradient.radial(
            focus,
            radius * 1.6,
            [
              light(dark ? 0.31 : .79),
              light(dark ? 0.06 : .17),
              Colors.transparent,
            ],
            const [0, .35, 1],
          ),
      );
    }
    if (sweep < 1) {
      final peak = math.sin(sweep * math.pi);
      final x = (rect.width + radius * 3) * sweep - radius * 1.5;
      canvas.drawRect(
        rect,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(x - radius, 0),
            Offset(x + radius, -radius * .8),
            [
              Colors.transparent,
              light(peak * .04),
              light(peak * (dark ? 0.19 : .49)),
              light(peak * .08),
              Colors.transparent,
            ],
            const [0, .22, .46, .60, 1],
          ),
      );
    }
    final outline = Paint()..style = PaintingStyle.stroke;
    canvas.drawRRect(
      shape.deflate(1),
      outline
        ..strokeWidth = 2
        ..color = shade(thumb ? 0.12 : .07)
        ..maskFilter = const ui.MaskFilter.blur(BlurStyle.normal, 1.9),
    );
    canvas.restore();
    final spin = GradientRotation(v * (thumb ? 0.37 : .15));
    final specular = SweepGradient(
      transform: spin,
      colors: [
        shade(.09),
        light(.91),
        light(.18),
        shade(.10),
        light(.05),
        light(.98),
        light(.18),
        shade(.14),
        shade(.09),
      ],
      stops: const [0, .084, .19, .36, .46, .586, .69, .84, 1],
    );
    canvas.drawRRect(
      shape,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = thumb ? 1.35 : 1.2
        ..shader = specular.createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_GlassPaint old) =>
      old.tilt != tilt ||
      old.dark != dark ||
      old.lift != lift ||
      old.sweep != sweep ||
      old.thumb != thumb ||
      old.shadow != shadow;
}
