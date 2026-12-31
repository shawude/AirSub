part of 'app.dart';

double _railWidth(BuildContext context) =>
    (MediaQuery.sizeOf(context).width * .22).clamp(242.0, 292.0);

/// A drag region above the navigator. Popup routes never cover the caption
/// buttons or accidentally put an interactive control in an HTCAPTION region.
class WindowStrip extends StatelessWidget {
  const WindowStrip({super.key, required this.frame});
  final WindowFrame frame;

  @override
  Widget build(BuildContext context) {
    if (!frame.available) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: frame,
      builder: (context, _) {
        if (!frame.custom) return const SizedBox.shrink();
        final amount = _RailScope.of(context);
        return Material(
          color: context.paper,
          child: SizedBox(
            height: WindowFrame.height.toDouble(),
            child: Row(
              children: [
                if (amount > 0)
                  Container(
                    width: _railWidth(context) * amount,
                    decoration: BoxDecoration(
                      color: context.panel,
                      border: Border(right: BorderSide(color: context.line)),
                    ),
                  ),
                if (amount < .3)
                  Opacity(
                    opacity: (1 - amount / .3).clamp(0.0, 1.0),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 18),
                      child: Text(
                        '同频',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: context.muted,
                        ),
                      ),
                    ),
                  ),
                const Spacer(),
                _CaptionButton(frame: frame, action: 'minimize', label: '最小化'),
                _CaptionButton(
                  frame: frame,
                  action: 'maximize',
                  label: frame.maximized ? '还原' : '最大化',
                ),
                _CaptionButton(frame: frame, action: 'close', label: '关闭到托盘'),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CaptionButton extends StatelessWidget {
  const _CaptionButton({
    required this.frame,
    required this.action,
    required this.label,
  });
  final WindowFrame frame;
  final String action, label;

  @override
  Widget build(BuildContext context) {
    final close = action == 'close';
    final zoom = action == 'maximize';
    final hover = context.dark
        ? Colors.white.withValues(alpha: .10)
        : Colors.black.withValues(alpha: .066);
    final down = context.dark
        ? Colors.white.withValues(alpha: .16)
        : Colors.black.withValues(alpha: .115);
    final highlighted = zoom && frame.hovered;
    return SizedBox(
      height: frame.captionHeight.toDouble(),
      width: WindowFrame.buttonWidth.toDouble(),
      child: Tooltip(
        message: label,
        child: TextButton(
          onPressed: () => frame.action(action),
          style: ButtonStyle(
            padding: const WidgetStatePropertyAll(EdgeInsets.zero),
            visualDensity: VisualDensity.standard,
            shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
            mouseCursor: const WidgetStatePropertyAll(SystemMouseCursors.basic),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            animationDuration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 85),
            overlayColor: const WidgetStatePropertyAll(Colors.transparent),
            splashFactory: NoSplash.splashFactory,
            foregroundColor: WidgetStateProperty.resolveWith((states) {
              final active =
                  states.contains(WidgetState.hovered) ||
                  states.contains(WidgetState.pressed);
              return close && active ? Colors.white : context.ink;
            }),
            backgroundColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.pressed) ||
                  highlighted && frame.pressed) {
                return close ? const Color(0xffb91c1c) : down;
              }
              if (states.contains(WidgetState.hovered) || highlighted) {
                return close ? const Color(0xffc42b1c) : hover;
              }
              if (states.contains(WidgetState.focused)) return hover;
              return Colors.transparent;
            }),
          ),
          child: Builder(
            builder: (ctx) => CustomPaint(
              size: const Size.square(12),
              painter: _CaptionGlyph(
                action: action,
                restored: zoom && frame.maximized,
                color: DefaultTextStyle.of(ctx).style.color ?? context.ink,
                dpr: MediaQuery.devicePixelRatioOf(ctx),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CaptionGlyph extends CustomPainter {
  const _CaptionGlyph({
    required this.action,
    required this.restored,
    required this.color,
    required this.dpr,
  });
  final String action;
  final bool restored;
  final Color color;
  final double dpr;
  @override
  void paint(Canvas canvas, Size size) {
    final pixels = dpr.round().clamp(1, 4);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = pixels / dpr
      ..color = color;
    double snap(double v) =>
        ((v * dpr - pixels / 2).round() + pixels / 2) / dpr;
    Offset pos(double x, double y) => Offset(snap(x), snap(y));
    switch (action) {
      case 'minimize':
        canvas.drawLine(pos(1, 6), pos(11, 6), paint);
      case 'maximize':
        if (restored) {
          canvas.drawRect(Rect.fromPoints(pos(1, 3), pos(9, 11)), paint);
          canvas.drawPath(
            Path()
              ..moveTo(snap(3), snap(3))
              ..lineTo(snap(3), snap(1))
              ..lineTo(snap(11), snap(1))
              ..lineTo(snap(11), snap(9))
              ..lineTo(snap(9), snap(9)),
            paint,
          );
        } else {
          canvas.drawRect(Rect.fromPoints(pos(1, 1), pos(11, 11)), paint);
        }
      case 'close':
        canvas.drawLine(pos(1, 1), pos(11, 11), paint);
        canvas.drawLine(pos(11, 1), pos(1, 11), paint);
    }
  }

  @override
  bool shouldRepaint(_CaptionGlyph old) =>
      old.action != action ||
      old.restored != restored ||
      old.color != color ||
      old.dpr != dpr;
}
