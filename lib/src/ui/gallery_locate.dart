part of 'app.dart';

/// Only track rows while locating a message. The chat is reversed and has
/// variable-height text, video, and folded albums.
class _GalleryLocation {
  _GalleryLocation(this.entry);
  final Entry entry;
  final rows = <int, GlobalKey>{};
  int target = -1;
  bool highlight = false;

  Widget track(int index, Entry first, List<Entry>? group, Widget row) {
    final selected = first == entry || group?.contains(entry) == true;
    if (selected) target = index;
    return KeyedSubtree(
      key: rows.putIfAbsent(index, () => GlobalKey()),
      child: selected
          ? AnimatedContainer(
              key: const ValueKey('gallery-location'),
              duration: const Duration(milliseconds: 180),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: highlight ? const Color(0x3820bd80) : Colors.transparent,
              ),
              child: row,
            )
          : row,
    );
  }
}

extension _LocateGalleryEntry on _Home {
  Future<void> _locateMedia(Entry entry) async {
    if (!_available(entry)) return;
    final request = _GalleryLocation(entry);
    _galleryLocation = request;
    navigate(0);
    bool current() =>
        mounted && _galleryLocation == request && _available(entry);
    try {
      for (int attempt = 0; attempt < 24; attempt++) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted ||
            !current() ||
            !scroll.hasClients ||
            scroll.positions.length != 1) {
          return;
        }
        final layout = _photoRows;
        if (layout == null) continue;
        final anchor = layout.entries.indexWhere(
          (e) => e == entry || layout.piles[e.id]?.contains(entry) == true,
        );
        if (anchor < 0) break;
        final index = layout.entries.length - 1 - anchor;
        final ctx = request.rows[index]?.currentContext;
        if (ctx != null && ctx.mounted && request.target == index) {
          await Scrollable.ensureVisible(
            ctx,
            alignment: .5,
            duration: _duration(context, 190),
            curve: Curves.easeOutCubic,
          );
          if (!current()) return;
          request.highlight = true;
          refresh();
          await Future<void>.delayed(const Duration(milliseconds: 1350));
          return;
        }
        final mountedRows =
            request.rows.entries
                .where((r) => r.value.currentContext?.mounted == true)
                .map((e) => e.key)
                .toList()
              ..sort();
        if (mountedRows.isEmpty) continue;
        final p = scroll.position;
        final viewport = p.viewportDimension;
        final pitch = (p.maxScrollExtent + viewport) / layout.entries.length;
        final lower = mountedRows.first, upper = mountedRows.last;
        final jump = index > upper
            ? math.max(viewport * .75, (index - upper) * pitch)
            : -math.max(viewport * .75, (lower - index) * pitch);
        final next = (p.pixels + jump).clamp(0.0, p.maxScrollExtent);
        if (next == p.pixels) break;
        scroll.jumpTo(next);
      }
      if (current()) notice('暂时无法定位这条消息');
    } finally {
      if (_galleryLocation == request) {
        _galleryLocation = null;
        refresh();
      }
    }
  }
}
