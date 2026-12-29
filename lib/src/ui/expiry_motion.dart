part of 'app.dart';

/// The parent owns the chosen duration. A drag, keyboard step or button press
/// all produce the same integer value, including at the two limits.
class DurationSelector extends StatelessWidget {
  const DurationSelector({
    super.key,
    required this.seconds,
    required this.onChanged,
  });

  final int seconds;
  final ValueChanged<int> onChanged;
  static const _min = 5, _max = 60;

  @override
  Widget build(BuildContext context) {
    final value = seconds.clamp(_min, _max);
    final label = TextStyle(color: context.muted, fontSize: 12);
    Widget step(int delta) {
      final next = value + delta;
      return IconButton(
        tooltip: delta < 0 ? '减少 1 秒' : '增加 1 秒',
        style: IconButton.styleFrom(
          minimumSize: const Size.square(44),
          backgroundColor: context.surface,
          foregroundColor: context.ink,
        ),
        onPressed: next < _min || next > _max ? null : () => onChanged(next),
        icon: Icon(delta < 0 ? Icons.remove_rounded : Icons.add_rounded),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            step(-1),
            Expanded(
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: ExcludeSemantics(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _RollingSeconds(value),
                        const SizedBox(width: 5),
                        const Text('秒', style: TextStyle(fontSize: 15)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            step(1),
          ],
        ),
        Row(
          children: [
            Text('$_min', style: label),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  activeTrackColor: context.ink,
                  inactiveTrackColor: gray(context.dark ? 85 : 210),
                  thumbColor: context.ink,
                  overlayColor: context.ink.withValues(alpha: .08),
                  tickMarkShape: SliderTickMarkShape.noTickMark,
                  trackShape: const RoundedRectSliderTrackShape(),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 8,
                  ),
                ),
                child: Slider(
                  min: _min.toDouble(),
                  max: _max.toDouble(),
                  divisions: _max - _min,
                  value: value.toDouble(),
                  semanticFormatterCallback: (v) => '${v.round()} 秒',
                  onChanged: (v) => onChanged(v.round()),
                ),
              ),
            ),
            Text('$_max', style: label),
          ],
        ),
      ],
    );
  }
}

/// Draw only the two adjacent values, even when a quick drag skips many steps.
class _RollingSeconds extends StatelessWidget {
  const _RollingSeconds(this.seconds);
  final int seconds;

  @override
  Widget build(BuildContext context) {
    final target = seconds.toDouble();
    return ClipRect(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: target, end: target),
        duration: _duration(context, 140),
        curve: Curves.easeOutCubic,
        builder: (context, value, _) {
          final lower = value.floor();
          final fraction = value - lower;
          Widget digit(int number, double offset) => FractionalTranslation(
            translation: Offset(0, offset),
            child: Opacity(
              opacity: 1 - offset.abs(),
              child: Text(
                '$number',
                style: const TextStyle(
                  fontSize: 29,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                  fontFeatures: [ui.FontFeature.tabularFigures()],
                ),
              ),
            ),
          );
          return Stack(
            alignment: Alignment.center,
            children: [
              digit(lower, -fraction),
              if (fraction != 0) digit(lower + 1, 1 - fraction),
            ],
          );
        },
      ),
    );
  }
}

/// Runs once per overlay entry. For expiring messages [child] must be the safe
/// cover. No image capture, texture readback or saved message content is needed.
class RemovalEffect extends StatefulWidget {
  const RemovalEffect({
    super.key,
    required this.burn,
    required this.mine,
    required this.child,
    required this.onFinished,
  });

  final bool burn, mine;
  final Widget child;
  final VoidCallback onFinished;

  @override
  State<RemovalEffect> createState() => _RemovalEffectState();
}

class _RemovalEffectState extends State<RemovalEffect>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion =
      AnimationController(
        vsync: this,
        duration: Duration(milliseconds: widget.burn ? 470 : 270),
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed) _finish();
      });
  bool _finished = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_finished) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _motion.value = 1;
    } else if (!_motion.isAnimating) {
      _motion.forward();
    }
  }

  void _finish() {
    if (_finished) return;
    _finished = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onFinished();
    });
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: AnimatedBuilder(
        animation: _motion,
        child: widget.child,
        builder: (context, child) {
          final t = _motion.value;
          if (t >= 1) return const SizedBox.shrink();
          if (!widget.burn) {
            final progress = Curves.easeInCubic.transform(t);
            return Transform.scale(
              alignment: widget.mine
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              scale: 1 - .45 * progress,
              child: Opacity(opacity: 1 - t * t, child: child),
            );
          }
          return Stack(
            fit: StackFit.passthrough,
            clipBehavior: Clip.none,
            children: [
              ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (rect) {
                  // Erase toward the sender. Dust rises where the mask passes.
                  final start = widget.mine
                      ? rect.centerLeft
                      : rect.centerRight;
                  final edge = Offset(
                    widget.mine ? rect.width : -rect.width,
                    0,
                  );
                  final head = t / _ExpiryDust.sweep * 1.22;
                  return ui.Gradient.linear(
                    start + edge * (head - .22),
                    start + edge * head,
                    const [Colors.transparent, Colors.white],
                  );
                },
                child: child,
              ),
              Positioned(
                left: 0,
                right: 0,
                top: -_ExpiryDust.lift,
                bottom: 0,
                child: CustomPaint(
                  painter: _ExpiryDust(t, widget.mine, context.ink),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _ExpiryDust extends CustomPainter {
  _ExpiryDust(this.t, this.mine, this.ink);
  final double t;
  final bool mine;
  final Color ink;
  static const sweep = .68, lift = 28.0;

  // Stable positions across frames. Cap work even for a wide desktop bubble.
  static final _dots = () {
    final random = math.Random(12);
    double sample() => random.nextDouble();
    return List.generate(
      200,
      (_) => (
        x: sample(),
        y: sample(),
        radius: .7 + sample() * 1.4,
        drift: sample() * 16 - 8,
        rise: 10 + sample() * 16,
      ),
    );
  }();

  @override
  void paint(Canvas canvas, Size size) {
    final height = size.height - lift;
    if (size.width <= 0 || height <= 0) return;
    final count = (height * size.width / 76).round().clamp(32, _dots.length);
    final paint = Paint();
    for (final dot in _dots.take(count)) {
      final born = (dot.x + .11) * sweep / 1.22;
      final age = (t - born) / (1 - sweep);
      if (age < 0 || age >= 1) continue;
      final x = (mine ? dot.x : 1 - dot.x) * size.width + age * dot.drift;
      final y = lift + dot.y * height - age * dot.rise;
      if (x < 2 || x > size.width - 2 || y > size.height - 2) continue;
      paint.color = ink.withValues(alpha: math.sin(age * math.pi) * .82);
      canvas.drawCircle(Offset(x, y), dot.radius * (1 - age), paint);
    }
  }

  @override
  bool shouldRepaint(_ExpiryDust oldDelegate) =>
      oldDelegate.t != t || oldDelegate.mine != mine || oldDelegate.ink != ink;
}
