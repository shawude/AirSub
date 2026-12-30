import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'src/particles/benchmark.dart';
import 'src/particles/particle_cloud.dart';
import 'src/ui/qr_showcase.dart';

void main(List<String> args) =>
    runApp(ParticleLab(benchmark: args.contains('--benchmark')));

class ParticleLab extends StatelessWidget {
  const ParticleLab({super.key, this.benchmark = false});
  final bool benchmark;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'Particle Lab',
    theme: ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: Colors.black,
      fontFamilyFallback: const [
        'Microsoft YaHei UI',
        'PingFang SC',
        'Noto Sans CJK SC',
      ],
      colorScheme: const ColorScheme.dark(
        primary: Color(0xff71baff),
        onPrimary: Colors.black,
        surface: Color(0xff1c1c1e),
        onSurface: Colors.white,
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 4,
        thumbColor: Colors.white,
        activeTrackColor: const Color(0xff389cff),
        inactiveTrackColor: const Color(0xff404044),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
        tickMarkShape: SliderTickMarkShape.noTickMark,
      ),
    ),
    home: _Lab(benchmark),
  );
}

class _Lab extends StatefulWidget {
  const _Lab(this.benchmark);
  final bool benchmark;
  @override
  State<_Lab> createState() => _LabState();
}

class _LabState extends State<_Lab> {
  final cloud = ParticleCloudController();
  bool _hidden = false;
  bool _showQr = false;
  bool? _reduced;

  @override
  void initState() {
    super.initState();
    if (widget.benchmark) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(runParticleBenchmark(cloud));
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduced != reduced && !widget.benchmark) {
      _reduced = reduced;
      if (reduced) cloud.setPaused(true);
    }
  }

  void _select(PairingState state) {
    cloud.setState(state);
    cloud.setPaused(false);
  }

  void _togglePanel() => setState(() => _hidden = !_hidden);

  void _togglePlay() {
    if (cloud.finished) {
      _select(PairingState.success);
    } else {
      cloud.setPaused(!cloud.paused);
    }
  }

  @override
  void dispose() {
    cloud.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.digit1): () =>
              _select(PairingState.idle),
          const SingleActivator(LogicalKeyboardKey.digit2): () =>
              _select(PairingState.converging),
          const SingleActivator(LogicalKeyboardKey.digit3): () =>
              _select(PairingState.success),
          const SingleActivator(LogicalKeyboardKey.keyH): _togglePanel,
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (_hidden) _togglePanel();
          },
          const SingleActivator(LogicalKeyboardKey.keyP): _togglePlay,
        },
        child: Focus(
          autofocus: true,
          child: Column(
            children: [
              if (!_hidden)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xff1c1d22),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: const Color(0xff2c2e38)),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(3),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _modeButton(
                                label: '3D 粒子星云',
                                active: !_showQr,
                                onTap: () => setState(() => _showQr = false),
                              ),
                              _modeButton(
                                label: '配对二维码方案',
                                active: _showQr,
                                onTap: () => setState(() => _showQr = true),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: _showQr
                    ? const PairingQrShowcase()
                    : LayoutBuilder(
                        builder: (context, bounds) {
                          final wide =
                              bounds.maxWidth >= 800 ||
                              (bounds.maxWidth >= 630 &&
                                  bounds.maxHeight < 550);
                          return Flex(
                            direction: wide ? Axis.horizontal : Axis.vertical,
                            children: [
                              Expanded(
                                child: Semantics(
                                  label: _hidden ? '显示调试面板' : '三维配对粒子球',
                                  button: _hidden,
                                  child: PairingParticleCloud(
                                    controller: cloud,
                                    onTap: _hidden ? _togglePanel : null,
                                  ),
                                ),
                              ),
                              if (!_hidden)
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxHeight: wide
                                        ? bounds.maxHeight
                                        : bounds.maxHeight * .52,
                                    maxWidth: wide ? 356 : 520,
                                  ),
                                  child: Padding(
                                    padding: wide
                                        ? const EdgeInsets.fromLTRB(
                                            0,
                                            16,
                                            28,
                                            16,
                                          )
                                        : const EdgeInsets.fromLTRB(
                                            12,
                                            0,
                                            12,
                                            12,
                                          ),
                                    child: Material(
                                      color: const Color(0xff171719),
                                      borderRadius: BorderRadius.circular(24),
                                      clipBehavior: Clip.antiAlias,
                                      child: SingleChildScrollView(
                                        padding: const EdgeInsets.fromLTRB(
                                          20,
                                          12,
                                          20,
                                          14,
                                        ),
                                        child: ListenableBuilder(
                                          listenable: cloud,
                                          builder: (context, _) =>
                                              _panel(context),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _modeButton({
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) => TextButton(
    onPressed: onTap,
    style: TextButton.styleFrom(
      foregroundColor: active ? Colors.white : const Color(0xff9a9ca6),
      backgroundColor: active ? const Color(0xff383b48) : null,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      minimumSize: const Size(0, 34),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    child: Text(label, style: const TextStyle(fontSize: 13.5)),
  );

  Widget _panel(BuildContext context) {
    final current = cloud.state;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '粒子调试',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
              ),
            ),
            IconButton(
              tooltip: '恢复默认值',
              onPressed: () {
                cloud.configure(
                  count: 3200,
                  rotationSpeed: .26,
                  depthStrength: 1,
                );
                cloud.resetOrbit();
                _select(PairingState.idle);
              },
              icon: const Icon(Icons.restart_alt_rounded, size: 21),
            ),
            IconButton(
              tooltip: '隐藏面板 · H，点击画面恢复',
              onPressed: _togglePanel,
              icon: const Icon(Icons.fullscreen_rounded),
            ),
          ],
        ),
        const SizedBox(height: 12),
        DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xff29292e),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Padding(
            padding: const EdgeInsets.all(3),
            child: Row(
              children: [
                for (final state in PairingState.values)
                  Expanded(
                    flex: switch (state) {
                      PairingState.idle => 24,
                      PairingState.converging => 43,
                      PairingState.success => 33,
                    },
                    child: Semantics(
                      selected: state == current,
                      child: TextButton(
                        key: ValueKey(state.name),
                        onPressed: () => _select(state),
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white,
                          backgroundColor: current == state
                              ? const Color(0xff55555e)
                              : null,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          minimumSize: const Size(0, 40),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            state.name,
                            style: const TextStyle(fontSize: 14),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 21),
        _setting(
          '粒子数量',
          '${cloud.count}',
          cloud.count.toDouble(),
          200,
          6000,
          58,
          (n) => cloud.configure(count: n.round()),
        ),
        _setting(
          '旋转速度',
          '${cloud.rotationSpeed.toStringAsFixed(2)} rad/s',
          cloud.rotationSpeed,
          0,
          1.2,
          120,
          (n) => cloud.configure(rotationSpeed: n),
        ),
        _setting(
          '景深强度',
          '${(cloud.depthStrength * 100).round()}%',
          cloud.depthStrength,
          0,
          1,
          100,
          (n) => cloud.configure(depthStrength: n),
        ),
        const Divider(color: Color(0xff343437), height: 16),
        Row(
          children: [
            IconButton(
              tooltip: cloud.finished
                  ? '重播成功动画'
                  : cloud.paused
                  ? '继续 · P'
                  : '暂停 · P',
              onPressed: _togglePlay,
              icon: Icon(
                cloud.finished
                    ? Icons.replay_rounded
                    : cloud.paused
                    ? Icons.play_arrow_rounded
                    : Icons.pause_rounded,
              ),
            ),
            Expanded(
              child: Text(
                cloud.finished
                    ? '已消散'
                    : cloud.paused
                    ? '已暂停'
                    : switch (current) {
                        PairingState.idle => '待机扫描',
                        PairingState.converging => '配对对齐',
                        PairingState.success => '配对成功',
                      },
              ),
            ),
            if (!cloud.finished && !cloud.paused)
              ValueListenableBuilder(
                valueListenable: cloud.framesPerSecond,
                builder: (context, n, _) =>
                    Text(n == 0 ? '— FPS' : '$n FPS', style: _number),
              ),
          ],
        ),
        const SizedBox(height: 6),
        const Text(
          '拖拽画面可旋转 3D 视角 · 1/2/3 切换状态 · P 暂停 · H 隐藏',
          style: TextStyle(color: Color(0xff8e8e93), fontSize: 12),
        ),
      ],
    );
  }

  static const _number = TextStyle(
    color: Color(0xffb9bbc4),
    fontSize: 13,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  Widget _setting(
    String label,
    String formatted,
    double value,
    double min,
    double max,
    int divisions,
    ValueChanged<double> onChanged,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(label, style: const TextStyle(fontSize: 14)),
          Text(formatted, style: _number),
        ],
      ),
      Semantics(
        label: label,
        child: Slider(
          key: ValueKey(label),
          min: min,
          max: max,
          divisions: divisions,
          value: value,
          semanticFormatterCallback: (_) => formatted,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 18),
          onChanged: onChanged,
        ),
      ),
      const SizedBox(height: 4),
    ],
  );
}
