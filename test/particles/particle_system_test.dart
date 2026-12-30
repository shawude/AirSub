import 'dart:math' as math;

import 'package:airsub/src/particles/particle_system.dart';
import 'package:flutter_test/flutter_test.dart';

double radius(ParticleSystem p, int i) {
  final x = p.x[i] / p.scale[i];
  final y = p.y[i] / p.scale[i];
  return math.sqrt(x * x + y * y + p.z[i] * p.z[i]);
}

void main() {
  test('三层流光丝带星云分布、默认粒子总数与 watchOS 蓝白冷光色系有效', () {
    final p = ParticleSystem();
    expect(p.count, 3200);
    expect(p.state, PairingState.idle);
    expect(p.coreCount + p.swirlCount + p.haloCount, 3200);

    for (var i = 0; i < p.swirlCount; i++) {
      expect(radius(p, i), inInclusiveRange(.67, 1.07));
    }
    for (var i = p.swirlCount; i < p.swirlCount + p.coreCount; i++) {
      expect(radius(p, i), inInclusiveRange(.55, .83));
    }
    for (var i = p.swirlCount + p.coreCount; i < p.count; i++) {
      expect(radius(p, i), inInclusiveRange(1.02, 1.26));
    }

    // All particles belong to the cold white/cyan/blue/indigo palette (blue >= red).
    for (final c in p.rgb) {
      final r = (c >> 16) & 0xff;
      final b = c & 0xff;
      expect(b, greaterThanOrEqualTo(r));
    }
  });

  test('焦平面光学景深：焦面锐亮、远景虚化扩散、关闭景深不影响透视', () {
    final p = ParticleSystem()..update(2);
    var sawFocalSharp = false;
    var sawFarBokeh = false;
    for (var i = 0; i < p.count; i++) {
      final z = p.z[i];
      expect(
        p.scale[i],
        closeTo(ParticleSystem.fov / (ParticleSystem.fov + z), 1e-12),
      );
      if ((z - ParticleSystem.focalPlane).abs() < .14) {
        sawFocalSharp = true;
        expect(p.blur[i], lessThan(.08));
        expect(p.alpha[i], greaterThan(.40));
      } else if (z > .75) {
        sawFarBokeh = true;
        expect(p.scale[i], lessThan(1));
        expect(p.blur[i], greaterThan(.65));
        expect(p.alpha[i], lessThan(.55));
      }
    }
    expect(sawFocalSharp, isTrue);
    expect(sawFarBokeh, isTrue);

    final scale = p.scale.toList();
    p.depthStrength = 0;
    expect(p.blur, everyElement(0));
    expect(p.scale, orderedEquals(scale));
  });

  test('关闭旋转仍有非刚体漩涡流动，帧率无关，更新复用全部缓冲数组', () {
    final a = ParticleSystem(rotationSpeed: 0);
    final buffers = [
      a.x,
      a.y,
      a.z,
      a.alpha,
      a.scale,
      a.blur,
      a.sizeScale,
      a.rgb,
    ];
    final original = a.x.toList();
    for (var i = 0; i < 60; i++) {
      a.update(1 / 60);
    }
    final b = ParticleSystem(rotationSpeed: 0)..update(1);
    for (var i = 0; i < a.count; i += 23) {
      expect(a.x[i], closeTo(b.x[i], 1e-11));
      expect(a.y[i], closeTo(b.y[i], 1e-11));
      expect(a.z[i], closeTo(b.z[i], 1e-11));
    }
    expect(a.x, isNot(orderedEquals(original)));
    final after = [a.x, a.y, a.z, a.alpha, a.scale, a.blur, a.sizeScale, a.rgb];
    for (var i = 0; i < buffers.length; i++) {
      expect(after[i], same(buffers[i]));
    }
  });

  test('交互拖拽与惯性衰减正常更新 3D 视角，并可复位', () {
    final p = ParticleSystem(rotationSpeed: 0);
    final beforeX = p.x.toList();
    p.orbitBy(.5, .3);
    expect(p.yaw, closeTo(.5, 1e-12));
    expect(p.pitch, closeTo(.3, 1e-12));
    expect(p.x, isNot(orderedEquals(beforeX)));

    // Pitch clamps within safe vertical bounds.
    p.orbitBy(0, 5.0);
    expect(p.pitch, lessThanOrEqualTo(1.15));

    // Inertial fling advances yaw and decays cleanly.
    final yawStart = p.yaw;
    p.flingOrbit(2.0, 0);
    p.update(.1);
    expect(p.yaw, isNot(closeTo(yawStart, 1e-4)));

    p.resetOrbit();
    expect(p.yaw, 0);
    expect(p.pitch, 0);
  });

  test('对齐收拢增亮，成功时沿冻结三维方向坍缩、爆发、消隐与重播', () {
    final p = ParticleSystem();
    final initialBrightness = p.alpha.reduce((a, b) => a + b);
    final initialGlow = p.coreGlow;
    p.setState(PairingState.converging);
    p.update(ParticleSystem.transitionDuration);
    expect(p.alpha.reduce((a, b) => a + b), greaterThan(initialBrightness));
    expect(p.coreGlow, greaterThan(initialGlow));
    for (var i = 0; i < p.count; i++) {
      expect(radius(p, i), inInclusiveRange(.38, .76));
    }

    final oldX = p.x.toList(), oldY = p.y.toList();
    p.setState(PairingState.success);
    p.update(ParticleSystem.collapseDuration);
    for (final axis in [p.x, p.y, p.z]) {
      expect(axis, everyElement(0));
    }
    p.update(ParticleSystem.burstDuration / 2);
    for (var i = 0; i < p.count; i += 17) {
      expect(radius(p, i), greaterThan(.8));
      expect(p.x[i] * oldY[i] - p.y[i] * oldX[i], closeTo(0, 1e-11));
    }
    expect(p.finished, isFalse);
    p.update(ParticleSystem.burstDuration);
    expect(p.finished, isTrue);
    expect(p.alpha, everyElement(0));

    p.setState(PairingState.idle);
    p.setState(PairingState.success);
    expect(p.alpha, everyElement(greaterThan(0)));
    p.update(2);
    p.setState(PairingState.success);
    expect(p.finished, isFalse);
    expect(p.alpha, everyElement(greaterThan(0)));

    p.update(.35);
    final midBurst = p.x.toList();
    p.setState(PairingState.idle);
    p.update(0);
    expect(p.x, orderedEquals(midBurst));
    p.update(1);
    expect(radius(p, 0), inInclusiveRange(.55, 1.15));
  });

  test('动态调整粒子数量（最高 6000），连续切换时投影与透明度有效', () {
    final p = ParticleSystem();
    for (final n in [200, 6000, 1237]) {
      p.count = n;
      expect(p.x, hasLength(n));
      expect(p.sizeScale, hasLength(n));
      expect(p.rgb, hasLength(n));
      for (final state in PairingState.values) {
        p.setState(state);
        p.update(.4);
        expect(p.scale, everyElement(inInclusiveRange(.4, 8)));
        expect(p.alpha, everyElement(inInclusiveRange(0, 1)));
      }
    }
    expect(() => p.count = 0, throwsRangeError);
    expect(() => p.count = 6001, throwsRangeError);
    expect(() => p.update(double.nan), throwsArgumentError);
  });
}
