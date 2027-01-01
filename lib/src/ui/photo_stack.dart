part of 'app.dart';

/// Albums only change the chat presentation. The outbox, receipts, local
/// file library and multi-selection always keep the original entries.
class _PhotoRows {
  _PhotoRows(this.source) : count = source.length {
    final byId = <(bool, String?, String?, String), List<Entry>>{};
    for (final entry in source) {
      final group = entry.photoGroup;
      if (group == null || !entry.picture || entry.path == null) continue;
      (byId[(entry.mine, entry.peerKey, entry.group?.author, group.id)] ??= [])
          .add(entry);
    }
    final hidden = <Entry>{};
    for (final items in byId.values) {
      if (items.length < PhotoGroup.minimum) continue;
      items.sort((a, b) => a.photoGroup!.index.compareTo(b.photoGroup!.index));
      piles[items.first.id] = items;
      hidden.addAll(items.skip(1));
    }
    entries = hidden.isEmpty
        ? source
        : source.where((m) => !hidden.contains(m)).toList();
  }
  final List<Entry> source;
  final int count;
  final piles = <String, List<Entry>>{};
  late final List<Entry> entries;
}

extension _PhotoBatches on _Home {
  Widget _mergeButton(double width) {
    final key = c.chatKey;
    final enabled = !_separatePhotos.contains(key);
    final title = width > 440
        ? '发送后合并展示照片'
        : width > 306
        ? '合并'
        : '';
    return Semantics(
      toggled: enabled,
      label: '发送后合并展示照片',
      child: Tooltip(
        message: '发送后合并展示照片',
        child: TextButton(
          key: const ValueKey('merge-photos'),
          onPressed: _submitting
              ? null
              : () {
                  if (enabled) {
                    _separatePhotos.add(key);
                  } else {
                    _separatePhotos.remove(key);
                  }
                  refresh();
                },
          style: TextButton.styleFrom(
            minimumSize: const Size(30, 34),
            padding: const EdgeInsets.symmetric(horizontal: 5),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            foregroundColor: context.muted,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                enabled
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 17,
                color: enabled ? context.ink : context.muted,
              ),
              if (title.isNotEmpty) ...[
                const SizedBox(width: 5),
                Text(title, style: const TextStyle(fontSize: 12)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _albumStatus(List<Entry> items) {
    final sent = items.where((m) => m.delivery == Delivery.sent).length;
    final sending = items
        .where((m) => m.delivery == Delivery.sending)
        .firstOrNull;
    if (sending != null) {
      return '发送中 ${sent + 1}/${items.length}${_rateSuffix(sending.id)}';
    }
    if (items.any((m) => m.active)) return c.chatOnline ? '排队中' : '等待连接';
    if (sent < items.length) return '${items.length - sent} 张未发送';
    final read = items.where((m) => m.readAt != null).length;
    if (read == items.length) return '已读';
    if (read > 0) return '已读 $read/${items.length}';
    return items.first.canReceipt ? '未读' : '已送达';
  }

  Widget _album(List<Entry> photos, double reserve, double width) {
    final first = photos.first;
    final parent = c.referenced(first.replyTo);
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: math.min(width, 390)),
      child: Column(
        crossAxisAlignment: first.mine
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (parent != null) quoted(parent),
          _PhotoStack(
            key: ValueKey('photo-stack-${first.photoGroup!.id}'),
            home: this,
            entries: photos,
            reserve: reserve,
          ),
        ],
      ),
    );
  }
}

/// Interpolate the actual photo rectangles, not screenshots of either state.
/// Only the three cover layers need decoded pixels while the stack is shut.
/// Offstage photos have no gestures or read observers.
class _PhotoStack extends StatefulWidget {
  const _PhotoStack({
    super.key,
    required this.home,
    required this.entries,
    required this.reserve,
  });
  final _Home home;
  final List<Entry> entries;
  final double reserve;
  @override
  State<_PhotoStack> createState() => _PhotoStackState();
}

class _PhotoStackState extends State<_PhotoStack> {
  static const perPage = 9;
  bool _expanded = false;
  int _front = 0;
  double _drag = 0;
  bool get _mine => widget.entries.first.mine;
  String get _id => widget.entries.first.photoGroup!.id;

  @override
  void initState() {
    super.initState();
    final target = widget.home._galleryLocation?.entry;
    if (target != null) _front = math.max(0, widget.entries.indexOf(target));
  }

  @override
  void didUpdateWidget(_PhotoStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.entries[_front];
    final index = widget.entries.indexOf(previous);
    _front = index < 0 ? 0 : index;
  }

  void _flip(int delta) {
    setState(() {
      _front = (_front + delta) % widget.entries.length;
      _drag = 0;
    });
  }

  Widget _tile(Entry entry, bool visible, bool open, Size decodeSize) {
    final home = widget.home;
    return Builder(
      builder: (ctx) {
        if (visible) home._bubbles[entry.id] = ctx;
        return IgnorePointer(
          ignoring: !visible,
          child: ExcludeSemantics(
            excluding: !visible,
            child: GestureDetector(
              key: ValueKey('album-photo-${entry.id}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => home.view(entry),
              onSecondaryTapUp: (d) => home.actions(entry, d.globalPosition),
              onLongPress: home.c.desktop ? null : () => home.actions(entry),
              child: GestureDetector(
                // Keep a horizontal mouse drag for exporting the top file. The
                // same gesture with a finger still turns the stack.
                supportedDevices: home._windows
                    ? const {
                        ui.PointerDeviceKind.touch,
                        ui.PointerDeviceKind.stylus,
                        ui.PointerDeviceKind.invertedStylus,
                        ui.PointerDeviceKind.trackpad,
                      }
                    : null,
                onHorizontalDragStart: open ? null : (_) => _drag = 0,
                onHorizontalDragUpdate: open
                    ? null
                    : (d) {
                        setState(
                          () => _drag = (_drag + d.delta.dx).clamp(-95.0, 95.0),
                        );
                      },
                onHorizontalDragCancel: open ? null : () => _flip(0),
                onHorizontalDragEnd: open
                    ? null
                    : (d) {
                        final v = d.primaryVelocity ?? 0;
                        final turn = _drag.abs() > 32 || v.abs() > 370;
                        _flip(
                          !turn
                              ? 0
                              : (_drag.abs() > 15 ? _drag : v) < 0
                              ? 1
                              : -1,
                        );
                      },
                child: home.dragSource(
                  entry,
                  Container(
                    decoration: BoxDecoration(
                      color: ctx.surface,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    foregroundDecoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: ctx.ink.withValues(alpha: .16),
                        width: .8,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        RepaintBoundary(
                          child: _MediaPreview(
                            path: entry.path!,
                            video: false,
                            album: true,
                            decodeSize: decodeSize,
                          ),
                        ),
                        if (visible &&
                            entry.unread &&
                            entry.peerKey == home.c.chatKey)
                          _VisibleMessage(
                            home: home,
                            entry: entry,
                            reserve: widget.reserve,
                            child: const SizedBox.expand(),
                          ),
                        if (visible &&
                            entry.mine &&
                            entry.delivery != Delivery.sent)
                          Positioned(
                            top: 4,
                            right: 4,
                            child: _TransferAction(
                              entry: entry,
                              controller: home.c,
                              overlay: true,
                              small: open,
                            ),
                          ),
                        if (visible && entry.delivery == Delivery.sending)
                          Positioned(
                            bottom: 0,
                            left: 0,
                            right: 0,
                            child: _Meter(
                              bytes: entry.transferred,
                              total: entry.size,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (ctx, bounds) {
      final entries = widget.entries;
      final page = _front ~/ perPage;
      final start = page * perPage;
      final stop = math.min(entries.length, start + perPage);
      final pages = (entries.length + perPage - 1) ~/ perPage;
      final width = bounds.maxWidth;
      final button = math.min(66.0, width * .31);
      final photoWidth = math.min(166.0, width - button - 25);
      final photoHeight = photoWidth * 1.28;
      final foldedWidth = photoWidth + button + 25;
      final foldedHeight = photoHeight + 22;
      const gap = 4.0;
      final columns = math.min(3, stop - start);
      final side = math.min(155.0, (width - (columns - 1) * gap) / columns);
      final rows = ((stop - start) / columns).ceil();
      final gridHeight = 38 + rows * (side + gap) - gap;
      final deck = [for (int i = 0; i < 3; i++) (_front + i) % entries.length];

      return TweenAnimationBuilder<double>(
        duration: _duration(context, _expanded ? 330 : 285),
        curve: const Cubic(.22, .72, .22, 1),
        tween: Tween(begin: 0, end: _expanded ? 1 : 0),
        builder: (ctx, t, _) {
          final open = t >= 1;
          final shut = t <= 0;
          final w = ui.lerpDouble(foldedWidth, width, t)!;
          final h = ui.lerpDouble(foldedHeight, gridHeight, t)!;
          final order = <int>{
            if (!shut)
              for (int i = stop - 1; i >= start; i--)
                if (!deck.contains(i)) i,
            for (final i in deck.reversed)
              if (!open || (i >= start && i < stop)) i,
          };
          final buttonX = _mine ? 0.0 : w - button;
          // Lift the control into its own header before the grid opens.
          // It stays on the same edge instead of crossing the photographs.
          final lift = (t / .36).clamp(0.0, 1.0);
          return SizedBox(
            width: w,
            height: h,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (final i in order)
                  _positionTile(
                    entries[i],
                    i,
                    deck,
                    start,
                    stop,
                    columns,
                    side,
                    photoWidth,
                    photoHeight,
                    button,
                    t,
                    shut,
                    open,
                  ),
                if (open && pages > 1)
                  Positioned(
                    top: 0,
                    left: _mine ? null : 0,
                    right: _mine ? 0 : null,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '上一组',
                          onPressed: page == 0 ? null : () => _flip(-perPage),
                          constraints: const BoxConstraints.tightFor(
                            width: 31,
                            height: 32,
                          ),
                          padding: EdgeInsets.zero,
                          icon: const Icon(
                            Icons.chevron_left_rounded,
                            size: 18,
                          ),
                        ),
                        Text(
                          '${page + 1}/$pages',
                          style: TextStyle(fontSize: 12, color: ctx.muted),
                        ),
                        IconButton(
                          tooltip: '下一组',
                          onPressed: page == pages - 1
                              ? null
                              : () => _flip((page + 1) * perPage - _front),
                          constraints: const BoxConstraints.tightFor(
                            width: 31,
                            height: 32,
                          ),
                          padding: EdgeInsets.zero,
                          icon: const Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                          ),
                        ),
                      ],
                    ),
                  ),
                Positioned(
                  top: ui.lerpDouble((foldedHeight - 32) / 2, 0, lift)!,
                  left: buttonX,
                  width: button,
                  height: 32,
                  child: TextButton(
                    key: ValueKey('toggle-photos-$_id'),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      backgroundColor: ctx.surface,
                      foregroundColor: ctx.ink,
                      shape: const StadiumBorder(),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => setState(() {
                      _drag = 0;
                      _expanded = !_expanded;
                    }),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        _expanded ? '收起' : '展开 ${entries.length}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      );
    },
  );

  Widget _positionTile(
    Entry entry,
    int index,
    List<int> deck,
    int start,
    int stop,
    int columns,
    double side,
    double photoWidth,
    double photoHeight,
    double button,
    double t,
    bool shut,
    bool open,
  ) {
    const gap = 4.0;
    final layer = deck.indexOf(index);
    final z = layer < 0 ? 2 : layer;
    final sign = _mine ? 1.0 : -1.0;
    final folded = Rect.fromLTWH(
      (_mine ? button + 8 : 17) + sign * z * 5.8,
      3 + z * 6.1,
      photoWidth,
      photoHeight,
    );
    final inGrid = index >= start && index < stop;
    final pos = inGrid ? index - start : 0;
    final target = Rect.fromLTWH(
      (pos % columns) * (side + gap),
      38 + (pos ~/ columns) * (side + gap),
      side,
      side,
    );
    final delay = .022 * (pos % columns) + .028 * (pos ~/ columns);
    final amount = ((t - delay) / (1 - delay)).clamp(0.0, 1.0);
    final rect = Rect.lerp(folded, target, amount)!;
    final alpha = !inGrid
        ? 1 - t
        : layer < 0
        ? t
        : 1.0;
    final dragging = shut && layer == 0;
    final dx = dragging ? _drag : 0.0;
    return Positioned.fromRect(
      key: ValueKey(entry.id),
      rect: rect.shift(Offset(dx, 0)),
      child: Transform.rotate(
        angle: sign * z * .044 * (1 - amount) + dx * .0015,
        child: Opacity(
          opacity: alpha,
          child: _tile(
            entry,
            (open && inGrid) || dragging,
            open,
            layer < 0
                ? target.size
                : Size(math.max(photoWidth, side), math.max(photoHeight, side)),
          ),
        ),
      ),
    );
  }
}
