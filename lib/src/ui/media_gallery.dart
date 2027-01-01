part of 'app.dart';

typedef _GalleryItem = ({Object owner, String name, String path, bool video});

extension _GalleryActions on _Home {
  Future<List<_DraftFile>?> _openGallery(
    List<_GalleryItem> items,
    Object owner, {
    bool reviewing = false,
  }) async {
    final index = items.indexWhere((m) => m.owner == owner);
    if (index < 0 || _gallery != null) return null;
    dismissKeyboard();
    final key = GlobalKey<_MediaGalleryState>();
    _gallery = key;
    try {
      Widget gallery(BuildContext _) => _MediaGallery(
        key: key,
        items: items,
        initialIndex: index,
        home: this,
        reviewing: reviewing,
      );
      final selection = await Navigator.of(context).push<List<_DraftFile>>(
        reviewing
            ? MaterialPageRoute(builder: gallery)
            : PageRouteBuilder(
                opaque: false,
                transitionDuration: _duration(context, 185),
                reverseTransitionDuration: _duration(context, 155),
                pageBuilder: (context, _, _) => gallery(context),
                transitionsBuilder: (_, animation, _, child) =>
                    FadeTransition(opacity: animation, child: child),
              ),
      );
      // iOS may keep the route mounted during its back transition. Release
      // the video before an unselected staging file can be discarded.
      final visible = key.currentState?._current;
      if (visible != null && visible.video) {
        await _InlineVideoState.release(visible.owner);
      }
      return selection;
    } finally {
      if (_gallery == key) _gallery = null;
    }
  }

  Future<void> _browseMedia(Entry entry) async {
    await _openGallery([
      for (final e in c.messages)
        if (!e.ephemeral && e.path != null && (e.picture || e.video))
          (owner: e, name: e.fileName!, path: e.path!, video: e.video),
    ], entry);
  }

  Future<void> _reviewMedia(_DraftFile tapped) async {
    if (_submitting || choosing || !sharedFiles.contains(tapped)) return;
    final key = c.chatKey;
    final media = sharedFiles.where((f) => f.visual).toList();
    final selected = await _openGallery(
      [
        for (final f in media)
          (owner: f, name: f.name, path: f.path, video: f.video),
      ],
      tapped,
      reviewing: true,
    );
    if (selected == null || !_canAcceptFiles(key)) return;
    final drafts = sharedFiles;
    final batch = media.toSet();
    if (!drafts.toSet().containsAll(batch)) return;
    final removed = batch.difference(selected.toSet());
    // Leave documents and attachments added while reviewing in their own slots.
    var next = 0;
    final revised = [
      for (final f in drafts)
        if (!batch.contains(f))
          f
        else if (!removed.contains(f))
          selected[next++],
    ];
    drafts
      ..clear()
      ..addAll(revised);
    if (!_canMergePhotos) _separatePhotos.remove(key);
    refresh();
    await discardPickerFiles(removed.map((f) => f.path), c.home);
  }
}

class _MediaGallery extends StatefulWidget {
  const _MediaGallery({
    super.key,
    required this.items,
    required this.initialIndex,
    required this.home,
    required this.reviewing,
  });

  final List<_GalleryItem> items;
  final int initialIndex;
  final _Home home;
  final bool reviewing;

  @override
  State<_MediaGallery> createState() => _MediaGalleryState();
}

class _MediaGalleryState extends State<_MediaGallery> {
  late final _items = widget.items;
  late final _selected = List.of(_items);
  late int _index = widget.initialIndex;
  late final _pages = PageController(initialPage: _index);
  final _strip = ScrollController();
  static const _extent = 58.0;
  bool _zoomed = false, _controls = true;
  bool _opening = false, _detail = false, _dragging = false;
  double _pull = 0;
  GlobalObjectKey<_GalleryPhotoState> get _photoKey =>
      GlobalObjectKey<_GalleryPhotoState>(_current.owner);

  _GalleryItem get _current => _items[_index];
  bool get _ios => widget.home.c.ios;
  void _update(VoidCallback change) {
    if (mounted) setState(change);
  }

  Widget _pager() => PageView.builder(
    key: const ValueKey('media-pages'),
    controller: _pages,
    itemCount: _items.length,
    physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
    onPageChanged: _changed,
    itemBuilder: _page,
  );

  @override
  void initState() {
    super.initState();
    _revealCurrent();
  }

  @override
  void dispose() {
    _strip.dispose();
    _pages.dispose();
    super.dispose();
  }

  void close() {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (_opening && !route.isCurrent) {
      route.navigator?.popUntil((r) => r == route);
    }
    if (route.isActive) route.navigator?.removeRoute(route);
  }

  void discard(Entry entry) {
    final i = _items.indexWhere((e) => e.owner == entry);
    if (i < 0) return;
    if (i == _index) {
      close();
      return;
    }
    setState(() {
      _items.removeAt(i);
      if (i < _index) _index--;
    });
    if (_pages.hasClients) _pages.jumpToPage(_index);
    _revealCurrent();
  }

  void _revealCurrent() {
    if (!widget.reviewing) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_strip.hasClients) return;
      final selected = _selected.indexOf(_current);
      if (selected < 0) return;
      final offset =
          (_extent * (selected + .5) - _strip.position.viewportDimension / 2)
              .clamp(0.0, _strip.position.maxScrollExtent);
      _strip.jumpTo(offset);
    });
  }

  void _changed(int index) {
    if (_index == index) return;
    setState(() {
      _index = index;
      _zoomed = false;
      _detail = false;
      _controls = true;
    });
    _revealCurrent();
    if (_current.owner case final Entry e) {
      final home = widget.home;
      if (home._available(e) && e.unread) unawaited(home.c.markVisible(e));
    }
  }

  void _toggle() {
    setState(() {
      if (!_selected.remove(_current)) _selected.add(_current);
    });
    _revealCurrent();
  }

  void _jump(_GalleryItem item) {
    final index = _items.indexOf(item);
    if (index < 0 || index == _index) return;
    _pages.jumpToPage(index);
  }

  Widget _page(BuildContext context, int i) {
    final item = _items[i];
    if (item.video) {
      // Only one native player may own the decoder. Neighbouring pages are stills.
      return Center(
        child: i == _index
            ? _InlineVideo(
                key: ObjectKey(item.owner),
                entry: item.owner,
                path: item.path,
                expanded: true,
                floatingControls: !widget.reviewing,
              )
            : _MediaPreview(path: item.path, video: true, bubble: true),
      );
    }
    return _GalleryPhoto(
      key: GlobalObjectKey<_GalleryPhotoState>(item.owner),
      path: item.path,
      detail: widget.reviewing || _detail && i == _index,
      onZoom: (value) {
        if (mounted && _index == i && _zoomed != value) {
          setState(() {
            _zoomed = value;
            _detail = value;
          });
        }
      },
      onTap: () {
        setState(() => _controls = !_controls);
        if (_controls) _revealCurrent();
      },
    );
  }

  Widget _header() {
    final current = _current;
    final number = _selected.indexOf(current) + 1;
    return Row(
      children: [
        if (_ios)
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消', style: TextStyle(color: Colors.white)),
          )
        else
          const BackButton(color: Colors.white),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${_index + 1} / ${_items.length}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          key: const ValueKey('gallery-toggle'),
          tooltip: number > 0 ? '取消选择' : '选择',
          onPressed: _toggle,
          icon: Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: number > 0 ? _selectionColor : Colors.transparent,
              border: Border.all(
                color: number > 0 ? _selectionColor : Colors.white70,
                width: 1.5,
              ),
            ),
            child: number == 0
                ? null
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '$number',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  Color get _selectionColor =>
      _ios ? const Color(0xff2484ed) : const Color(0xff098b59);

  Widget _thumbnail(BuildContext context, int index) {
    final item = _selected[index];
    final active = item == _current;
    final tile = Semantics(
      selected: active,
      button: true,
      label: '第${index + 1}项，${item.name}',
      child: GestureDetector(
        key: ValueKey(('gallery-tile', item.owner)),
        onTap: () => _jump(item),
        child: Container(
          margin: const EdgeInsets.all(3),
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: active ? Colors.white : Colors.transparent,
              width: 2,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: _MediaPreview(path: item.path, video: item.video),
          ),
        ),
      ),
    );
    return ReorderableDelayedDragStartListener(
      key: ObjectKey(item.owner),
      index: index,
      child: tile,
    );
  }

  Widget _footer() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_selected.isNotEmpty)
          SizedBox(
            height: _extent,
            child: LayoutBuilder(
              builder: (context, box) {
                final width = math.min(
                  box.maxWidth,
                  _selected.length * _extent,
                );
                return Center(
                  child: SizedBox(
                    width: width,
                    child: ReorderableListView.builder(
                      key: const ValueKey('gallery-selection'),
                      scrollController: _strip,
                      scrollDirection: Axis.horizontal,
                      itemExtent: _extent,
                      itemCount: _selected.length,
                      buildDefaultDragHandles: false,
                      itemBuilder: _thumbnail,
                      onReorderItem: (from, to) {
                        setState(
                          () => _selected.insert(to, _selected.removeAt(from)),
                        );
                      },
                    ),
                  ),
                );
              },
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _selected.isEmpty
                      ? '未选择图片或视频'
                      : _selected.length > 1
                      ? '长按缩略图可调整顺序'
                      : '已选 1 项',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ),
              FilledButton(
                key: const ValueKey('gallery-done'),
                style: FilledButton.styleFrom(
                  backgroundColor: _selectionColor,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(_ios ? 20 : 8),
                  ),
                ),
                onPressed: () => Navigator.pop(context, [
                  for (final item in _selected) item.owner as _DraftFile,
                ]),
                child: Text(
                  _selected.isEmpty ? '移除全部' : '完成 (${_selected.length})',
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.reviewing) return _chatViewer(context);
    final controls = _controls || _current.video;
    const bar = Color(0xff161616);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(
            children: [
              if (controls) ColoredBox(color: bar, child: _header()),
              Expanded(key: const ValueKey('media-page-area'), child: _pager()),
              if (controls)
                ColoredBox(
                  color: bar,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: _footer(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GalleryPhoto extends StatefulWidget {
  const _GalleryPhoto({
    super.key,
    required this.path,
    required this.detail,
    required this.onZoom,
    required this.onTap,
  });
  final String path;
  final bool detail;
  final ValueChanged<bool> onZoom;
  final VoidCallback onTap;

  @override
  State<_GalleryPhoto> createState() => _GalleryPhotoState();
}

class _GalleryPhotoState extends State<_GalleryPhoto> {
  final _transform = TransformationController();
  late ResizeImage _source = _provider();
  ResizeImage _provider() {
    // Both levels use the local original. Defer the larger decode until
    // requested or zoomed, keeping a bound on peak memory on camera files.
    final edge = widget.detail ? (Platform.isAndroid ? 3000 : 4096) : 1800;
    return ResizeImage(
      _ChatPhoto(widget.path, edge),
      policy: ResizeImagePolicy.fit,
      width: edge,
      height: edge,
    );
  }

  Offset _anchor = Offset.zero;

  @override
  void didUpdateWidget(_GalleryPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.detail && !oldWidget.detail && _source.width == 1800) {
      final previous = _source;
      _source = _provider();
      unawaited(previous.evict());
    }
  }

  void detail(bool enabled) {
    if (!enabled) {
      _transform.value = Matrix4.identity();
      return;
    }
    final center = context.size!.center(Offset.zero);
    _transform.value = Matrix4.identity()
      ..translateByDouble(-center.dx, -center.dy, 0, 1)
      ..scaleByDouble(2, 2, 1, 1);
  }

  @override
  void initState() {
    super.initState();
    _transform.addListener(_scaled);
  }

  void _scaled() => widget.onZoom(_transform.value.getMaxScaleOnAxis() > 1.001);

  @override
  void dispose() {
    _transform.dispose();
    unawaited(_source.evict());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: widget.onTap,
    onDoubleTapDown: (d) => _anchor = d.localPosition,
    onDoubleTap: () {
      _transform.value = _transform.value.getMaxScaleOnAxis() > 1.001
          ? Matrix4.identity()
          : (Matrix4.identity()
              ..translateByDouble(-_anchor.dx, -_anchor.dy, 0, 1)
              ..scaleByDouble(2, 2, 1, 1));
    },
    child: InteractiveViewer(
      transformationController: _transform,
      maxScale: 5,
      child: Center(
        child: Image(
          image: _source,
          gaplessPlayback: true,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) =>
              const Text('无法预览这张图片', style: TextStyle(color: Colors.white70)),
        ),
      ),
    ),
  );
}
