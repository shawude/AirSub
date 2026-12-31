part of 'app.dart';

// Give the inner text selection or file drag the entire press, including a
// stationary hold. The row gutter remains available for range selection.
class _RowHold extends LongPressGestureRecognizer {
  _RowHold()
    : super(
        duration: const Duration(milliseconds: 300),
        supportedDevices: const {ui.PointerDeviceKind.mouse},
      );
  late bool Function(Offset) allowed;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      allowed(event.position) && super.isPointerAllowed(event);
}

/// Keep the original range so dragging back can undo just the new entries.
/// Each row is identified by message id, even when a new message arrives.
class _DragRange {
  _DragRange(this.anchor, this.original, this.at);
  final String anchor;
  final Set<String> original;
  Offset at;
  String? target;
  double speed = 0;
}

extension _Selecting on _Home {
  List<Entry> get selectedMessages =>
      c.messages.where((e) => _selected.contains(e.id)).toList(growable: false);

  void resetSelection({bool rebuild = true}) {
    if (!selecting) return;
    endDrag(rebuild: false);
    _selected.clear();
    if (rebuild) refresh();
  }

  void selectOne(Entry e) {
    if (_selectionBusy || !c.messages.contains(e)) return;
    if (!selecting) {
      dismissKeyboard();
      resetReadTimers();
      HapticFeedback.selectionClick();
    }
    if (!_selected.add(e.id)) _selected.remove(e.id);
    refresh();
  }

  void selectAll() {
    if (_selectionBusy) return;
    endDrag(rebuild: false);
    if (_selected.length == c.messages.length) {
      _selected.clear();
    } else {
      _selected.addAll(c.messages.map((e) => e.id));
    }
    refresh();
  }

  Rect? _box(BuildContext? source) {
    if (source == null || !source.mounted) return null;
    final box = source.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty) {
      return null;
    }
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
  }

  String? _underPointer(Offset point) {
    final viewport = _box(_selectionViewport.currentContext);
    if (viewport == null) return null;
    final y = point.dy.clamp(viewport.top, viewport.bottom);
    String? result;
    double closest = double.infinity;
    _selectionRows.removeWhere((_, ctx) => !ctx.mounted);
    for (final item in _selectionRows.entries) {
      if (_leaving.containsKey(item.key)) continue;
      final bounds = _box(item.value);
      if (bounds == null || !viewport.overlaps(bounds)) continue;
      final distance = math.max(
        0.0,
        math.max(bounds.top - y, y - bounds.bottom),
      );
      if (distance < closest) {
        result = item.key;
        closest = distance;
        if (closest == 0) break;
      }
    }
    return result;
  }

  void startDrag(LongPressStartDetails info) {
    if (!c.desktop || !mounted || _selectionBusy || page != 0 || searching) {
      return;
    }
    final id = _underPointer(info.globalPosition);
    if (id == null) return;
    dismissKeyboard();
    resetReadTimers();
    _drag = _DragRange(id, Set.of(_selected), info.globalPosition);
    _paintRange();
  }

  void _paintRange() {
    final drag = _drag;
    if (drag == null || !mounted) return;
    final target = _underPointer(drag.at);
    if (target == null || drag.target == target) return;
    final items = c.messages;
    final first = items.indexWhere((e) => e.id == drag.anchor);
    final last = items.indexWhere((e) => e.id == target);
    if (first < 0 || last < 0) return;
    drag.target = target;
    final remove = drag.original.contains(drag.anchor);
    _selected
      ..clear()
      ..addAll(drag.original);
    for (var i = math.min(first, last); i <= math.max(first, last); i++) {
      if (remove) {
        _selected.remove(items[i].id);
      } else {
        _selected.add(items[i].id);
      }
    }
    refresh();
  }

  void moveDrag(LongPressMoveUpdateDetails info) {
    final drag = _drag;
    if (drag == null) return;
    drag.at = info.globalPosition;
    _paintRange();
    final viewport = _box(_selectionViewport.currentContext);
    if (viewport == null) return;
    final edge = math.min(50.0, viewport.height / 4);
    final dy = drag.at.dy;
    // The conversation is a reverse list. A positive scroll moves toward
    // older messages, which are at the top of the screen.
    drag.speed =
        ((viewport.top + edge - dy).clamp(0, edge) -
            (dy - viewport.bottom + edge).clamp(0, edge)) *
        .315;
    if (drag.speed.abs() < .5) {
      stopEdgeScroll();
      return;
    }
    _edgeFrame ??= WidgetsBinding.instance.scheduleFrameCallback(_scrollFrame);
  }

  void _scrollFrame(Duration now) {
    _edgeFrame = null;
    final range = _drag;
    if (!mounted ||
        !c.foreground ||
        range == null ||
        scroll.positions.length != 1) {
      endDrag();
      return;
    }
    // Distance is time-based so 60 and 120 Hz displays scroll equally fast.
    final dt = _edgeTime == null
        ? 16.0
        : (now - _edgeTime!).inMicroseconds / 1000;
    _edgeTime = now;
    final p = scroll.position;
    final to = (p.pixels + range.speed * dt.clamp(0.0, 32.0) / 16).clamp(
      p.minScrollExtent,
      p.maxScrollExtent,
    );
    if ((to - p.pixels).abs() < .01) {
      stopEdgeScroll();
      return;
    }
    p.jumpTo(to);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _drag == range) _paintRange();
    });
    _edgeFrame = WidgetsBinding.instance.scheduleFrameCallback(_scrollFrame);
  }

  void stopEdgeScroll() {
    if (_edgeFrame != null) {
      WidgetsBinding.instance.cancelFrameCallbackWithId(_edgeFrame!);
    }
    _edgeFrame = null;
    _edgeTime = null;
  }

  void endDrag({bool rebuild = true}) {
    stopEdgeScroll();
    if (_drag == null) return;
    _drag = null;
    if (rebuild) refresh();
  }

  Widget selectionGesture(Widget child) {
    if (!c.desktop) return child;
    return RawGestureDetector(
      key: _selectionViewport,
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      gestures: {
        _RowHold: GestureRecognizerFactoryWithHandlers<_RowHold>(_RowHold.new, (
          g,
        ) {
          g.allowed = (at) =>
              selecting ||
              !_bubbles.values.any(
                (bubble) => _box(bubble)?.contains(at) == true,
              );
          g.onLongPressStart = startDrag;
          g.onLongPressMoveUpdate = moveDrag;
          g.onLongPressEnd = (_) => endDrag();
          g.onLongPressCancel = () => endDrag();
        }),
      },
      child: child,
    );
  }

  Widget selectionRow(Entry e, Widget child) {
    final leaving = _leaving[e.id];
    final chosen = leaving?.selected ?? _selected.contains(e.id);
    final enabled = leaving?.selecting ?? selecting;
    final duration = _duration(context, 180);
    final padding = context.compact ? 5.0 : 7.0;
    return Builder(
      builder: (ctx) {
        _selectionRows.removeWhere((_, item) => !item.mounted);
        _selectionRows[e.id] = ctx;
        return Semantics(
          selected: enabled ? chosen : null,
          button: enabled,
          child: GestureDetector(
            key: ValueKey('message-row-${e.id}'),
            behavior: HitTestBehavior.opaque,
            onTap: enabled && !_selectionBusy ? () => selectOne(e) : null,
            child: AnimatedContainer(
              key: ValueKey('selection-wash-${e.id}'),
              duration: duration,
              curve: Curves.easeOutCubic,
              padding: EdgeInsets.symmetric(horizontal: padding, vertical: 5),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  width: 1,
                  color: chosen
                      ? ctx.ink.withValues(alpha: ctx.dark ? .14 : .1)
                      : Colors.transparent,
                ),
                color: chosen
                    ? ctx.ink.withValues(alpha: ctx.dark ? .046 : .052)
                    : Colors.transparent,
              ),
              child: Row(
                children: [
                  TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: enabled ? 1 : 0),
                    duration: _duration(ctx, 215),
                    curve: const Cubic(.20, .8, .24, 1),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: chosen ? 1 : 0),
                      duration: duration,
                      builder: (ctx, t, _) => CustomPaint(
                        key: ValueKey('mark-${e.id}'),
                        size: const Size.square(22),
                        painter: _CheckPainter(
                          t,
                          ctx.ink,
                          ctx.contrasting,
                          ctx.muted,
                        ),
                      ),
                    ),
                    builder: (ctx, t, mark) => SizedBox(
                      width: 33 * t,
                      height: 34,
                      child: OverflowBox(
                        minWidth: 33,
                        maxWidth: 33,
                        alignment: Alignment.centerRight,
                        child: Opacity(
                          opacity: t,
                          child: Transform.scale(
                            scale: .72 + .28 * t,
                            child: Align(
                              alignment: const Alignment(-.35, 0),
                              child: mark,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: IgnorePointer(ignoring: enabled, child: child),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget selectionHeader() {
    final all = _selected.length == c.messages.length;
    return Row(
      key: const ValueKey('selection-heading'),
      children: [
        IconButton(
          tooltip: '退出多选',
          onPressed: _selectionBusy ? null : () => resetSelection(),
          icon: const Icon(Icons.close_rounded),
        ),
        Expanded(
          child: TweenAnimationBuilder<double>(
            key: ValueKey(_selected.length),
            duration: _duration(context, 165),
            tween: Tween(begin: 0, end: 1),
            child: Text(
              '已选 ${_selected.length} 条',
              key: const ValueKey('selection-count'),
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                fontFeatures: [ui.FontFeature.tabularFigures()],
              ),
            ),
            builder: (_, t, child) => Transform.scale(
              alignment: Alignment.centerLeft,
              scale: 1 + .045 * math.sin(t * math.pi),
              child: child,
            ),
          ),
        ),
        TextButton(
          onPressed: _selectionBusy ? null : selectAll,
          child: Text(all ? '取消全选' : '全选'),
        ),
      ],
    );
  }

  Widget selectionDock(Widget editor) =>
      _SelectionDock(controls: selecting ? _batchBar() : null, child: editor);

  Widget _batchBar() {
    final entries = selectedMessages;
    final ordinary = entries.isNotEmpty && entries.every((e) => !e.ephemeral);
    final allStarred = entries.every((e) => e.star);
    Widget action(
      String label,
      IconData icon,
      VoidCallback? run, {
      bool danger = false,
    }) => Expanded(
      child: TextButton(
        key: ValueKey('batch-$label'),
        style: TextButton.styleFrom(
          foregroundColor: danger
              ? (context.dark
                    ? const Color(0xffff7777)
                    : const Color(0xffc6323a))
              : context.ink,
          minimumSize: const Size(50, 52),
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        onPressed: _selectionBusy ? null : run,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 21),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(fontSize: 13)),
          ],
        ),
      ),
    );
    return Row(
      children: [
        action(
          '复制',
          Icons.copy_rounded,
          ordinary && entries.every((e) => e.text != null) ? batchCopy : null,
        ),
        action(
          ordinary && allStarred ? '取消收藏' : '收藏',
          allStarred && ordinary
              ? Icons.star_rounded
              : Icons.star_border_rounded,
          ordinary ? batchFavorite : null,
        ),
        action(
          '删除',
          Icons.delete_outline_rounded,
          entries.isEmpty ? null : batchDelete,
          danger: true,
        ),
      ],
    );
  }

  Future<void> batchCopy() async {
    final rows = selectedMessages;
    if (_selectionBusy ||
        rows.isEmpty ||
        rows.any((e) => e.ephemeral || e.text == null)) {
      return;
    }
    await copy(rows.map((e) => e.text!).join('\n'));
    if (mounted) resetSelection();
  }

  Future<void> batchFavorite() async {
    final rows = selectedMessages;
    if (_selectionBusy || rows.isEmpty || rows.any((e) => e.ephemeral)) return;
    final set = rows.any((e) => !e.star);
    _selectionBusy = true;
    refresh();
    try {
      await c.favoriteBatch(rows, set);
      resetSelection();
    } catch (_) {
      notice('收藏更新失败，请重试');
    } finally {
      _selectionBusy = false;
      refresh();
    }
  }

  Future<void> batchDelete() async {
    final rows = selectedMessages;
    if (_selectionBusy || rows.isEmpty) return;
    _selectionBusy = true;
    refresh();
    try {
      if (await _deleteItems(rows)) resetSelection();
    } catch (err) {
      notice(err is LanException ? err.message : '删除失败，请重试');
    } finally {
      _selectionBusy = false;
      refresh();
    }
  }

  Future<void> clearClipboard() async {
    final items = c.clipboardEntries;
    if (items.isEmpty || _clearing.isNotEmpty) return;
    final key = c.chatKey;
    final ok = await confirm(
      '清空剪贴板？',
      '将从本机当前会话中删除这 ${items.length} 条文字消息，包括已收藏的内容。对方和系统剪贴板不受影响。',
      '清空全部',
    );
    if (!mounted || !ok || key != c.chatKey) return;
    final client = c;
    _clearing.addAll(items.map((m) => m.id));
    refresh();
    try {
      if (!MediaQuery.disableAnimationsOf(context)) {
        await Future<void>.delayed(const Duration(milliseconds: 230));
      }
      if (!mounted || client.chatKey != key) return;
      final removed = await client.clearClipboard(items);
      _collectionKeys.removeWhere((_, value) => !value.mounted);
      if (mounted) notice('已清空 $removed 条文字消息');
    } catch (_) {
      notice('未能清空剪贴板，请重试');
    } finally {
      _clearing.clear();
      refresh();
    }
  }
}

/// A check draws in two connected segments, after the disk has filled.
/// The animation reverses from its current progress during range changes.
class _CheckPainter extends CustomPainter {
  const _CheckPainter(this.t, this.ink, this.tick, this.outline);
  final double t;
  final Color ink, tick, outline;
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final fill = const Interval(
      0,
      .62,
      curve: Curves.easeOutCubic,
    ).transform(t);
    final draw = const Interval(.3, 1, curve: Curves.easeOutCubic).transform(t);
    final rebound = 1 - .09 * math.sin(2 * t * math.pi);
    final radius = 9.3 * rebound;
    final p = Paint()
      ..isAntiAlias = true
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.45
      ..color = Color.lerp(outline.withValues(alpha: .74), ink, fill)!;
    canvas.drawCircle(center, radius, p);
    if (fill > 0) {
      canvas.drawCircle(
        center,
        radius * fill,
        p
          ..style = PaintingStyle.fill
          ..color = ink,
      );
    }
    if (draw <= 0) return;
    final a = center + const Offset(-4.6, .1) * rebound;
    final b = center + const Offset(-1.45, 3.15) * rebound;
    final c = center + const Offset(4.45, -3.1) * rebound;
    final path = Path()..moveTo(a.dx, a.dy);
    if (draw < .34) {
      final v = Offset.lerp(a, b, draw / .34)!;
      path.lineTo(v.dx, v.dy);
    } else {
      final v = Offset.lerp(b, c, (draw - .34) / .66)!;
      path
        ..lineTo(b.dx, b.dy)
        ..lineTo(v.dx, v.dy);
    }
    canvas.drawPath(
      path,
      p
        ..style = PaintingStyle.stroke
        ..color = tick
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 1.95,
    );
  }

  @override
  bool shouldRepaint(_CheckPainter old) =>
      old.t != t ||
      old.ink != ink ||
      old.tick != tick ||
      old.outline != outline;
}

/// Keep the editor mounted at its normal height. The pointer stays on the
/// starting bubble while the actions slide in and any draft stays intact.
class _SelectionDock extends StatefulWidget {
  const _SelectionDock({required this.child, required this.controls});
  final Widget child;
  final Widget? controls;
  @override
  State<_SelectionDock> createState() => _SelectionDockState();
}

class _SelectionDockState extends State<_SelectionDock> {
  Widget? last;
  @override
  Widget build(BuildContext context) {
    final active = widget.controls != null;
    if (active) last = widget.controls;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: active ? 1 : 0),
      duration: _duration(context, active ? 240 : 195),
      curve: const Cubic(.2, .76, .24, 1),
      child: widget.child,
      onEnd: () {
        if (mounted && widget.controls == null && last != null) {
          setState(() => last = null);
        }
      },
      builder: (ctx, t, editor) {
        final alpha = 1 - (t * 1.6).clamp(0.0, 1.0);
        return ClipRect(
          child: Stack(
            alignment: Alignment.center,
            children: [
              IgnorePointer(
                ignoring: active,
                child: ExcludeFocus(
                  excluding: active,
                  child: ExcludeSemantics(
                    excluding: active,
                    child: Transform.translate(
                      offset: Offset(0, 14 * t),
                      child: Opacity(opacity: alpha, child: editor),
                    ),
                  ),
                ),
              ),
              if (t > 0 && last != null)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !active,
                    child: Transform.translate(
                      offset: Offset(0, 18 * (1 - t)),
                      child: Opacity(
                        opacity: t,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 480),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              child: Material(
                                color: ctx.surface,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                  side: BorderSide(color: ctx.line),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 4,
                                    horizontal: 5,
                                  ),
                                  child: last,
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
          ),
        );
      },
    );
  }
}
