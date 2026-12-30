import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'particle_system.dart';

export 'particle_system.dart' show PairingState;

/// Drive one [PairingParticleCloud]. The caller owns and disposes the controller.
class ParticleCloudController extends ChangeNotifier {
  ParticleCloudController({
    int count = 3200,
    double rotationSpeed = .26,
    double depthStrength = 1,
  }) : _system = ParticleSystem(
         count: count,
         rotationSpeed: rotationSpeed,
         depthStrength: depthStrength,
       ) {
    _system.update(0);
  }

  final ParticleSystem _system;
  final _fps = ValueNotifier<int>(0);
  bool _paused = false;

  ValueListenable<int> get framesPerSecond => _fps;
  bool get paused => _paused;
  bool get finished => _system.finished;
  PairingState get state => _system.state;
  int get count => _system.count;
  double get rotationSpeed => _system.rotationSpeed;
  double get depthStrength => _system.depthStrength;
  double get yaw => _system.yaw;
  double get pitch => _system.pitch;

  /// Selecting success again restarts the one-shot effect.
  void setState(PairingState next) {
    _system.setState(next);
    _system.update(0);
    notifyListeners();
  }

  void configure({int? count, double? rotationSpeed, double? depthStrength}) {
    if (count != null) _system.count = count;
    if (rotationSpeed != null) _system.rotationSpeed = rotationSpeed;
    if (depthStrength != null) _system.depthStrength = depthStrength;
    _system.update(0);
    notifyListeners();
  }

  void orbitBy(double deltaYaw, double deltaPitch) {
    _system.orbitBy(deltaYaw, deltaPitch);
    notifyListeners();
  }

  void flingOrbit(double velocityYaw, double velocityPitch) {
    _system.flingOrbit(velocityYaw, velocityPitch);
  }

  void resetOrbit() {
    _system.resetOrbit();
    notifyListeners();
  }

  void setPaused(bool value) {
    if (_paused == value) return;
    _paused = value;
    notifyListeners();
  }

  void _advance(double seconds) {
    _system.update(seconds);
    if (_system.finished) notifyListeners();
  }

  @override
  void dispose() {
    _fps.dispose();
    super.dispose();
  }
}

/// Renders on pure black. All camera, curl-like swirl, optical DOF, and state
/// math lives in the independent, Flutter-free [ParticleSystem].
class PairingParticleCloud extends StatefulWidget {
  const PairingParticleCloud({
    super.key,
    required this.controller,
    this.interactive = true,
    this.onTap,
    this.backgroundColor = const Color(0xff000000),
    this.radiusScale = .38,
  });

  final ParticleCloudController controller;
  final bool interactive;
  final VoidCallback? onTap;
  final Color backgroundColor;
  final double radiusScale;

  @override
  State<PairingParticleCloud> createState() => _PairingParticleCloudState();
}

class _PairingParticleCloudState extends State<PairingParticleCloud>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final Ticker _ticker = createTicker(_tick);
  final _frame = ValueNotifier<int>(0);
  final _mesh = _PointMesh();
  Duration? _previous;
  Duration _sampleStart = Duration.zero;
  int _samples = 0;
  bool _visible = false, _active = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_changed);
    final life = WidgetsBinding.instance.lifecycleState;
    _active = life == null || life == AppLifecycleState.resumed;
  }

  @override
  void didUpdateWidget(PairingParticleCloud oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      _changed();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible =
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    _sync();
  }

  void _changed() {
    _sync();
    _frame.value++;
  }

  void _sync() {
    final c = widget.controller;
    final play = _visible && _active && !c.paused && !c.finished;
    if (play == _ticker.isActive) return;
    if (play) {
      _previous = null;
      _sampleStart = Duration.zero;
      _samples = 0;
      _ticker.start();
    } else {
      _ticker.stop();
    }
  }

  void _tick(Duration elapsed) {
    final last = _previous;
    _previous = elapsed;
    if (last == null) return;
    final c = widget.controller;
    final dt = (elapsed - last).inMicroseconds / 1e6;
    c._advance(dt);
    _frame.value++;
    _samples++;
    final span = (elapsed - _sampleStart).inMicroseconds;
    if (span >= 1000000) {
      c._fps.value = (_samples * 1e6 / span).round();
      _sampleStart = elapsed;
      _samples = 0;
    }
  }

  void _handlePanUpdate(DragUpdateDetails details) {
    const sensitivity = 0.0085;
    widget.controller.orbitBy(
      details.delta.dx * sensitivity,
      -details.delta.dy * sensitivity,
    );
  }

  void _handlePanEnd(DragEndDetails details) {
    const sensitivity = 0.0042;
    final v = details.velocity.pixelsPerSecond;
    widget.controller.flingOrbit(v.dx * sensitivity, -v.dy * sensitivity);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _frame.dispose();
    _mesh.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget content = RepaintBoundary(
      child: ColoredBox(
        color: widget.backgroundColor,
        child: CustomPaint(
          painter: _CloudPainter(
            widget.controller._system,
            _mesh,
            _frame,
            widget.radiusScale,
          ),
          willChange: true,
          child: const SizedBox.expand(),
        ),
      ),
    );
    if (widget.interactive || widget.onTap != null) {
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onPanUpdate: widget.interactive ? _handlePanUpdate : null,
        onPanEnd: widget.interactive ? _handlePanEnd : null,
        child: content,
      );
    }
    return content;
  }
}

class _CloudPainter extends CustomPainter {
  _CloudPainter(
    this.system,
    this.mesh,
    ValueNotifier<int> frame,
    this.radiusScale,
  ) : super(repaint: frame);
  final ParticleSystem system;
  final _PointMesh mesh;
  final double radiusScale;

  @override
  void paint(Canvas canvas, Size size) {
    if (system.finished || size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(size.width / 2, size.height / 2);
    mesh.draw(canvas, system, size.shortestSide * radiusScale);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CloudPainter oldDelegate) =>
      oldDelegate.system != system || oldDelegate.radiusScale != radiusScale;
}

/// Each particle is a pair of triangles with local coordinates in [-1, 1].
/// Two additive batches crossfade between a razor-sharp star pinpoint and a
/// creamy optical bokeh disc. A subtle volumetric radial aura sits underneath.
class _PointMesh {
  final _sharp = ui.Gradient.radial(
    Offset.zero,
    1,
    const [
      Color(0xffffffff),
      Color(0xfeffffff),
      Color(0xb8ffffff),
      Color(0x32ffffff),
      Color(0x0cffffff),
      Color(0x00ffffff),
    ],
    const [0, .14, .24, .40, .68, 1],
  );

  // Optical bokeh disc: soft luminous plateau with gentle lens-edge rolloff.
  final _bokeh = ui.Gradient.radial(
    Offset.zero,
    1,
    const [
      Color(0xd8ffffff),
      Color(0xb4ffffff),
      Color(0x88ffffff),
      Color(0x38ffffff),
      Color(0x00ffffff),
    ],
    const [0, .38, .66, .86, 1],
  );

  // Subtle deep watchOS volumetric aura behind the particle cloud.
  final _aura = ui.Gradient.radial(
    Offset.zero,
    1,
    const [
      Color(0x2864d2ff),
      Color(0x1c0a84ff),
      Color(0x0c1c4ed8),
      Color(0x00000000),
    ],
    const [0, .38, .72, 1],
  );

  final _paint = Paint()..blendMode = BlendMode.plus;
  final _auraPaint = Paint()..blendMode = BlendMode.plus;
  int _count = 0;
  late Float32List _xy, _uv;
  late Int32List _near, _far;
  late Uint16List _indices;

  void _allocate(int count) {
    _count = count;
    _xy = Float32List(count * 8);
    _uv = Float32List(count * 8);
    _near = Int32List(count * 4);
    _far = Int32List(count * 4);
    _indices = Uint16List(count * 6);
    for (var i = 0; i < count; i++) {
      _uv.setAll(i * 8, const [-1, -1, 1, -1, 1, 1, -1, 1]);
      final v = i * 4;
      _indices.setAll(i * 6, [v, v + 1, v + 2, v, v + 2, v + 3]);
    }
  }

  void draw(Canvas canvas, ParticleSystem system, double radius) {
    if (_count != system.count) _allocate(system.count);

    // Subtle breathing volumetric core glow behind the particle cloud.
    final glow = system.coreGlow;
    if (glow > 0.01) {
      final auraRadius = radius * (1.28 - .28 * system.focusProgress);
      final auraAlpha = (glow * .85).clamp(0.0, 1.0);
      canvas.save();
      canvas.scale(auraRadius);
      _auraPaint
        ..shader = _aura
        ..color = Color.fromARGB((auraAlpha * 255).round(), 255, 255, 255);
      canvas.drawCircle(Offset.zero, 1, _auraPaint);
      canvas.restore();
    }

    // Ultra-fine base micro-star size so dense swirling ribbons merge smoothly.
    final baseSize = math.max(1.9, radius * .0145);
    for (var i = 0; i < _count; ++i) {
      final x = radius * system.x[i];
      final y = radius * system.y[i];
      final blur = system.blur[i];
      final r = baseSize * system.sizeScale[i];
      final p = 8 * i;
      _xy[p] = _xy[p + 6] = x - r;
      _xy[p + 1] = _xy[p + 3] = y - r;
      _xy[p + 2] = _xy[p + 4] = x + r;
      _xy[p + 5] = _xy[p + 7] = y + r;

      final alpha = (255 * system.alpha[i]).round();
      final soft = (alpha * blur).round();
      final rgb = system.rgb[i];
      final a = ((alpha - soft) << 24) | rgb;
      final b = (soft << 24) | rgb;
      final j = i * 4;
      _near[j] = _near[j + 1] = _near[j + 2] = _near[j + 3] = a;
      _far[j] = _far[j + 1] = _far[j + 2] = _far[j + 3] = b;
    }

    _drawBatch(canvas, _sharp, _near);
    if (system.depthStrength > 0) _drawBatch(canvas, _bokeh, _far);
  }

  void _drawBatch(Canvas canvas, ui.Gradient profile, Int32List colors) {
    final vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      _xy,
      textureCoordinates: _uv,
      colors: colors,
      indices: _indices,
    );
    canvas.drawVertices(vertices, BlendMode.modulate, _paint..shader = profile);
    vertices.dispose();
  }

  void dispose() {
    _sharp.dispose();
    _bokeh.dispose();
    _aura.dispose();
  }
}
