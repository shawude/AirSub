part of 'app.dart';

class BubbleAction {
  const BubbleAction(
    this.value,
    this.label,
    this.icon, {
    this.danger = false,
    this.separate = false,
  });

  final String value, label;
  final IconData icon;
  final bool danger, separate;
}

/// [anchor] uses the bubble's global logical coordinates. The nearest navigator
/// can be offset below a native title bar or embedded in a second overlay.
Future<String?> showBubbleMenu(
  BuildContext context, {
  required Rect anchor,
  required bool mine,
  required List<BubbleAction> items,
  ValueChanged<ModalRoute<String>>? register,
  Offset? desktopPosition,
}) {
  if (items.isEmpty) return Future<String?>.value();
  final route = _BubbleMenu(
    anchor,
    mine,
    List.unmodifiable(items),
    MaterialLocalizations.of(context).modalBarrierDismissLabel,
    _duration(context, 155),
    desktopPosition,
  );
  register?.call(route);
  return Navigator.of(context).push<String>(route);
}

class _BubbleMenu extends PopupRoute<String> {
  _BubbleMenu(
    this.anchor,
    this.mine,
    this.items,
    this.barrierLabel,
    this.transitionDuration,
    this.desktopPosition,
  ) : super(
        requestFocus: true,
        traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
        directionalTraversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
      );

  final Rect anchor;
  final bool mine;
  final List<BubbleAction> items;
  final Offset? desktopPosition;
  @override
  final String barrierLabel;
  @override
  final Duration transitionDuration;
  @override
  bool get barrierDismissible => true;
  @override
  Color? get barrierColor => null;

  void choose([String? value]) {
    if (isCurrent) navigator?.pop(value);
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    if (desktopPosition case final at?) {
      return CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): choose},
        child: FadeTransition(
          opacity: animation,
          child: _DesktopMenuPanel(
            at: at,
            items: items,
            choose: choose,
            autofocus: true,
          ),
        ),
      );
    }
    return _BubblePanel(
      anchor: anchor,
      mine: mine,
      items: items,
      choose: choose,
      animation: animation,
    );
  }
}

class _BubblePanel extends StatelessWidget {
  const _BubblePanel({
    required this.anchor,
    required this.mine,
    required this.items,
    required this.choose,
    this.animation = const AlwaysStoppedAnimation(1),
    this.autofocus = true,
  });
  final Rect anchor;
  final bool mine, autofocus;
  final List<BubbleAction> items;
  final void Function([String?]) choose;
  final Animation<double> animation;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final style = Theme.of(context).textTheme.labelMedium!.copyWith(
      color: context.ink,
      fontSize: 12.5,
      letterSpacing: 0,
      height: 1.25,
      fontWeight: FontWeight.w500,
    );
    final label = TextPainter(
      textScaler: media.textScaler,
      textDirection: Directionality.of(context),
      maxLines: 1,
    );
    final widths = <double>[];
    var tileHeight = 50.0;
    for (final item in items) {
      label.text = TextSpan(text: item.label, style: style);
      label.layout();
      widths.add(math.max(52, label.width.ceilToDouble() + 16));
      tileHeight = math.max(tileHeight, label.height.ceilToDouble() + 35);
    }
    label.dispose();
    final progress = animation.drive(CurveTween(curve: Curves.easeOutCubic));
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): choose},
      child: LayoutBuilder(
        builder: (context, constraints) {
          final overlay =
              Overlay.of(context).context.findRenderObject()! as RenderBox;
          Rect local(Rect global) => Rect.fromPoints(
            overlay.globalToLocal(global.topLeft),
            overlay.globalToLocal(global.bottomRight),
          );
          final bubble = local(anchor);
          final safe = (media.padding + media.viewInsets).deflateRect(
            Offset.zero & media.size,
          );
          final bounds = local(safe)
              .intersect(Offset.zero & constraints.biggest)
              .deflate(9);
          if (bounds.width <= 24 || bounds.height <= 24) {
            return const SizedBox.shrink();
          }

          const pad = 5.0;
          const tail = 7.0;
          const gap = 5.0;
          final available = bounds.width - 2 * pad;
          var width = widths.reduce((a, b) => a + b);
          var columns = items.length;
          if (width > available) {
            // Balance the rows. A six-action menu should wrap as 3+3, not 5+1.
            final widest = widths.reduce(math.max);
            final capacity = math.max(1, available ~/ widest);
            final count = (items.length / capacity).ceil();
            columns = (items.length / count).ceil();
            width = math.min(available, columns * widest);
          }
          final rows = (items.length / columns).ceil();
          width += 2 * pad;
          final desired = rows * tileHeight + 2 * pad + tail;
          final roomAbove = bubble.top - gap - bounds.top;
          final roomBelow = bounds.bottom - gap - bubble.bottom;
          final above = roomAbove >= desired || roomAbove >= roomBelow;
          final room = above ? roomAbove : roomBelow;
          final height = math.min(
            bounds.height,
            math.min(desired, math.max(room, tileHeight + 2 * pad + tail)),
          );
          final left = (mine ? bubble.right - width : bubble.left).clamp(
            bounds.left,
            math.max(bounds.left, bounds.right - width),
          );
          final top = (above ? bubble.top - gap - height : bubble.bottom + gap)
              .clamp(bounds.top, math.max(bounds.top, bounds.bottom - height));
          final inset = math.min(28.0, bubble.width / 2);
          final point =
              (mine ? bubble.right - inset : bubble.left + inset) - left;
          final edge = math.min(22.0, width / 2);
          final tip = point.clamp(edge, width - edge);
          return Stack(
            children: [
              Positioned(
                left: left.toDouble(),
                top: top.toDouble(),
                width: width,
                height: height,
                child: FadeTransition(
                  opacity: progress,
                  child: ScaleTransition(
                    alignment: Alignment(2 * tip / width - 1, above ? 1 : -1),
                    scale: progress.drive(Tween(begin: .94, end: 1.0)),
                    child: CustomPaint(
                      key: const ValueKey('bubble-menu'),
                      painter: _BubbleShell(tip, above, context.dark, tail),
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          pad,
                          above ? pad : pad + tail,
                          pad,
                          above ? pad + tail : pad,
                        ),
                        child: Material(
                          type: MaterialType.transparency,
                          child: Semantics(
                            scopesRoute: true,
                            namesRoute: true,
                            explicitChildNodes: true,
                            role: ui.SemanticsRole.menu,
                            label: '消息操作',
                            child: SingleChildScrollView(
                              primary: false,
                              child: Column(
                                children: [
                                  for (
                                    var i = 0;
                                    i < items.length;
                                    i += columns
                                  )
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        for (
                                          var j = i;
                                          j <
                                              math.min(
                                                items.length,
                                                i + columns,
                                              );
                                          j++
                                        )
                                          SizedBox(
                                            width: rows == 1
                                                ? widths[j]
                                                : (width - 2 * pad) / columns,
                                            height: tileHeight,
                                            child: _tile(
                                              context,
                                              style,
                                              j,
                                              j > i,
                                            ),
                                          ),
                                      ],
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _tile(BuildContext context, TextStyle style, int index, bool hasLeft) {
    final action = items[index];
    return Semantics(
      role: ui.SemanticsRole.menuItem,
      button: true,
      enabled: true,
      child: InkWell(
        autofocus: autofocus && index == 0,
        borderRadius: BorderRadius.circular(9),
        hoverColor: context.ink.withValues(alpha: .07),
        focusColor: context.ink.withValues(alpha: .13),
        onTap: () => choose(action.value),
        child: Stack(
          alignment: Alignment.center,
          fit: StackFit.expand,
          children: [
            if (action.danger && hasLeft)
              Positioned(
                left: 0,
                top: 10,
                bottom: 10,
                child: ColoredBox(
                  color: context.line,
                  child: const SizedBox(width: 1),
                ),
              ),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(action.icon, color: context.ink, size: 19),
                const SizedBox(height: 4),
                Text(
                  action.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BubbleShell extends CustomPainter {
  const _BubbleShell(this.tip, this.above, this.dark, this.tail);
  final double tip, tail;
  final bool above, dark;

  @override
  void paint(Canvas canvas, Size size) {
    final edge = above ? size.height - tail : tail;
    final rect = Rect.fromLTWH(
      0,
      above ? 0 : tail,
      size.width,
      size.height - tail,
    );
    final d = above ? 1.0 : -1.0;
    final pointer = Path()
      ..moveTo(tip - 9, edge - d)
      ..lineTo(tip - 1.7, edge + d * (tail - 1))
      ..quadraticBezierTo(
        tip,
        edge + d * (tail + .6),
        tip + 1.7,
        edge + d * (tail - 1),
      )
      ..lineTo(tip + 9, edge - d)
      ..close();
    final path = Path.combine(
      PathOperation.union,
      Path()
        ..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(13))),
      pointer,
    );
    canvas.drawShadow(
      path,
      Colors.black.withValues(alpha: dark ? .65 : .26),
      5,
      false,
    );
    canvas.drawPath(path, Paint()..color = gray(dark ? 40 : 255));
    canvas.drawPath(
      path,
      Paint()
        ..color = gray(dark ? 73 : 221)
        ..style = PaintingStyle.stroke
        ..strokeWidth = .8,
    );
  }

  @override
  bool shouldRepaint(_BubbleShell old) =>
      old.tip != tip ||
      old.above != above ||
      old.dark != dark ||
      old.tail != tail;
}
