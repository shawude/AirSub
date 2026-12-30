import 'dart:math' as math;
import 'dart:typed_data';

enum PairingState { idle, converging, success }

/// Camera-space 3D pairing particle cloud modeled after Apple Watch's silky,
/// filament-rich volumetric optical nebula. Time is in seconds and distances
/// are in units of the nominal sphere radius. No Flutter dependency.
class ParticleSystem {
  ParticleSystem({
    int count = 3200,
    double rotationSpeed = .26,
    double depthStrength = 1,
  }) {
    this.rotationSpeed = rotationSpeed;
    this.depthStrength = depthStrength;
    this.count = count;
  }

  static const fov = 3.35;
  static const focalPlane = -.42;
  static const transitionDuration = .72;
  static const collapseDuration = .22;
  static const burstDuration = 1.20;
  static const _goldenAngle = 2.399963229728653;
  static const _maxPitch = 1.15;

  // Cohesive Apple Watch luminous cold-nebula palette: starlight white,
  // ice cyan, watchOS azure, electric cobalt, and deep sapphire mist.
  static const _ribbonPalette = [
    0xffffff,
    0xffffff,
    0xeef8ff,
    0xc9ecff,
    0x70d7ff,
    0x5ac8fa,
    0x38a3ff,
  ];
  static const _corePalette = [
    0xffffff,
    0xf2faff,
    0xd6f2ff,
    0x64d2ff,
    0x2b95ff,
  ];
  static const _haloPalette = [
    0x70d7ff,
    0x389bff,
    0x0a84ff,
    0x3b6dff,
    0x5e5ce6,
  ];

  /// Read-only to consumers. Buffers are reused until [count] changes.
  /// [x] and [y] include perspective. [z] is unprojected camera depth.
  late Float64List x, y, z, scale, alpha, blur, sizeScale;
  late Uint32List rgb;

  late Float64List _baseX, _baseY, _baseZ, _baseRadius, _baseSize;
  late Float64List _phase, _swirlRate, _speed, _ribbonPhase;
  late Float64List _dirX, _dirY, _dirZ;
  late Uint8List _layer;

  int _count = 0;
  int _ribbonCount = 0;
  int _coreCount = 0;
  double _rotationSpeed = 0;
  double _depthStrength = 1;
  double _angle = 0, _time = 0, _elapsed = 0;
  double _userYaw = 0, _userPitch = 0;
  double _velYaw = 0, _velPitch = 0;
  PairingState _state = PairingState.idle;

  double _focus = 0, _size = 1, _travel = 0, _opacity = 1, _flash = 0;
  var _from = (focus: 0.0, size: 1.0, travel: 0.0, opacity: 1.0, flash: 0.0);

  PairingState get state => _state;
  bool get finished =>
      _state == PairingState.success &&
      _elapsed >= collapseDuration + burstDuration;
  int get count => _count;
  int get coreCount => _coreCount;
  int get swirlCount => _ribbonCount;
  int get haloCount => _count - _ribbonCount - _coreCount;
  double get rotationSpeed => _rotationSpeed;
  double get depthStrength => _depthStrength;
  double get yaw => _userYaw;
  double get pitch => _userPitch;
  double get focusProgress => _focus;

  /// Luminous core aura intensity (0..~1.8) for subtle volumetric underglow.
  double get coreGlow =>
      ((.38 + .56 * _focus + .95 * _flash) * _opacity).clamp(0.0, 1.8);

  set rotationSpeed(double value) {
    if (!value.isFinite || value < 0 || value > 1.2) {
      throw RangeError.value(value, 'rotationSpeed', 'Expected 0 to 1.2 rad/s');
    }
    _rotationSpeed = value;
  }

  set depthStrength(double value) {
    if (!value.isFinite || value < 0 || value > 1) {
      throw RangeError.value(value, 'depthStrength', 'Expected 0 to 1');
    }
    _depthStrength = value;
    if (_count != 0) _project();
  }

  static double _gauss(math.Random r) {
    final u1 = math.max(1e-7, r.nextDouble());
    final u2 = r.nextDouble();
    return math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2);
  }

  set count(int value) {
    RangeError.checkValueInInterval(value, 200, 6000, 'count');
    if (_count == value) return;
    _count = value;
    // 62% silky intertwined swirling ribbons, 24% dense core mist, 14% outer halo.
    _ribbonCount = (value * .62).round();
    _coreCount = (value * .24).round();
    final haloTotal = value - _ribbonCount - _coreCount;

    x = Float64List(value);
    y = Float64List(value);
    z = Float64List(value);
    scale = Float64List(value);
    alpha = Float64List(value);
    blur = Float64List(value);
    sizeScale = Float64List(value);
    rgb = Uint32List(value);

    _baseX = Float64List(value);
    _baseY = Float64List(value);
    _baseZ = Float64List(value);
    _baseRadius = Float64List(value);
    _baseSize = Float64List(value);
    _phase = Float64List(value);
    _swirlRate = Float64List(value);
    _speed = Float64List(value);
    _ribbonPhase = Float64List(value);
    _dirX = Float64List(value);
    _dirY = Float64List(value);
    _dirZ = Float64List(value);
    _layer = Uint8List(value);

    final random = math.Random(42);
    const streams = 7;

    for (var i = 0; i < value; i++) {
      if (i < _ribbonCount) {
        // Intertwined 3D loxodrome / spiral ribbons wrapping the sphere.
        _layer[i] = 1;
        final stream = i % streams;
        final t =
            (i ~/ streams + random.nextDouble()) /
            math.max(1, _ribbonCount / streams);
        // Smooth latitude sweep concentrated slightly more around mid-latitudes.
        final lat = (t * 2 - 1) * 1.44;
        final cosLat = math.cos(lat);
        final sinLat = math.sin(lat);

        // Spiral longitude with tight Gaussian ribbon cross-section so dots
        // merge visually into silky luminous streams.
        final streamOffset = (2 * math.pi * stream) / streams;
        final spiralAzimuth =
            streamOffset + lat * 2.35 + .42 * math.sin(lat * 2.6 + stream);
        final spreadAz = _gauss(random) * .16;
        final spreadLat = _gauss(random) * .055;

        final y0 = (sinLat + spreadLat).clamp(-.995, .995);
        final ring = math.sqrt(math.max(0.0, 1 - y0 * y0));
        final az = spiralAzimuth + spreadAz;

        // Tilt each stream slightly so the ribbons weave in 3D space.
        final tilt = .34 * math.sin(stream * 1.7);
        final ct = math.cos(tilt), st = math.sin(tilt);
        final rx = ring * math.cos(az);
        final ry = y0;
        final rz = ring * math.sin(az);
        _baseX[i] = rx;
        _baseY[i] = ct * ry - st * rz;
        _baseZ[i] = st * ry + ct * rz;

        final radialJitter = (_gauss(random) * .055).clamp(-.14, .14);
        _baseRadius[i] = (.86 + .12 * cosLat + radialJitter).clamp(.68, 1.06);
        _baseSize[i] = .58 + .52 * random.nextDouble();
        _swirlRate[i] = .92 + .46 * (stream / streams);
        _ribbonPhase[i] = stream * .9 + t * 6.28;
        rgb[i] = _ribbonPalette[random.nextInt(_ribbonPalette.length)];
      } else if (i < _ribbonCount + _coreCount) {
        // Dense luminous inner core mist.
        _layer[i] = 0;
        final j = i - _ribbonCount;
        final h = 1 - 2 * (j + .5) / math.max(1, _coreCount);
        final ring = math.sqrt(math.max(0.0, 1 - h * h));
        final az = _goldenAngle * j;
        _baseX[i] = ring * math.cos(az);
        _baseY[i] = h;
        _baseZ[i] = ring * math.sin(az);
        _baseRadius[i] = .56 + .26 * math.pow(random.nextDouble(), .8);
        _baseSize[i] = .54 + .46 * random.nextDouble();
        _swirlRate[i] = 1.25 + .35 * random.nextDouble();
        _ribbonPhase[i] = random.nextDouble() * 2 * math.pi;
        rgb[i] = _corePalette[random.nextInt(_corePalette.length)];
      } else {
        // Delicate outer atmospheric bokeh mist.
        _layer[i] = 2;
        final j = i - _ribbonCount - _coreCount;
        final h = 1 - 2 * (j + .5) / math.max(1, haloTotal);
        final ring = math.sqrt(math.max(0.0, 1 - h * h));
        final az = _goldenAngle * j + math.pi / 2;
        _baseX[i] = ring * math.cos(az);
        _baseY[i] = h;
        _baseZ[i] = ring * math.sin(az);
        _baseRadius[i] = 1.03 + .22 * math.pow(random.nextDouble(), .9);
        _baseSize[i] = .80 + .72 * random.nextDouble();
        _swirlRate[i] = .55 + .30 * random.nextDouble();
        _ribbonPhase[i] = random.nextDouble() * 2 * math.pi;
        rgb[i] = _haloPalette[random.nextInt(_haloPalette.length)];
      }

      _phase[i] = random.nextDouble() * 2 * math.pi;
      _speed[i] = 1.30 + 1.45 * random.nextDouble();
    }

    _flow();
    _project();
  }

  /// Interactively rotate the 3D camera orbit (radians) during user drag.
  void orbitBy(double deltaYaw, double deltaPitch) {
    if (!deltaYaw.isFinite || !deltaPitch.isFinite) return;
    _userYaw = (_userYaw + deltaYaw) % (2 * math.pi);
    _userPitch = (_userPitch + deltaPitch).clamp(-_maxPitch, _maxPitch);
    _velYaw = 0;
    _velPitch = 0;
    if (_state != PairingState.success) {
      _flow();
      _project();
    }
  }

  /// Impart inertial angular velocity (rad/s) when a drag gesture ends.
  void flingOrbit(double velocityYaw, double velocityPitch) {
    if (!velocityYaw.isFinite || !velocityPitch.isFinite) return;
    _velYaw = velocityYaw.clamp(-6.0, 6.0);
    _velPitch = velocityPitch.clamp(-4.5, 4.5);
  }

  /// Reset user camera orbit back to default framing.
  void resetOrbit() {
    _userYaw = 0;
    _userPitch = 0;
    _velYaw = 0;
    _velPitch = 0;
    if (_state != PairingState.success && _count != 0) {
      _flow();
      _project();
    }
  }

  /// Enter a phase. Selecting success again replays the entire effect.
  void setState(PairingState next) {
    if (_state == next && next != PairingState.success) return;
    if (next == PairingState.success && (_state == next || _opacity == 0)) {
      _size = _opacity = 1;
      _travel = _flash = 0;
    }
    _from = (
      focus: _focus,
      size: _size,
      travel: _travel,
      opacity: _opacity,
      flash: _flash,
    );
    _state = next;
    _elapsed = 0;
    _project();
  }

  /// Advance by real elapsed time, independently of monitor refresh rate.
  void update(double dtSeconds) {
    if (!dtSeconds.isFinite || dtSeconds < 0) {
      throw ArgumentError.value(dtSeconds, 'dtSeconds');
    }
    if (finished) return;
    _elapsed += dtSeconds;

    if (dtSeconds > 0 && (_velYaw != 0 || _velPitch != 0)) {
      final decay = math.exp(-4.6 * dtSeconds);
      _userYaw = (_userYaw + _velYaw * dtSeconds) % (2 * math.pi);
      _userPitch = (_userPitch + _velPitch * dtSeconds).clamp(
        -_maxPitch,
        _maxPitch,
      );
      _velYaw *= decay;
      _velPitch *= decay;
      if (_velYaw.abs() < 1e-4) _velYaw = 0;
      if (_velPitch.abs() < 1e-4) _velPitch = 0;
    }

    if (_state == PairingState.success) {
      final collapse = (_elapsed / collapseDuration).clamp(0.0, 1.0);
      final burst = ((_elapsed - collapseDuration) / burstDuration).clamp(
        0.0,
        1.0,
      );
      final remaining = 1 - collapse * collapse;
      final invBurst = 1 - burst;
      final easedBurst = 1 - invBurst * invBurst * invBurst;
      _size = _from.size * remaining;
      _travel = _from.travel * remaining + easedBurst * 1.35;
      _opacity = _from.opacity * (1 - _smooth(burst));
      _flash = (_from.flash * remaining + (1 - remaining)) * (1 - burst);
    } else {
      final t = _smooth((_elapsed / transitionDuration).clamp(0.0, 1.0));
      final target = _state == PairingState.converging ? 1.0 : 0.0;
      _focus = _from.focus + (target - _from.focus) * t;
      _size = _from.size + (1 - _from.size) * t;
      _travel = _from.travel * (1 - t);
      _opacity = _from.opacity + (1 - _from.opacity) * t;
      _flash = _from.flash * (1 - t);

      final spinBoost = 1 + 1.05 * _focus;
      _angle =
          (_angle + dtSeconds * _rotationSpeed * spinBoost) % (2 * math.pi);
      _time += dtSeconds;
      _flow();
    }
    _project();
  }

  static double _smooth(double t) => t * t * (3 - 2 * t);

  void _flow() {
    final yaw = _angle + _userYaw;
    final pitch = _userPitch + .15 * math.sin(_time * .40) * (1 - .45 * _focus);
    final roll = .09 * math.cos(_time * .29) * (1 - .5 * _focus);

    final cy = math.cos(yaw), sy = math.sin(yaw);
    final cx = math.cos(pitch), sx = math.sin(pitch);
    final cz = math.cos(roll), sz = math.sin(roll);

    final ramp = _smooth((_time / .65).clamp(0.0, 1.0));
    final amplitude = ramp * (1 - .62 * _focus);
    final breathing =
        1 +
        (.028 * math.sin(_time * 1.45) + .010 * math.sin(_time * 2.75)) *
            amplitude;
    final tangentialWarp = .135 * amplitude;
    final radialWarp = .042 * amplitude;
    final drift = _time * (.28 + .20 * _focus);
    final twistPhase = _time * (.62 + .48 * _focus);

    for (var i = 0; i < _count; i++) {
      final bx = _baseX[i], by = _baseY[i], bz = _baseZ[i];

      // Flowing differential swirl along the ribbon streams.
      final twist =
          (.32 *
                  _swirlRate[i] *
                  math.sin(twistPhase + by * 2.5 + _ribbonPhase[i] * .22) +
              .18 * _swirlRate[i] * math.cos(twistPhase * .7 - by * 1.8)) *
          ramp;
      final ct = math.cos(twist), st = math.sin(twist);
      final ax = ct * bx + st * bz;
      final ay = by;
      final az = ct * bz - st * bx;

      final u = 1.45 * ax + drift;
      final v = 1.45 * ay - .71 * drift;
      final w = 1.45 * az + .53 * drift;
      final nx = _Simplex.sample(u, v, w);
      final ny = _Simplex.sample(w + 23.1, u, v);
      final nz = _Simplex.sample(v, w + 47.3, u);

      final radialDot = nx * ax + ny * ay + nz * az;
      final tx = nx - radialDot * ax;
      final ty = ny - radialDot * ay;
      final tz = nz - radialDot * az;

      final radialScale = breathing + radialWarp * radialDot;
      final dx = ax * radialScale + tangentialWarp * tx;
      final dy = ay * radialScale + tangentialWarp * ty;
      final dz = az * radialScale + tangentialWarp * tz;

      final x1 = cy * dx + sy * dz;
      final z1 = cy * dz - sy * dx;

      final y2 = cx * dy - sx * z1;
      final z2 = sx * dy + cx * z1;

      _dirX[i] = cz * x1 - sz * y2;
      _dirY[i] = sz * x1 + cz * y2;
      _dirZ[i] = z2;
    }
  }

  void _project() {
    final gain = .88 + .42 * _focus + .98 * _flash;
    final dofScale = _depthStrength * (1 - .14 * _focus);

    for (var i = 0; i < _count; i++) {
      final baseR = _baseRadius[i];
      final targetR = switch (_layer[i]) {
        0 => .44 + (baseR - .56) * .32,
        1 => .53 + (baseR - .68) * .30,
        _ => .62 + (baseR - 1.03) * .28,
      };
      final radius =
          (baseR + (targetR - baseR) * _focus) * _size + _travel * _speed[i];
      final depth = _dirZ[i] * radius;
      final denom = math.max(.45, fov + depth);
      final factor = fov / denom;

      x[i] = _dirX[i] * radius * factor;
      y[i] = _dirY[i] * radius * factor;
      z[i] = depth;
      scale[i] = factor;

      final double coc;
      if (depth >= focalPlane) {
        coc = _smooth(((depth - focalPlane) / 1.50).clamp(0.0, 1.0));
      } else {
        coc = .30 * _smooth(((focalPlane - depth) / .90).clamp(0.0, 1.0));
      }
      final defocus = (dofScale * coc).clamp(0.0, 1.0);
      blur[i] = defocus;

      // Subtle traveling light pulse along ribbons for silky shimmer.
      final pulse =
          .84 +
          .16 *
              math.sin(
                _time * (2.0 + _swirlRate[i]) +
                    _ribbonPhase[i] +
                    _phase[i] * .3,
              );
      final layerBoost = switch (_layer[i]) {
        0 => .86,
        1 => .94,
        _ => .72,
      };
      final energy = (1 - .76 * defocus) * gain * pulse * layerBoost;
      alpha[i] = energy.clamp(0.0, 1.0) * _opacity;
      sizeScale[i] = _baseSize[i] * factor * (1 + .95 * defocus);
    }
  }
}

/// 3D simplex gradient noise. The skewed cell is split into six tetrahedra;
/// only the four vertices of the containing tetrahedron contribute.
class _Simplex {
  static final _perm = _permutation();
  static Uint8List _permutation() {
    final order = Uint8List.fromList(List.generate(256, (i) => i));
    order.shuffle(math.Random(1307));
    return Uint8List(512)
      ..setAll(0, order)
      ..setAll(256, order);
  }

  static double _corner(int i, int j, int k, double x, double y, double z) {
    final weight = .6 - x * x - y * y - z * z;
    if (weight <= 0) return 0;
    final g = _perm[i + _perm[j + _perm[k]]] % 12;
    final a = g < 8 ? x : y;
    final b = g < 4 ? y : z;
    final dot = (g.isEven ? a : -a) + ((g & 2) == 0 ? b : -b);
    final w2 = weight * weight;
    return w2 * w2 * dot;
  }

  static double sample(double x, double y, double z) {
    final skew = (x + y + z) / 3;
    var i = (x + skew).floor(), j = (y + skew).floor(), k = (z + skew).floor();
    final unskew = (i + j + k) / 6;
    x += unskew - i;
    y += unskew - j;
    z += unskew - k;
    i &= 255;
    j &= 255;
    k &= 255;
    final xy = x >= y, xz = x >= z, yz = y >= z;
    final i1 = xy && xz ? 1 : 0, i2 = xy || xz ? 1 : 0;
    final j1 = !xy && yz ? 1 : 0, j2 = !xy && yz ? 1 : 0;
    final k1 = !xz && !yz ? 1 : 0, k2 = !xz || !yz ? 1 : 0;
    return 32 *
        (_corner(i, j, k, x, y, z) +
            _corner(
              i + i1,
              j + j1,
              k + k1,
              x - i1 + 1 / 6,
              y - j1 + 1 / 6,
              z - k1 + 1 / 6,
            ) +
            _corner(
              i + i2,
              j + j2,
              k + k2,
              x - i2 + 1 / 3,
              y - j2 + 1 / 3,
              z - k2 + 1 / 3,
            ) +
            _corner(i + 1, j + 1, k + 1, x - .5, y - .5, z - .5));
  }
}
