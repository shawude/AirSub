part of 'app.dart';

/// A private message is never laid out or painted until its owner opens it.
/// The surrounding message handles input, expiry and the viewer lifecycle.
class ParticleVeil extends StatefulWidget {
  const ParticleVeil({
    super.key,
    required this.mine,
    required this.revealed,
    required this.child,
    required this.seconds,
    this.image = false,
    this.video = false,
    this.indicator,
  });
  final bool mine, revealed, image, video;
  final int seconds;
  final Widget? child, indicator;

  @override
  State<ParticleVeil> createState() => _ParticleVeilState();
}

class _ParticleVeilState extends State<ParticleVeil>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _open = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 290),
    value: 1,
  );
  final _pulse = _VeilPulse();
  ScrollPosition? _scroll;
  bool _animate = false;
  bool _active = true;
  bool get _visible => widget.revealed && widget.child != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _active = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    _sync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (_scroll != position) {
      _scroll?.isScrollingNotifier.removeListener(_sync);
      _scroll = position;
      _scroll?.isScrollingNotifier.addListener(_sync);
    }
    _animate =
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context) &&
        ModalRoute.isCurrentOf(context) != false;
    _sync();
  }

  @override
  void didUpdateWidget(ParticleVeil oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_visible &&
        (!oldWidget.revealed || oldWidget.child == null) &&
        _animate &&
        _active) {
      _open.forward(from: 0);
    }
    _sync();
  }

  void _sync() {
    final running =
        _active && _animate && !(_scroll?.isScrollingNotifier.value ?? false);
    _pulse.enabled = running && !_visible;
    if ((!running || !_visible) && _open.isAnimating) _open.value = 1;
  }

  @override
  void dispose() {
    _scroll?.isScrollingNotifier.removeListener(_sync);
    WidgetsBinding.instance.removeObserver(this);
    _open.dispose();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ground = widget.mine ? context.ink : gray(context.dark ? 47 : 238);
    final ink = widget.mine ? context.contrasting : context.ink;
    Widget veil(double reveal) => RepaintBoundary(
      child: CustomPaint(
        painter: _VeilPaint(
          pulse: _pulse,
          ink: ink,
          ground: ground,
          reveal: reveal,
          media: widget.image,
        ),
        child: const SizedBox.expand(),
      ),
    );
    if (_visible) {
      // No cross-fade or saved snapshot: re-sealing drops this whole branch.
      return Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child!,
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _open,
                builder: (_, _) => _open.isCompleted
                    ? const SizedBox.shrink()
                    : veil(_open.value),
              ),
            ),
          ),
        ],
      );
    }
    return Semantics(
      label:
          '阅后即焚${widget.video
              ? '视频'
              : widget.image
              ? '图片'
              : '文字'}，${widget.seconds} 秒',
      excludeSemantics: true,
      child: SizedBox(
        width: widget.image ? 240 : 190,
        height: widget.image ? 138 : 60,
        child: Stack(
          fit: StackFit.expand,
          children: [
            veil(0),
            Center(
              child:
                  widget.indicator ??
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          widget.video
                              ? Icons.play_circle_outline_rounded
                              : Icons.local_fire_department_outlined,
                          color: ink,
                          size: 15,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          '${widget.seconds} 秒',
                          style: TextStyle(
                            color: ink,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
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
  }
}

/// Only painted covers request the next pulse. A single one-shot timer serves
/// all visible rows; the cache outside a viewport has no permanent ticker.
class _VeilPulse extends ValueNotifier<double> {
  _VeilPulse() : super(_seed.nextDouble() * 100);
  static final _seed = math.Random(191);
  static final _pending = <_VeilPulse>{};
  static Timer? _timer;
  bool _enabled = false;

  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    if (value) {
      notifyListeners();
    } else {
      _pending.remove(this);
      if (_pending.isEmpty) {
        _timer?.cancel();
        _timer = null;
      }
    }
  }

  void painted() {
    if (!_enabled) return;
    _pending.add(this);
    _timer ??= Timer(const Duration(milliseconds: 40), () {
      _timer = null;
      final active = _pending.toList(growable: false);
      _pending.clear();
      for (final pulse in active) {
        if (pulse._enabled) pulse.value += .04;
      }
    });
  }

  @override
  void dispose() {
    enabled = false;
    super.dispose();
  }
}

class _VeilPaint extends CustomPainter {
  _VeilPaint({
    required this.pulse,
    required this.ink,
    required this.ground,
    required this.reveal,
    required this.media,
  }) : super(repaint: pulse);
  final _VeilPulse pulse;
  final Color ink, ground;
  final double reveal;
  final bool media;

  // Precomputed clumps over a diffuse bed. Each cloud has a small independent
  // orbit; drawRawPoints batches thousands of grains into twelve draw calls.
  static List<Float32List> _clouds(int height) {
    final random = math.Random(430);
    return List.generate(12, (layer) {
      final groups = height ~/ 4;
      final points = Float32List(groups * 24);
      for (var i = 0; i < groups; i++) {
        final x = random.nextDouble() * 1.1 - .55;
        final y = random.nextDouble() * 1.16 - .58;
        for (var j = 0; j < 12; j++) {
          final p = i * 24 + 2 * j;
          points[p] = j < 6
              ? x * 234 + random.nextDouble() * 14 - 7
              : random.nextDouble() * 268 - 134;
          points[p + 1] = j < 6
              ? y * height + random.nextDouble() * 9 - 4.5
              : (random.nextDouble() - .5) * (height + 18);
        }
      }
      return points;
    }, growable: false);
  }

  static final _text = _clouds(60), _media = _clouds(138);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    pulse.painted();
    final opening = Curves.easeOutCubic.transform(reveal);
    final fade = 1 - opening;
    final bounds = Offset.zero & size;
    final center = bounds.center;
    final shape = RRect.fromRectAndRadius(bounds, const Radius.circular(15));
    final paint = Paint();
    canvas.save();
    canvas.clipRRect(shape);
    canvas.drawRect(bounds, paint..color = ground.withValues(alpha: fade));
    final layers = media ? _media : _text;
    final t = pulse.value;
    paint.strokeCap = StrokeCap.round;
    for (var i = 0; i < layers.length; i++) {
      final angle = t * (.92 + .08 * i) + i * 2.4;
      final depth = (i + 1) / layers.length;
      final x = math.sin(angle) * (3 + 6 * depth);
      final y = math.cos(angle * .78) * (2 + 3 * depth);
      final brightness = .22 + .23 * depth + .095 * math.sin(angle * 1.3);
      paint
        ..strokeWidth = (.66 + 1.03 * depth) * (1 - reveal * .55)
        ..color = ink.withValues(alpha: brightness * (1 - reveal));
      canvas.save();
      canvas.translate(center.dx + x, center.dy + y);
      final scale = 1 + opening * (1.4 + depth);
      canvas.scale(
        scale * math.max(1, size.width / 240),
        scale * math.max(1, size.height / (media ? 138 : 60)),
      );
      canvas.drawRawPoints(ui.PointMode.points, layers[i], paint);
      canvas.restore();
    }
    // A feathered clearing keeps the timer legible without adding a badge.
    canvas.translate(center.dx, center.dy);
    canvas.scale(1, .53);
    canvas.drawCircle(
      Offset.zero,
      49,
      paint
        ..shader = ui.Gradient.radial(
          Offset.zero,
          49,
          [
            ground.withValues(alpha: .94 * fade),
            ground.withValues(alpha: .84 * fade),
            ground.withValues(alpha: 0),
          ],
          const [0, .45, 1],
        )
        ..color = Colors.white,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_VeilPaint old) =>
      old.ink != ink ||
      old.ground != ground ||
      old.reveal != reveal ||
      old.media != media ||
      old.pulse != pulse;
}
