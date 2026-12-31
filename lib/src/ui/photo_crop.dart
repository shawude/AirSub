part of 'app.dart';

/// Edges use -1, 0, +1 for left/center/right and top/center/bottom.
typedef _CropGrip = ({int x, int y, bool create});

_CropGrip _grip(Rect crop, Rect bounds, Offset point, double scale) {
  final reach = 9 / scale;
  int edge(double value, double low, double high) {
    if ((low - value).abs() <= math.min(reach, (high - low) / 3)) return -1;
    if ((high - value).abs() <= math.min(reach, (high - low) / 3)) return 1;
    return 0;
  }

  if (crop.inflate(reach).contains(point)) {
    final x = edge(point.dx, crop.left, crop.right);
    final y = edge(point.dy, crop.top, crop.bottom);
    if (x != 0 || y != 0) return (x: x, y: y, create: false);
  }
  return (x: 0, y: 0, create: crop == bounds || !crop.contains(point));
}

MouseCursor _cropCursor(_CropGrip grip) {
  if (grip.create) return SystemMouseCursors.precise;
  if (grip.x == 0 && grip.y == 0) return SystemMouseCursors.move;
  if (grip.x == 0) return SystemMouseCursors.resizeUpDown;
  if (grip.y == 0) return SystemMouseCursors.resizeLeftRight;
  return grip.x == grip.y
      ? SystemMouseCursors.resizeUpLeftDownRight
      : SystemMouseCursors.resizeUpRightDownLeft;
}

class _CropDrag {
  _CropDrag(this.before, this.bounds, this.start, double scale)
    : grip = _grip(before, bounds, start, scale);
  final Rect before, bounds;
  final Offset start;
  final _CropGrip grip;

  Rect at(Offset point) {
    final delta = point - start;
    if (grip.create) {
      final result = Rect.fromPoints(start, point);
      return result.width >= 1 && result.height >= 1 ? result : before;
    }
    if (grip.x == 0 && grip.y == 0) {
      return before.shift(
        Offset(
          delta.dx.clamp(
            bounds.left - before.left,
            bounds.right - before.right,
          ),
          delta.dy.clamp(
            bounds.top - before.top,
            bounds.bottom - before.bottom,
          ),
        ),
      );
    }
    return Rect.fromLTRB(
      grip.x < 0
          ? (before.left + delta.dx).clamp(bounds.left, before.right - 1)
          : before.left,
      grip.y < 0
          ? (before.top + delta.dy).clamp(bounds.top, before.bottom - 1)
          : before.top,
      grip.x > 0
          ? (before.right + delta.dx).clamp(before.left + 1, bounds.right)
          : before.right,
      grip.y > 0
          ? (before.bottom + delta.dy).clamp(before.top + 1, bounds.bottom)
          : before.bottom,
    );
  }
}

class _CropPainter extends CustomPainter {
  const _CropPainter(this.box);
  final Rect box;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(box),
      Paint()..color = Colors.black54,
    );
    final line = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final shadow = Paint()
      ..color = Colors.black45
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2;
    canvas.drawRect(box, shadow);
    canvas.drawRect(box, line);
    line.color = Colors.white60;
    shadow
      ..color = Colors.black26
      ..strokeWidth = 1.6;
    for (final f in [1 / 3, 2 / 3]) {
      final x = box.left + box.width * f, y = box.top + box.height * f;
      canvas.drawLine(Offset(x, box.top), Offset(x, box.bottom), shadow);
      canvas.drawLine(Offset(box.left, y), Offset(box.right, y), shadow);
      canvas.drawLine(Offset(x, box.top), Offset(x, box.bottom), line);
      canvas.drawLine(Offset(box.left, y), Offset(box.right, y), line);
    }
    line
      ..strokeWidth = 3
      ..color = Colors.white;
    final len = math.min(14.0, box.shortestSide / 4);
    shadow
      ..color = Colors.black54
      ..strokeWidth = 4.8;
    for (final x in [-1, 1]) {
      for (final y in [-1, 1]) {
        final corner = Offset(
          x < 0 ? box.left : box.right,
          y < 0 ? box.top : box.bottom,
        );
        canvas.drawLine(corner, corner - Offset(x * len, 0), shadow);
        canvas.drawLine(corner, corner - Offset(0, y * len), shadow);
        canvas.drawLine(corner, corner - Offset(x * len, 0), line);
        canvas.drawLine(corner, corner - Offset(0, y * len), line);
      }
    }
    if (box.shortestSide > 48) {
      for (final mid in [box.topCenter, box.bottomCenter]) {
        canvas.drawLine(
          mid - const Offset(7, 0),
          mid + const Offset(7, 0),
          shadow,
        );
        canvas.drawLine(
          mid - const Offset(7, 0),
          mid + const Offset(7, 0),
          line,
        );
      }
      for (final mid in [box.centerLeft, box.centerRight]) {
        canvas.drawLine(
          mid - const Offset(0, 7),
          mid + const Offset(0, 7),
          shadow,
        );
        canvas.drawLine(
          mid - const Offset(0, 7),
          mid + const Offset(0, 7),
          line,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_CropPainter oldDelegate) => box != oldDelegate.box;
}
