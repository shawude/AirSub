import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart' as qr;

import '../particles/particle_cloud.dart';

enum PairingQrStyle { liquidDot, nebulaHalo, liquidGlass, oledLuminous }

/// Interactive showcase comparing 4 scannable AirSub pairing QR code designs.
class PairingQrShowcase extends StatefulWidget {
  const PairingQrShowcase({
    super.key,
    this.data = 'airsub://pair?v=1&host=192.168.1.24&port=52840&code=849201',
  });

  final String data;

  @override
  State<PairingQrShowcase> createState() => _PairingQrShowcaseState();
}

class _PairingQrShowcaseState extends State<PairingQrShowcase>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 6),
  )..repeat();

  late final ParticleCloudController _haloCloud = ParticleCloudController(
    count: 1400,
    rotationSpeed: .28,
    depthStrength: 1,
  );

  late final qr.QrImage _matrix = qr.QrImage(
    qr.QrCode.fromData(
      data: widget.data,
      errorCorrectLevel: qr.QrErrorCorrectLevel.H,
    ),
  );

  PairingQrStyle _selected = PairingQrStyle.nebulaHalo;

  @override
  void dispose() {
    _anim.dispose();
    _haloCloud.dispose();
    super.dispose();
  }

  static const _meta = {
    PairingQrStyle.liquidDot: (
      title: '方案一 · Apple 极简液态圆点',
      subtitle: '相邻码点液态平滑融合 + 嵌套圆角定位眼 + 中心同频徽标，高对比秒扫',
      tag: '最稳妥百搭',
    ),
    PairingQrStyle.nebulaHalo: (
      title: '方案二 · Watch 星云光环融合',
      subtitle: '3D 细密流光星云在暗底环绕流动，中央高对比圆角岛确保手机瞬间对焦',
      tag: '推荐融合款',
    ),
    PairingQrStyle.liquidGlass: (
      title: '方案三 · 液态玻璃呼吸光框',
      subtitle: '旋转冷光流光边框 + 柔光扫描光束，明确传达「等待扫码配对」状态',
      tag: '现代动效感',
    ),
    PairingQrStyle.oledLuminous: (
      title: '方案四 · 暗夜星云微光码',
      subtitle: '纯黑 OLED 质感 + 冰蓝星白渐变圆点 + 发光定位环，科技感拉满',
      tag: '暗黑高定风',
    ),
  };

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 28),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'AirSub 配对二维码视觉方案对比',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              const Text(
                '四款均为 H 级（30%）高容错真实二维码，可直接用手机相机对准屏幕测试识别速度。点击卡片可高亮对比。',
                style: TextStyle(fontSize: 13.5, color: Color(0xff9a9ca6)),
              ),
              const SizedBox(height: 20),
              LayoutBuilder(
                builder: (context, bounds) {
                  final cols = bounds.maxWidth >= 760 ? 2 : 1;
                  const gap = 18.0;
                  final cardWidth = (bounds.maxWidth - gap * (cols - 1)) / cols;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final style in PairingQrStyle.values)
                        SizedBox(
                          width: cardWidth,
                          child: _buildCard(style),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCard(PairingQrStyle style) {
    final info = _meta[style]!;
    final selected = _selected == style;
    return GestureDetector(
      onTap: () => setState(() => _selected = style),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        decoration: BoxDecoration(
          color: const Color(0xff14151a),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: selected ? const Color(0xff5ac8fa) : const Color(0xff262730),
            width: selected ? 1.6 : 1,
          ),
          boxShadow: selected
              ? const [
                  BoxShadow(
                    color: Color(0x285ac8fa),
                    blurRadius: 28,
                    spreadRadius: 1,
                  ),
                ]
              : null,
        ),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    info.title,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? const Color(0x2e5ac8fa)
                        : const Color(0xff232530),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    info.tag,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: selected
                          ? const Color(0xff7ad7ff)
                          : const Color(0xffa0a4b2),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            SizedBox(
              height: 276,
              child: Center(child: _buildPreview(style)),
            ),
            const SizedBox(height: 14),
            Text(
              info.subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12.8,
                height: 1.5,
                color: Color(0xff9a9ca6),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPreview(PairingQrStyle style) => switch (style) {
    PairingQrStyle.liquidDot => _buildLiquidDot(),
    PairingQrStyle.nebulaHalo => _buildNebulaHalo(),
    PairingQrStyle.liquidGlass => _buildLiquidGlass(),
    PairingQrStyle.oledLuminous => _buildOledLuminous(),
  };

  /// Style 1: Apple minimalist liquid-dot QR on crisp white card with AirSub logo.
  Widget _buildLiquidDot() {
    return Container(
      width: 232,
      height: 232,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(30),
        boxShadow: const [
          BoxShadow(
            color: Color(0x30000000),
            blurRadius: 24,
            offset: Offset(0, 10),
          ),
        ],
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _StyledQrPainter(
                image: _matrix,
                foreground: const Color(0xff111318),
                eyeAccent: const Color(0xff0a84ff),
                background: Colors.white,
                liquidConnect: true,
                showCenterBadge: false,
                reserveCenterLogo: true,
              ),
            ),
          ),
          Container(
            width: 48,
            height: 48,
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: const Color(0xffe8ebf2)),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.asset(
                'assets/cat.png',
                fit: BoxFit.contain,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Style 2: Live 3D Watch particle nebula halo surrounding a crisp scan island.
  Widget _buildNebulaHalo() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: SizedBox(
        width: 276,
        height: 276,
        child: Stack(
          alignment: Alignment.center,
          children: [
            PairingParticleCloud(
              controller: _haloCloud,
              interactive: false,
              radiusScale: .46,
              backgroundColor: const Color(0xff04060b),
            ),
            // Soft dark vignette ring around the island so the QR pops cleanly.
            Container(
              width: 194,
              height: 194,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(28),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x665ac8fa),
                    blurRadius: 26,
                    spreadRadius: 1,
                  ),
                ],
              ),
            ),
            Container(
              width: 186,
              height: 186,
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: const Color(0xf7ffffff),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: const Color(0x998fe0ff),
                  width: 1.2,
                ),
              ),
              child: CustomPaint(
                painter: _StyledQrPainter(
                  image: _matrix,
                  foreground: const Color(0xff0b1324),
                  eyeAccent: const Color(0xff007aff),
                  background: const Color(0xf7ffffff),
                  liquidConnect: true,
                  showCenterBadge: true,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Style 3: Liquid glass card with rotating conic light border & scan beam.
  Widget _buildLiquidGlass() {
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, child) {
        final angle = _anim.value * 2 * math.pi;
        final beamT = .5 - .5 * math.cos(_anim.value * 4 * math.pi);
        return Container(
          width: 238,
          height: 238,
          padding: const EdgeInsets.all(2.4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(32),
            gradient: SweepGradient(
              transform: GradientRotation(angle),
              colors: const [
                Color(0xff5ac8fa),
                Color(0xff0a84ff),
                Color(0xff5e5ce6),
                Color(0xffa8e5ff),
                Color(0xff5ac8fa),
              ],
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x360a84ff),
                blurRadius: 26,
                spreadRadius: 1,
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(29.5),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Container(
                  color: const Color(0xfff7faff),
                  padding: const EdgeInsets.all(14),
                  child: child,
                ),
                // Gentle vertical scan sweep beam.
                Positioned(
                  left: 12,
                  right: 12,
                  top: 18 + beamT * 184,
                  child: IgnorePointer(
                    child: Container(
                      height: 26,
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0x000a84ff),
                            Color(0x2e0a84ff),
                            Color(0x525ac8fa),
                            Color(0x005ac8fa),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
      child: CustomPaint(
        painter: _StyledQrPainter(
          image: _matrix,
          foreground: const Color(0xff101828),
          eyeAccent: const Color(0xff0a84ff),
          background: const Color(0xfff7faff),
          liquidConnect: false,
          showCenterBadge: true,
        ),
      ),
    );
  }

  /// Style 4: Pure OLED dark luminous QR with glacial cyan-white gradient dots.
  Widget _buildOledLuminous() {
    return AnimatedBuilder(
      animation: _anim,
      builder: (context, child) {
        final glow = .18 + .10 * math.sin(_anim.value * 2 * math.pi);
        return Container(
          width: 242,
          height: 242,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xff060911),
            borderRadius: BorderRadius.circular(30),
            border: Border.all(
              color: Color.fromRGBO(100, 210, 255, glow + .16),
              width: 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color: Color.fromRGBO(10, 132, 255, glow),
                blurRadius: 32,
                spreadRadius: 1,
              ),
            ],
          ),
          child: child,
        );
      },
      child: CustomPaint(
        painter: _StyledQrPainter(
          image: _matrix,
          foreground: const Color(0xffe8f6ff),
          gradientEnd: const Color(0xff64d2ff),
          eyeAccent: const Color(0xff70d7ff),
          background: const Color(0xff060911),
          liquidConnect: false,
          showCenterBadge: true,
          darkSurface: true,
        ),
      ),
    );
  }
}

class _StyledQrPainter extends CustomPainter {
  const _StyledQrPainter({
    required this.image,
    required this.foreground,
    required this.eyeAccent,
    required this.background,
    this.gradientEnd,
    this.liquidConnect = true,
    this.showCenterBadge = true,
    this.reserveCenterLogo = false,
    this.darkSurface = false,
  });

  final qr.QrImage image;
  final Color foreground;
  final Color? gradientEnd;
  final Color eyeAccent;
  final Color background;
  final bool liquidConnect;
  final bool showCenterBadge;
  final bool reserveCenterLogo;
  final bool darkSurface;

  static bool _inFinder(int r, int c, int n) {
    final topLeft = r < 7 && c < 7;
    final topRight = r < 7 && c >= n - 7;
    final bottomLeft = r >= n - 7 && c < 7;
    return topLeft || topRight || bottomLeft;
  }

  static bool _inCenterHole(int r, int c, int n) {
    final half = n / 2;
    final radius = n * .115;
    return (r + .5 - half).abs() < radius && (c + .5 - half).abs() < radius;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount;
    final quiet = 2.0;
    final unit = math.min(size.width, size.height) / (n + quiet * 2);
    final ox = (size.width - n * unit) / 2;
    final oy = (size.height - n * unit) / 2;

    final dotPaint = Paint()..isAntiAlias = true;
    if (gradientEnd != null) {
      dotPaint.shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [foreground, gradientEnd!],
      ).createShader(Rect.fromLTWH(ox, oy, n * unit, n * unit));
    } else {
      dotPaint.color = foreground;
    }

    bool active(int r, int c) {
      if (r < 0 || c < 0 || r >= n || c >= n) return false;
      if (_inFinder(r, c, n)) return false;
      if ((showCenterBadge || reserveCenterLogo) && _inCenterHole(r, c, n)) {
        return false;
      }
      return image.isDark(r, c);
    }

    final dotR = unit * (liquidConnect ? .46 : .42);
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        if (!active(r, c)) continue;
        final cx = ox + (c + .5) * unit;
        final cy = oy + (r + .5) * unit;
        if (!liquidConnect) {
          canvas.drawCircle(Offset(cx, cy), dotR, dotPaint);
        } else {
          final right = active(r, c + 1);
          final down = active(r + 1, c);
          canvas.drawCircle(Offset(cx, cy), dotR, dotPaint);
          if (right) {
            canvas.drawRect(
              Rect.fromLTRB(cx, cy - dotR, cx + unit, cy + dotR),
              dotPaint,
            );
          }
          if (down) {
            canvas.drawRect(
              Rect.fromLTRB(cx - dotR, cy, cx + dotR, cy + unit),
              dotPaint,
            );
          }
        }
      }
    }

    // Draw custom Apple-proportioned rounded Finder Patterns.
    _drawFinder(canvas, ox, oy, unit);
    _drawFinder(canvas, ox + (n - 7) * unit, oy, unit);
    _drawFinder(canvas, ox, oy + (n - 7) * unit, unit);

    // Draw clean concentric wave AirSub badge in center.
    if (showCenterBadge) {
      final center = Offset(size.width / 2, size.height / 2);
      final badgeR = n * unit * .115;
      canvas.drawCircle(
        center,
        badgeR,
        Paint()..color = background,
      );
      final ringPaint = Paint()
        ..color = eyeAccent
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.6, unit * .42)
        ..isAntiAlias = true;
      canvas.drawCircle(center, badgeR * .68, ringPaint);
      canvas.drawCircle(
        center,
        badgeR * .30,
        Paint()
          ..color = darkSurface ? Colors.white : eyeAccent
          ..isAntiAlias = true,
      );
    }
  }

  void _drawFinder(Canvas canvas, double x, double y, double u) {
    final outer = RRect.fromRectAndRadius(
      Rect.fromLTWH(x, y, 7 * u, 7 * u),
      Radius.circular(2.1 * u),
    );
    final innerHole = RRect.fromRectAndRadius(
      Rect.fromLTWH(x + u, y + u, 5 * u, 5 * u),
      Radius.circular(1.35 * u),
    );
    final core = RRect.fromRectAndRadius(
      Rect.fromLTWH(x + 2 * u, y + 2 * u, 3 * u, 3 * u),
      Radius.circular(.95 * u),
    );
    canvas.drawRRect(outer, Paint()..color = foreground);
    canvas.drawRRect(innerHole, Paint()..color = background);
    canvas.drawRRect(core, Paint()..color = eyeAccent);
  }

  @override
  bool shouldRepaint(_StyledQrPainter old) =>
      old.image != image ||
      old.foreground != foreground ||
      old.eyeAccent != eyeAccent ||
      old.background != background ||
      old.liquidConnect != liquidConnect;
}
