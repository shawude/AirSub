part of 'app.dart';

/// A floating four-way selector for the handset. No screen captures: the
/// surface below the bar is filtered in place, including while scrolling.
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
  static const _channel = EventChannel('airsub/tilt');
  static final _program = ui.FragmentProgram.fromAsset('shaders/glass.frag');
  final _icons = const [
    Icons.chat_bubble_rounded,
    Icons.folder_rounded,
    Icons.content_paste_rounded,
    Icons.star_rounded,
  ];
  final _titles = const ['互传', '文件', '剪贴板', '收藏'];
  late final _slot = AnimationController.unbounded(
    vsync: this,
    value: widget.index.toDouble(),
  );
  late final _press = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 135),
    reverseDuration: const Duration(milliseconds: 210),
  );
  StreamSubscription<dynamic>? _motion;
  ui.FragmentShader? _shader;
  Offset _tilt = Offset.zero;
  double _bend = 0;
  bool _drag = false, _still = false, _loading = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    _setup();
  }

  @override
  void didUpdateWidget(GlassBar old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index && !_drag) _settle(widget.index);
    if (old.tilt != widget.tilt ||
        old.liquid != widget.liquid ||
        old.blur != widget.blur) {
      _setup();
    }
  }

  void _setup() {
    final active = widget.liquid && widget.blur;
    if (active &&
        ui.ImageFilter.isShaderFilterSupported &&
        _shader == null &&
        !_loading) {
      _loading = true;
      _initShader();
    }
    if (Platform.isAndroid && active && widget.tilt && !_still) {
      _motion ??= _channel.receiveBroadcastStream().listen((value) {
        if (!mounted || value is! List || value.length < 2) return;
        final point = Offset(
          (value[0] as num).toDouble(),
          (value[1] as num).toDouble(),
        );
        if ((_tilt - point).distance > .018) setState(() => _tilt = point);
      }, onError: (_) {});
    } else {
      _motion?.cancel();
      _motion = null;
      _tilt = Offset.zero;
    }
  }

  Future<void> _initShader() async {
    try {
      final program = await _program;
      if (mounted) setState(() => _shader = program.fragmentShader());
    } catch (_) {
      /* The platform blur and bevel also work without Impeller. */
    }
  }

  @override
  void dispose() {
    _motion?.cancel();
    _slot.dispose();
    _press.dispose();
    _shader?.dispose();
    super.dispose();
  }

  void _settle(int i, [double speed = 0]) {
    if (_still) {
      _slot.value = i.toDouble();
      return;
    }
    _slot.animateWith(
      SpringSimulation(
        const SpringDescription(mass: 1, stiffness: 415, damping: 32),
        _slot.value,
        i.toDouble(),
        speed.clamp(-6, 6),
        tolerance: const Tolerance(distance: .001, velocity: .006),
      ),
    );
  }

  void _choose(int i, [double speed = 0]) {
    _drag = false;
    _press.reverse();
    _settle(i, speed);
    if (widget.index != i) {
      HapticFeedback.selectionClick();
      widget.select(i);
    }
  }

  void _down() {
    if (!_still) _press.forward();
  }

  void _pan(double x, double tab) {
    final raw = (x - 4) / tab - .5;
    final locked = raw.clamp(0.0, 3.0);
    _bend = ((raw - locked) * tab * .18).clamp(-4.0, 4.0);
    _slot.value = locked + _bend / tab;
  }

  ui.ImageFilter _filter(double pos, double press) {
    final blur = ui.ImageFilter.blur(
      sigmaX: 4,
      sigmaY: 4,
      tileMode: TileMode.clamp,
    );
    final shader = _shader;
    if (shader == null || !widget.liquid) return blur;
    shader
      ..setFloat(2, _tilt.dx)
      ..setFloat(3, _tilt.dy)
      ..setFloat(4, (pos + .5) / 4)
      ..setFloat(5, press);
    return ui.ImageFilter.compose(
      outer: ui.ImageFilter.shader(shader, filterQuality: ui.FilterQuality.low),
      inner: blur,
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = context.dark;
    final margin = MediaQuery.sizeOf(context).width < 360 ? 16.0 : 28.0;
    final liquid = widget.liquid && widget.blur;
    final track = dark ? const Color(0xff272729) : const Color(0xfff3f3f5);
    final light = Alignment(-.55 + _tilt.dx * .8, -.95 + _tilt.dy * .38);
    return Padding(
      padding: EdgeInsets.fromLTRB(margin, 10, margin, GlassBar.floor(context)),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: SizedBox(
            height: 64,
            child: LayoutBuilder(
              builder: (ctx, b) {
                final tab = (b.maxWidth - 8) / 4;
                int indexAt(double x) => ((x - 4) / tab).floor().clamp(0, 3);
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTapDown: (_) => _down(),
                  onTapUp: (d) => _choose(indexAt(d.localPosition.dx)),
                  onTapCancel: () {
                    if (!_drag) _press.reverse();
                  },
                  onHorizontalDragStart: (d) {
                    _drag = true;
                    _down();
                    _pan(d.localPosition.dx, tab);
                  },
                  onHorizontalDragUpdate: (d) => _pan(d.localPosition.dx, tab),
                  onHorizontalDragCancel: () => _choose(widget.index),
                  onHorizontalDragEnd: (d) => _choose(
                    _slot.value.round().clamp(0, 3),
                    d.velocity.pixelsPerSecond.dx / tab,
                  ),
                  child: AnimatedBuilder(
                    animation: Listenable.merge([_slot, _press]),
                    builder: (ctx, _) {
                      final pos = _slot.value;
                      final press = Curves.easeOut.transform(_press.value);
                      final stretch = liquid ? press : 0.0;
                      final chosen = pos.round().clamp(0, 3);
                      final shine = dark ? 0.38 : .96;
                      final pillColor = dark
                          ? const Color(0xffe8e8ee)
                          : const Color(0xff15151a);
                      const capsule = BorderRadius.all(Radius.circular(48));
                      return Transform.translate(
                        offset: Offset(_bend * press, 0),
                        child: Transform.scale(
                          scale: 1 + stretch * .019,
                          child: Stack(
                            clipBehavior: Clip.none,
                            fit: StackFit.expand,
                            children: [
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: capsule,
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: dark ? 0.31 : .115,
                                      ),
                                      blurRadius: 19,
                                      offset: const Offset(0, 5),
                                      spreadRadius: -2,
                                    ),
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: dark ? 0.23 : .08,
                                      ),
                                      blurRadius: 3,
                                      offset: const Offset(0, 1),
                                    ),
                                  ],
                                ),
                              ),
                              ClipRRect(
                                borderRadius: capsule,
                                child: BackdropFilter(
                                  enabled: widget.blur,
                                  filter: _filter(pos, stretch),
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: capsule,
                                      color: track.withValues(
                                        alpha: widget.blur
                                            ? (dark ? 0.56 : .59)
                                            : 1,
                                      ),
                                      border: Border.all(
                                        width: 1,
                                        color: Colors.white.withValues(
                                          alpha: liquid ? shine * .55 : .08,
                                        ),
                                      ),
                                      gradient: liquid
                                          ? LinearGradient(
                                              begin: light,
                                              end: -light,
                                              colors: [
                                                Colors.white.withValues(
                                                  alpha: dark ? 0.14 : .51,
                                                ),
                                                Colors.white.withValues(
                                                  alpha: dark ? 0.02 : .08,
                                                ),
                                                Colors.black.withValues(
                                                  alpha: dark ? 0.07 : .027,
                                                ),
                                                Colors.white.withValues(
                                                  alpha: dark ? 0.07 : .25,
                                                ),
                                              ],
                                              stops: const [0, .36, .78, 1],
                                            )
                                          : null,
                                    ),
                                  ),
                                ),
                              ),
                              if (liquid)
                                IgnorePointer(
                                  child: CustomPaint(
                                    painter: _Rim(_tilt, dark, stretch),
                                  ),
                                ),
                              Positioned(
                                left: 4 + tab * pos,
                                top: 4,
                                width: tab,
                                height: 56,
                                child: Transform.scale(
                                  scaleX: 1 + stretch * .11,
                                  scaleY: 1 + stretch * .19,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: capsule,
                                      color: pillColor.withValues(
                                        alpha:
                                            (dark ? 0.139 : .088) *
                                            (1 - .45 * stretch),
                                      ),
                                      border: Border.all(
                                        color: Colors.white.withValues(
                                          alpha: liquid
                                              ? (.12 + stretch * .53)
                                              : 0,
                                        ),
                                        width: 1,
                                      ),
                                      gradient: stretch > .01
                                          ? RadialGradient(
                                              center: light,
                                              radius: 1.8,
                                              colors: [
                                                Colors.white.withValues(
                                                  alpha: .32 * stretch,
                                                ),
                                                Colors.transparent,
                                              ],
                                            )
                                          : null,
                                      boxShadow: stretch > .01
                                          ? [
                                              BoxShadow(
                                                color: Colors.black.withValues(
                                                  alpha: .085 * stretch,
                                                ),
                                                blurRadius: 10,
                                                offset: const Offset(0, 3),
                                              ),
                                            ]
                                          : null,
                                    ),
                                    child: liquid
                                        ? CustomPaint(
                                            painter: _Rim(
                                              -_tilt,
                                              dark,
                                              stretch,
                                              inner: true,
                                            ),
                                          )
                                        : null,
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(4),
                                child: Row(
                                  children: [
                                    for (int i = 0; i < 4; i++)
                                      Expanded(
                                        child: Semantics(
                                          button: true,
                                          selected: chosen == i,
                                          label: _titles[i],
                                          onTap: () => _choose(i),
                                          child: ExcludeSemantics(
                                            child: Transform.scale(
                                              scale:
                                                  1 +
                                                  (chosen == i
                                                      ? stretch * .12
                                                      : 0),
                                              child: Column(
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                children: [
                                                  Icon(
                                                    i == chosen
                                                        ? _icons[i]
                                                        : _tabs[i].$2,
                                                    color: chosen == i
                                                        ? context.ink
                                                        : gray(dark ? 194 : 80),
                                                    size: 23,
                                                  ),
                                                  const SizedBox(height: 1),
                                                  Text(
                                                    _titles[i],
                                                    maxLines: 1,
                                                    textScaler: TextScaler.linear(
                                                      MediaQuery.textScalerOf(
                                                            context,
                                                          )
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
                                                          : gray(
                                                              dark ? 194 : 80,
                                                            ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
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

class _Rim extends CustomPainter {
  const _Rim(this.tilt, this.dark, this.press, {this.inner = false});
  final Offset tilt;
  final bool dark, inner;
  final double press;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(.75);
    final light = Colors.white.withValues(
      alpha: (dark ? 0.55 : .98) * (inner ? 0.32 + .68 * press : 1),
    );
    final shade = Colors.black.withValues(alpha: dark ? 0.28 : .10);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = inner ? 1 : 1.3
      ..shader = SweepGradient(
        colors: [
          shade,
          light,
          Colors.transparent,
          shade,
          light,
          Colors.transparent,
          shade,
        ],
        stops: const [0, .099, .26, .5, .61, .76, 1],
        transform: GradientRotation(-.13 + tilt.dx * .28 + tilt.dy * .09),
      ).createShader(rect);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2)),
      paint,
    );
  }

  @override
  bool shouldRepaint(_Rim old) =>
      old.dark != dark ||
      old.tilt != tilt ||
      old.press != press ||
      old.inner != inner;
}
