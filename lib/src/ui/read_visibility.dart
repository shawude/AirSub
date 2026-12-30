part of 'app.dart';

/// A list builds rows outside the viewport for scroll caching. Only the part
/// painted in the active, unobstructed conversation counts toward a receipt.
class _VisibleMessage extends StatefulWidget {
  const _VisibleMessage({
    required this.home,
    required this.entry,
    required this.reserve,
    required this.child,
  });
  final _Home home;
  final Entry entry;
  final double reserve;
  final Widget child;
  @override
  State<_VisibleMessage> createState() => _VisibleMessageState();
}

class _VisibleMessageState extends State<_VisibleMessage> {
  int ticks = 0;
  bool get visible {
    if (!mounted || !widget.entry.unread) return false;
    final object = context.findRenderObject();
    if (object is! RenderBox ||
        !object.attached ||
        !object.hasSize ||
        object.size.isEmpty) {
      return false;
    }
    final RenderObject? view = RenderAbstractViewport.maybeOf(object);
    if (view is! RenderBox || !view.hasSize) return false;
    final bounds = MatrixUtils.transformRect(
      object.getTransformTo(view),
      Offset.zero & object.size,
    );
    final viewport = Rect.fromLTWH(
      0,
      0,
      view.size.width,
      math.max(0, view.size.height - widget.reserve),
    );
    final seen = bounds.intersect(viewport);
    if (seen.isEmpty || seen.width < bounds.width * .55) return false;
    return seen.height >= math.min(bounds.height, viewport.height) * .60;
  }

  void reset() {
    ticks = 0;
  }

  @override
  void initState() {
    super.initState();
    widget.home._watches.add(this);
    widget.home.startReading();
  }

  @override
  void dispose() {
    widget.home._watches.remove(this);
    if (widget.home._watches.isEmpty) {
      widget.home._readTimer?.cancel();
      widget.home._readTimer = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

extension _Reading on _Home {
  bool get _chatVisible =>
      mounted &&
      c.foreground &&
      !_drawerBusy &&
      !selecting &&
      !_insetsMoving &&
      !c.switching &&
      !searching &&
      page == 0 &&
      !choosing &&
      ModalRoute.of(context)?.isCurrent == true &&
      scaffold.currentState?.isDrawerOpen != true &&
      scroll.hasClients &&
      scroll.positions.length == 1 &&
      !scroll.position.isScrollingNotifier.value;
  void resetReadTimers() {
    for (final w in _watches) {
      w.reset();
    }
  }

  void startReading() {
    _readTimer ??= Timer.periodic(
      const Duration(milliseconds: 160),
      (_) => _sampleRead(),
    );
  }

  Future<void> _sampleRead() async {
    if (_sampling || !mounted) return;
    if (!_chatVisible) {
      resetReadTimers();
      return;
    }
    _sampling = true;
    try {
      final watches = List<_VisibleMessageState>.of(_watches);
      final candidates = <_VisibleMessageState>[];
      for (final watch in watches) {
        if (!watch.visible) {
          watch.reset();
          continue;
        }
        candidates.add(watch);
      }
      if (candidates.isEmpty) return;
      final active =
          !widget.autoStart || await PlatformBridge.accepted('isForeground');
      if (!mounted) return;
      if (!active || !_chatVisible) {
        resetReadTimers();
        return;
      }
      for (final watch in candidates) {
        if (!watch.mounted || !watch.visible || !_chatVisible) continue;
        // Four consecutive samples, at least 480 ms in the foreground.
        if (++watch.ticks < 4) continue;
        final e = watch.widget.entry;
        watch.reset();
        await c.markVisible(e);
      }
    } on PlatformException {
      if (mounted) resetReadTimers();
    } on FileSystemException {
      if (mounted) resetReadTimers();
    } finally {
      _sampling = false;
    }
  }
}

/// A discarded message is absent from storage and the controller immediately.
/// A short-lived visual shell occupies its place while neighbouring rows settle.
class _ExitRow {
  _ExitRow(this.entry, this.index, this.selecting, this.selected);
  final Entry entry;
  int index;
  final bool selecting, selected;
}

extension _Exits on _Home {
  void stageRemoval(Entry e, int index) {
    if (!mounted || MediaQuery.disableAnimationsOf(context)) return;
    if (page != 0 || searching) {
      if (!e.ephemeral) {
        final originContext = _collectionKeys.remove(e.id);
        final row = originContext?.mounted == true
            ? originContext!.findRenderObject()
            : null;
        if (row is RenderBox && row.attached && row.hasSize) {
          final overlay = Overlay.of(context);
          final origin = row.localToGlobal(
            Offset.zero,
            ancestor: overlay.context.findRenderObject(),
          );
          final size = row.size;
          final label = e.preview;
          late OverlayEntry layer;
          layer = OverlayEntry(
            builder: (ctx) => Positioned(
              left: origin.dx,
              top: origin.dy,
              width: size.width,
              height: size.height,
              child: IgnorePointer(
                child: RemovalEffect(
                  burn: false,
                  mine: e.mine,
                  onFinished: () {
                    if (layer.mounted) layer.remove();
                  },
                  child: Material(
                    color: ctx.paper,
                    child: ListTile(
                      leading: Icon(
                        e.text == null
                            ? Icons.insert_drive_file_outlined
                            : Icons.content_paste,
                      ),
                      title: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(fullTimestamp(e.date)),
                    ),
                  ),
                ),
              ),
            ),
          );
          overlay.insert(layer);
        }
      }
      return;
    }
    // A large batch may include thousands of offscreen entries. Keep
    // visual exit shells only for rows that have actually been laid out.
    if (_bubbles[e.id]?.mounted != true) return;
    var original = index;
    for (final other
        in _leaving.values.toList()
          ..sort((a, b) => a.index.compareTo(b.index))) {
      if (other.index <= original) original++;
    }
    _leaving[e.id] = _ExitRow(e, original, selecting, _selected.contains(e.id));
    _exitTimers[e.id] = Timer(
      const Duration(milliseconds: 620),
      () => finishRemoval(e.id),
    );
  }

  void finishRemoval(String id) {
    _exitTimers.remove(id)?.cancel();
    final removed = _leaving.remove(id);
    if (removed == null) return;
    for (final other in _leaving.values) {
      if (other.index > removed.index) other.index--;
    }
    refresh();
  }

  // Keep the exact row dimensions and bubble origin. Only the sealed cover
  // is in the list during private-message removal, never its payload.
  Widget closingRow(Entry e, Widget row) {
    return TweenAnimationBuilder<double>(
      key: ValueKey(e.id),
      tween: Tween(begin: 0, end: 1),
      duration: _duration(context, e.ephemeral ? 470 : 270),
      builder: (ctx, t, child) => ClipRect(
        child: Align(
          alignment: Alignment.bottomCenter,
          heightFactor:
              1 - Curves.easeInOut.transform(((t - .36) / .64).clamp(0.0, 1.0)),
          child: Opacity(opacity: 1 - Curves.easeIn.transform(t), child: child),
        ),
      ),
      child: ExcludeSemantics(child: IgnorePointer(child: row)),
    );
  }
}
