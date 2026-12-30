part of 'app.dart';

enum _FileType {
  archive(0xFFB67326),
  config(0xFF536781),
  pdf(0xFFCA4549, 'PDF'),
  word(0xFF3676C8, 'DOC'),
  sheet(0xFF23845F, 'XLS'),
  slides(0xFFD06138, 'PPT'),
  text(0xFF66798A),
  code(0xFF6651AB),
  audio(0xFFB04D79),
  app(0xFF3F7584),
  disc(0xFF6D78A6),
  other(0xFF74808B);

  const _FileType(int color, [this.badge]) : accent = color;
  final int accent;
  final String? badge;
  static _FileType from(String name) =>
      switch (p.extension(name).toLowerCase()) {
        '.zip' ||
        '.7z' ||
        '.rar' ||
        '.gz' ||
        '.tar' ||
        '.bz2' ||
        '.xz' ||
        '.zst' ||
        '.tgz' => archive,
        '.ini' || '.cfg' || '.conf' || '.properties' || '.toml' => config,
        '.pdf' => pdf,
        '.doc' || '.docx' || '.odt' => word,
        '.xls' || '.xlsx' || '.csv' || '.ods' => sheet,
        '.ppt' || '.pptx' || '.odp' => slides,
        '.txt' || '.md' || '.rtf' || '.log' => text,
        '.json' ||
        '.yaml' ||
        '.yml' ||
        '.dart' ||
        '.py' ||
        '.html' ||
        '.js' ||
        '.cpp' ||
        '.ts' ||
        '.xml' ||
        '.kt' ||
        '.css' ||
        '.java' ||
        '.rs' => code,
        '.exe' || '.msi' || '.lnk' || '.apk' || '.apks' || '.aab' => app,
        '.iso' || '.img' => disc,
        '.aac' || '.wav' || '.m4a' || '.flac' || '.ogg' || '.mp3' => audio,
        _ => other,
      };
}

class _FileSymbol extends StatelessWidget {
  const _FileSymbol({required this.name, required this.side});
  final String name;
  final double side;

  @override
  Widget build(BuildContext context) {
    final type = _FileType.from(name);
    return RepaintBoundary(
      child: CustomPaint(
        key: ValueKey('file-symbol-${type.name}'),
        size: Size.square(side),
        painter: _FilePainter(type, context.dark, side < 27),
      ),
    );
  }
}

/// Small folded sheets with a distinct silhouette for each family. Draw in
/// logical units so the zipper and clipped corner stay crisp on high DPI.
class _FilePainter extends CustomPainter {
  const _FilePainter(this.type, this.dark, this.small);
  final _FileType type;
  final bool dark, small;

  @override
  void paint(Canvas canvas, Size size) {
    final accent = Color(type.accent);
    final warm = type == _FileType.archive;
    final base = warm
        ? const Color(0xFFFFBA4C)
        : Color.lerp(Colors.white, accent, .24)!;
    canvas.save();
    canvas.scale(size.width / 48, size.height / 48);
    final page = Path()
      ..moveTo(11, 2)
      ..lineTo(29, 2)
      ..quadraticBezierTo(30.5, 2, 32, 3.5)
      ..lineTo(40, 11.5)
      ..quadraticBezierTo(41.5, 13, 41.5, 15)
      ..lineTo(41.5, 41)
      ..quadraticBezierTo(41.5, 46, 36.5, 46)
      ..lineTo(11, 46)
      ..quadraticBezierTo(6, 46, 6, 41)
      ..lineTo(6, 7)
      ..quadraticBezierTo(6, 2, 11, 2)
      ..close();
    final paint = Paint()..isAntiAlias = true;
    void fill(Path shape, Color color) {
      paint
        ..style = PaintingStyle.fill
        ..shader = null
        ..color = color;
      canvas.drawPath(shape, paint);
    }

    void box(
      double l,
      double t,
      double r,
      double b,
      double radius,
      Color color,
    ) {
      paint
        ..style = PaintingStyle.fill
        ..shader = null
        ..color = color;
      canvas.drawRRect(
        RRect.fromLTRBR(l, t, r, b, Radius.circular(radius)),
        paint,
      );
    }

    void line(
      double x1,
      double y1,
      double x2,
      double y2,
      double width,
      Color color,
    ) {
      paint
        ..shader = null
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(x1, y1), Offset(x2, y2), paint);
    }

    void disc(Offset center, double radius, Color color) {
      paint
        ..shader = null
        ..style = PaintingStyle.fill
        ..color = color;
      canvas.drawCircle(center, radius, paint);
    }

    canvas.drawShadow(
      page,
      Colors.black.withValues(alpha: dark ? .44 : .18),
      1.6,
      true,
    );
    paint.shader = ui.Gradient.linear(
      const Offset(8, 2),
      const Offset(34, 46),
      [warm ? const Color(0xFFFFE39F) : Colors.white, base],
    );
    canvas.drawPath(page, paint);
    paint
      ..shader = null
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = dark
          ? Colors.white.withValues(alpha: .22)
          : accent.withValues(alpha: .34);
    canvas.drawPath(page, paint);
    final fold = Path()
      ..moveTo(30, 2.3)
      ..lineTo(30, 10.1)
      ..quadraticBezierTo(30, 14, 34, 14)
      ..lineTo(41.3, 14)
      ..lineTo(40.2, 11.8)
      ..lineTo(31.9, 3.5)
      ..close();
    fill(fold.shift(const Offset(-.6, 1)), accent.withValues(alpha: .30));
    fill(
      fold,
      warm ? const Color(0xFFFFF1C7) : Color.lerp(accent, Colors.white, .44)!,
    );
    final ink = Color.lerp(Colors.black, accent, .73)!;
    if (type.badge != null) {
      line(12, 11, 23, 11, 2, accent.withValues(alpha: .5));
      line(12, 17, 29, 17, 2, accent.withValues(alpha: .4));
      final tag = Path()
        ..moveTo(2, 37)
        ..lineTo(6, 41)
        ..lineTo(6, 35)
        ..close();
      fill(tag, ink);
      box(2, 22, 37, 39, 3.2, accent);
      if (!small) {
        final text = TextPainter(
          text: TextSpan(
            text: type.badge,
            style: const TextStyle(
              color: Colors.white,
              fontFamily: 'Microsoft YaHei UI',
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: .15,
              height: 1,
            ),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        text.paint(
          canvas,
          Offset(19.5 - text.width / 2, 30.5 - text.height / 2),
        );
        text.dispose();
      } else {
        line(10, 30, 28, 30, 3, Colors.white);
      }
    } else {
      switch (type) {
        case _FileType.archive:
          const tape = Color(0xFF644120), metal = Color(0xFFECEFF3);
          box(14, 2, 24, 27, 0, tape);
          for (int i = 0; i < (small ? 4 : 8); i++) {
            final y = 3.0 + i * (small ? 4.7 : 2.4);
            final x = i.isEven ? 14.0 : 18.0;
            box(x, y, x + 6, y + (small ? 3.2 : 1.7), .35, metal);
          }
          box(12.2, 21, 25.8, 30, 2.7, tape);
          box(13.1, 21.7, 24.9, 28.6, 2.2, const Color(0xFF9DA4AB));
          line(15, 23.2, 23, 23.2, 1.4, Colors.white);
          final tab = Path()
            ..moveTo(16, 25)
            ..lineTo(22, 25)
            ..lineTo(25, 37)
            ..quadraticBezierTo(25.2, 40, 22.5, 40)
            ..lineTo(15.5, 40)
            ..quadraticBezierTo(12.8, 40, 13, 37)
            ..close();
          fill(tab.shift(const Offset(0, 1)), const Color(0xA5724518));
          fill(tab, metal);
          paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..color = const Color(0xFF5D5852);
          canvas.drawPath(tab, paint);
          box(16, 33, 22, 37, 1.2, tape);
          break;
        case _FileType.config:
          line(12, 10, 23, 10, 2.1, accent.withValues(alpha: .52));
          const center = Offset(24, 29);
          final gear = Path();
          for (var i = 0; i < 32; i++) {
            final angle = i * math.pi / 16;
            final r = (i % 4 == 0 || i % 4 == 1) ? 13.1 : 10.2;
            final point = center + Offset(math.cos(angle), math.sin(angle)) * r;
            if (i == 0) {
              gear.moveTo(point.dx, point.dy);
            } else {
              gear.lineTo(point.dx, point.dy);
            }
          }
          gear.close();
          fill(gear, accent);
          disc(center, 6.4, ink);
          disc(center, 4.7, base);
          break;
        case _FileType.code:
          line(17, 22, 11, 28, 3, accent);
          line(11, 28, 17, 34, 3, accent);
          line(30, 22, 36, 28, 3, accent);
          line(36, 28, 30, 34, 3, accent);
          line(26, 19, 21, 37, 2.7, ink);
          break;
        case _FileType.audio:
          line(19, 35, 19, 20, 3, accent);
          line(32, 32, 32, 17, 3, accent);
          line(19, 21, 32, 18, 5, accent);
          disc(const Offset(15.5, 35), 4.6, accent);
          disc(const Offset(28.5, 32), 4.6, accent);
          break;
        case _FileType.app:
          box(9, 17, 38, 39, 3, ink);
          line(14, 23, 19, 28, 2.2, Colors.white);
          line(19, 28, 14, 33, 2.2, Colors.white);
          line(23, 33, 31, 33, 2.2, Colors.white);
          break;
        case _FileType.disc:
          const center = Offset(24, 29);
          disc(center, 13, accent);
          disc(center, 9, base);
          disc(center, 5, ink);
          disc(center, 2, Colors.white);
          break;
        default:
          for (var i = 0; i < 4; i++) {
            final y = 18 + i * 6.0;
            line(13, y, i == 3 ? 25 : 34, y, 2.4, accent.withValues(alpha: .8));
          }
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FilePainter oldDelegate) =>
      type != oldDelegate.type ||
      small != oldDelegate.small ||
      dark != oldDelegate.dark;
}
