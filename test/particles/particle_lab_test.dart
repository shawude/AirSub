import 'package:airsub/particle_lab.dart';
import 'package:airsub/src/particles/particle_cloud.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<ParticleCloudController> open(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1120, 760);
    addTearDown(t.view.reset);
    await t.pumpWidget(const ParticleLab());
    await t.pump();
    return t
        .widget<PairingParticleCloud>(find.byType(PairingParticleCloud))
        .controller;
  }

  testWidgets('实时参数、拖拽旋转视角、三种状态、消散后重放、暂停和恢复默认值', (t) async {
    final c = await open(t);
    expect(c.count, 3200);
    expect(c.state, PairingState.idle);

    // Dragging the particle canvas orbits the 3D view.
    await t.drag(find.byType(PairingParticleCloud), const Offset(80, -40));
    await t.pump(const Duration(milliseconds: 40));
    expect(c.yaw, isNot(0));
    expect(c.pitch, isNot(0));

    for (final label in ['粒子数量', '旋转速度', '景深强度']) {
      await t.tap(find.byKey(ValueKey(label)));
      await t.pump(const Duration(milliseconds: 40));
    }
    expect(c.count, closeTo(3100, 200));
    expect(c.rotationSpeed, closeTo(.60, .02));
    expect(c.depthStrength, closeTo(.50, .02));

    await t.tap(find.text('converging'));
    await t.pump(const Duration(milliseconds: 800));
    expect(c.state, PairingState.converging);

    await t.tap(find.text('success'));
    await t.pump(const Duration(milliseconds: 160));
    await t.sendKeyEvent(LogicalKeyboardKey.keyP);
    await t.pump(const Duration(seconds: 3));
    expect(c.paused, isTrue);
    expect(c.finished, isFalse);

    await t.tap(find.byTooltip('继续 · P'));
    await t.pump();
    await t.pump(const Duration(seconds: 2));
    expect(c.finished, isTrue);
    expect(find.text('已消散'), findsOneWidget);

    await t.tap(find.byTooltip('重播成功动画'));
    await t.pump();
    expect(c.finished, isFalse);
    expect(c.state, PairingState.success);

    await t.tap(find.byTooltip('恢复默认值'));
    await t.pump();
    expect(
      (c.count, c.rotationSpeed, c.depthStrength, c.state, c.yaw, c.pitch),
      (3200, .26, 1.0, PairingState.idle, 0.0, 0.0),
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('可切换至 4 款配对二维码设计方案展示页', (t) async {
    await open(t);
    await t.tap(find.text('配对二维码方案'));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('AirSub 配对二维码视觉方案对比'), findsOneWidget);
    expect(find.text('方案二 · Watch 星云光环融合'), findsOneWidget);
    await t.tap(find.text('3D 粒子星云'));
    await t.pump();
    expect(find.byType(PairingParticleCloud), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('隐藏面板后可沿用快捷键或点击恢复，窗口收窄不会溢出', (t) async {
    final c = await open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.keyH);
    await t.pump();
    expect(find.text('粒子调试'), findsNothing);
    for (final (key, state) in [
      (LogicalKeyboardKey.digit2, PairingState.converging),
      (LogicalKeyboardKey.digit3, PairingState.success),
      (LogicalKeyboardKey.digit1, PairingState.idle),
    ]) {
      await t.sendKeyEvent(key);
      await t.pump();
      expect(c.state, state);
    }
    await t.tap(find.byType(PairingParticleCloud));
    await t.pump();
    expect(find.text('粒子调试'), findsOneWidget);
    for (final size in const [
      Size(320, 568),
      Size(684, 350),
      Size(1100, 650),
    ]) {
      t.view.physicalSize = size;
      await t.pump();
      expect(find.text('success').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    }
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('系统减少动态效果时静止启动，用户可以主动播放', (t) async {
    t.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      t.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    final c = await open(t);
    expect(c.paused, isTrue);
    await t.tap(find.text('idle'));
    await t.pump();
    expect(c.paused, isFalse);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
