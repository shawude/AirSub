part of 'app.dart';

/// A second engine hosts only this window. No library, local keys, or peer
/// connections are opened here.
Future<void> runMediaViewer() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaWindows._connect();
  await AppEmoji.prepare();
  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      title: '同频 · 图片与视频',
      theme: makeTheme(true),
      home: const MediaViewer(),
    ),
  );
}

typedef _ViewerItem = ({String id, String path, String name, bool video});

class MediaViewer extends StatefulWidget {
  const MediaViewer({super.key});

  @override
  State<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends State<MediaViewer> {
  final _frame = WindowFrame(desktop: true, captionHeight: 40);
  final _tools = GlobalKey();
  final _photo = GlobalKey<_ViewerPhotoState>();
  final _editor = GlobalKey<_PhotoEditorState>();
  var _player = GlobalKey<_InlineVideoState>();
  List<_ViewerItem> _items = [];
  int _index = 0, _width = -1;
  bool _grid = false, _pinned = false;
  int _session = 0, _turns = 0;
  _ViewerItem? _editorSource;
  Timer? _feedbackTimer;
  String? _feedback;
  _ViewerItem get _current => _items[_index];

  @override
  void initState() {
    super.initState();
    MediaWindows.handler = _receive;
    PlatformBridge.channel.setMethodCallHandler(_receive);
    unawaited(_ready());
  }

  Future<Object?> _receive(MethodCall call) async {
    if (!mounted) return null;
    if (call.method == 'frameState') _frame.update(call.arguments);
    if (call.method == 'editorCloseRequested') {
      final editor = _editor.currentState;
      if (editor == null) {
        await _frame.action('finishEditor');
      } else {
        await editor.requestClose();
      }
      return null;
    }
    if (call.method == 'showMedia' || call.method == 'activate') {
      if (call.method == 'showMedia') _show(call.arguments);
      await _frame.action('activate');
      return true;
    }
    if (call.method == 'discardMedia' && _items.isNotEmpty) {
      final id = (call.arguments as Map)['id'];
      final current = _current;
      if (current.id == id) {
        if (ModalRoute.of(context)?.isCurrent == false) {
          Navigator.of(context).popUntil((route) => route.isFirst);
        }
        setState(() => _items = []);
        await _frame.action('close');
      } else {
        setState(() {
          _items.removeWhere((item) => item.id == id);
          _index = _items.indexOf(current);
        });
      }
    }
    return true;
  }

  Future<void> _ready() async {
    await _frame.attach();
    if (!mounted) return;
    final data = await MediaWindows.request('viewerReady');
    if (mounted && _items.isEmpty) _show(data);
  }

  void _show(Object? data) {
    if (data case {
      'edit': true,
      'session': int session,
      'id': String id,
      'path': String path,
      'name': String name,
      'turns': int turns,
    }) {
      setState(() {
        _session = session;
        _turns = turns;
        _editorSource = (id: id, path: path, name: name, video: false);
      });
      return;
    }
    if (data case {'id': String current, 'items': List entries}) {
      final items = <_ViewerItem>[
        for (final row in entries)
          if (row case {
            'id': String id,
            'name': String name,
            'path': String path,
            'video': bool video,
          })
            (id: id, name: name, path: path, video: video),
      ];
      final index = items.indexWhere((e) => e.id == current);
      if (index < 0) return;
      if (ModalRoute.of(context)?.isCurrent == false) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
      setState(() {
        if (_items.isNotEmpty && _current != items[index]) {
          _player = GlobalKey<_InlineVideoState>();
        }
        _items = items;
        _index = index;
        _grid = false;
        _session = data['session'] as int? ?? 0;
      });
    }
  }

  @override
  void dispose() {
    MediaWindows.handler = null;
    _feedbackTimer?.cancel();
    PlatformBridge.channel.setMethodCallHandler(null);
    _frame.dispose();
    super.dispose();
  }

  void _go(int i) {
    if (i < 0 || i >= _items.length) return;
    setState(() {
      if (i != _index) _player = GlobalKey<_InlineVideoState>();
      _index = i;
      _feedback = null;
      _grid = false;
    });
  }

  void _toggleGrid() => setState(() => _grid = !_grid);
  Future<void> _edit() async {
    if (_grid || _items.isEmpty || _current.video) return;
    try {
      if (await MediaWindows.accepted('requestEditor', {
        'id': _current.id,
        'session': _session,
        'turns': _photo.currentState?._turns ?? 0,
      })) {
        return;
      }
    } on PlatformException {
      // The original remains open, including its zoom and rotation.
    } on MissingPluginException {
      // Running on a host without an independent editing window.
    }
    if (mounted) _notice('无法打开编辑窗口');
  }

  void _notice(String text) {
    _feedbackTimer?.cancel();
    setState(() => _feedback = text);
    _feedbackTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _feedback = null);
    });
  }

  Future<void> _pin() async {
    final next = !_pinned;
    if (await PlatformBridge.accepted('pinViewer', {'pinned': next}) &&
        mounted) {
      setState(() => _pinned = next);
    }
  }

  Future<void> _command(String action) async {
    if (_items.isEmpty || _grid) return;
    final item = _current;
    void notice(String text) {
      if (!mounted || _items.isEmpty || _current != item) return;
      _notice(text);
    }

    try {
      final ok = await PlatformBridge.accepted(action, {
        'path': item.path,
        'name': item.name,
        'image': !item.video,
      });
      if (ok && action == 'saveAs') notice('文件已保存');
      if (ok && action == 'copyAttachment') notice('已复制');
    } on PlatformException catch (e) {
      if (e.code != 'busy') notice('操作失败，请检查文件是否仍在原位置');
    }
  }

  Future<void> _menu(Offset at) async {
    if (_grid || _items.isEmpty) return;
    final item = _current;
    final action = await showBubbleMenu(
      context,
      anchor: Rect.fromLTWH(at.dx, at.dy, 1, 1),
      desktopPosition: at,
      mine: false,
      items: [
        const BubbleAction('copyAttachment', '复制', Icons.copy_outlined),
        if (!item.video) const BubbleAction('edit', '编辑', Icons.edit_outlined),
        const BubbleAction('saveAs', '另存为…', Icons.download_outlined),
        if (!item.video) ...[
          const BubbleAction(
            'actual',
            '原始大小',
            Icons.crop_free_rounded,
            separate: true,
          ),
          const BubbleAction('fit', '适应窗口', Icons.fit_screen_outlined),
          const BubbleAction('rotate', '向右旋转', Icons.rotate_right_rounded),
        ],
        const BubbleAction(
          'openWith',
          '打开方式…',
          Icons.apps_rounded,
          separate: true,
        ),
        const BubbleAction('revealFile', '在文件夹中显示', Icons.folder_open_outlined),
      ],
    );
    if (!mounted || action == null || _items.isEmpty || _current != item) {
      return;
    }
    switch (action) {
      case 'edit':
        await _edit();
      case 'actual':
        _photo.currentState?.actual();
      case 'fit':
        _photo.currentState?.fit();
      case 'rotate':
        _photo.currentState?.rotate();
      default:
        await _command(action);
    }
  }

  void _measureTools() {
    // Tell the non-client hit test exactly where the draggable caption starts.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_frame.custom) return;
      final width = _tools.currentContext?.size?.width.ceil();
      if (width == null || width == _width) return;
      _width = width;
      unawaited(PlatformBridge.call('toolbarWidth', {'width': width}));
    });
  }

  Widget _toolbar() => LayoutBuilder(
    builder: (context, box) {
      _measureTools();
      final wide = box.maxWidth >= 610;
      final medium = box.maxWidth >= 510;
      final photo = !_grid && !_current.video;
      Widget tool(
        String label,
        IconData icon,
        VoidCallback? action, {
        bool active = false,
      }) => IconButton(
        tooltip: label,
        onPressed: action,
        icon: Icon(icon, size: 18),
        style: IconButton.styleFrom(
          foregroundColor: active ? Colors.white : gray(206),
          disabledForegroundColor: gray(114),
          backgroundColor: active ? gray(86) : null,
          minimumSize: const Size.square(32),
          maximumSize: const Size.square(32),
          padding: EdgeInsets.zero,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      );
      const line = VerticalDivider(
        indent: 11,
        endIndent: 11,
        width: 14,
        thickness: 1,
        color: Color(0xff515154),
      );
      return ColoredBox(
        color: const Color(0xff363638),
        child: SizedBox(
          height: _frame.captionHeight.toDouble(),
          child: Row(
            children: [
              Row(
                key: _tools,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(width: 9),
                  if (medium) ...[
                    tool(
                      _pinned ? '取消置顶' : '置顶',
                      _pinned ? Icons.push_pin : Icons.push_pin_outlined,
                      _pin,
                      active: _pinned,
                    ),
                    line,
                  ],
                  tool(
                    '上一个',
                    Icons.arrow_back_rounded,
                    _grid || _index == 0 ? null : () => _go(_index - 1),
                  ),
                  tool(
                    '下一个',
                    Icons.arrow_forward_rounded,
                    _grid || _index == _items.length - 1
                        ? null
                        : () => _go(_index + 1),
                  ),
                  tool(
                    _grid ? '返回查看' : '全部图片和视频',
                    Icons.grid_view_rounded,
                    _toggleGrid,
                    active: _grid,
                  ),
                  if (photo) ...[
                    line,
                    tool(
                      '放大',
                      Icons.zoom_in_rounded,
                      () => _photo.currentState?.zoom(1.25),
                    ),
                    tool(
                      '缩小',
                      Icons.zoom_out_rounded,
                      () => _photo.currentState?.zoom(.8),
                    ),
                    if (wide) ...[
                      tool(
                        '原始大小 / 适应窗口',
                        Icons.fit_screen_outlined,
                        () => _photo.currentState?.toggleFit(),
                      ),
                      tool(
                        '向右旋转',
                        Icons.rotate_right_rounded,
                        () => _photo.currentState?.rotate(),
                      ),
                      tool('编辑', Icons.edit_outlined, _edit),
                    ],
                  ],
                  if (!_grid) ...[
                    line,
                    if (wide)
                      tool(
                        '复制',
                        Icons.copy_outlined,
                        () => _command('copyAttachment'),
                      ),
                    tool(
                      '另存为',
                      Icons.download_outlined,
                      () => _command('saveAs'),
                    ),
                    Builder(
                      builder: (ctx) => tool(
                        '更多',
                        Icons.more_horiz_rounded,
                        () {
                          final render = ctx.findRenderObject()! as RenderBox;
                          _menu(
                            render.localToGlobal(Offset(0, render.size.height)),
                          );
                        },
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                ],
              ),
              Expanded(
                child: Center(
                  child: Text(
                    _grid
                        ? '${_items.length} 项'
                        : '${_index + 1} / ${_items.length}',
                    style: TextStyle(fontSize: 12, color: gray(190)),
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                  ),
                ),
              ),
              if (_frame.custom)
                ListenableBuilder(
                  listenable: _frame,
                  builder: (context, _) => Row(
                    children: [
                      _CaptionButton(
                        frame: _frame,
                        action: 'minimize',
                        label: '最小化',
                      ),
                      _CaptionButton(
                        frame: _frame,
                        action: 'maximize',
                        label: _frame.maximized ? '还原' : '最大化',
                      ),
                      _CaptionButton(
                        frame: _frame,
                        action: 'close',
                        label: '关闭',
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );

  Widget _gallery() => GridView.builder(
    padding: const EdgeInsets.all(14),
    itemCount: _items.length,
    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 158,
      crossAxisSpacing: 8,
      mainAxisSpacing: 8,
    ),
    itemBuilder: (ctx, i) {
      final item = _items[i];
      return Tooltip(
        message: item.name,
        child: Material(
          clipBehavior: Clip.antiAlias,
          color: gray(47),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(5),
            side: i == _index
                ? const BorderSide(color: Colors.white, width: 2)
                : BorderSide.none,
          ),
          child: InkWell(
            onTap: () => _go(i),
            child: _MediaPreview(
              key: ValueKey(item.id),
              path: item.path,
              video: item.video,
              album: true,
            ),
          ),
        ),
      );
    },
  );

  Widget _sideButton(int offset) {
    final previous = offset < 0;
    final target = _index + offset;
    final label = _items[target].video
        ? (previous ? '上一个视频' : '下一个视频')
        : (previous ? '上一张图片' : '下一张图片');
    // Only the button handles clicks. The surrounding margin stays available
    // for zooming, panning and video controls, even in a snapped window.
    return Align(
      alignment: Alignment(previous ? -.84 : .84, 0),
      child: IconButton(
        key: ValueKey(previous ? 'viewer-previous' : 'viewer-next'),
        tooltip: label,
        onPressed: () => _go(target),
        style: ButtonStyle(
          animationDuration: _duration(context, 110),
          visualDensity: VisualDensity.standard,
          fixedSize: const WidgetStatePropertyAll(Size.square(46)),
          padding: const WidgetStatePropertyAll(EdgeInsets.zero),
          shape: const WidgetStatePropertyAll(CircleBorder()),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.isEmpty ? Colors.white : gray(24),
          ),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.isEmpty ? Colors.black54 : gray(239),
          ),
        ),
        icon: Icon(
          previous ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
          size: 30,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_editorSource case final source?) {
      return _PhotoEditor(
        key: _editor,
        item: source,
        session: _session,
        turns: _turns,
        frame: _frame,
      );
    }
    if (_items.isEmpty) return const ColoredBox(color: Color(0xff202020));
    final item = _current;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_grid) {
            _toggleGrid();
          } else {
            _frame.action('close');
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _go(_index - 1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _go(_index + 1),
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
            _command('saveAs'),
        const SingleActivator(LogicalKeyboardKey.keyC, control: true): () =>
            _command('copyAttachment'),
        const SingleActivator(LogicalKeyboardKey.keyR): () =>
            _photo.currentState?.rotate(),
        const SingleActivator(LogicalKeyboardKey.equal): () =>
            _photo.currentState?.zoom(1.25),
        const SingleActivator(LogicalKeyboardKey.minus): () =>
            _photo.currentState?.zoom(.8),
        const SingleActivator(LogicalKeyboardKey.digit0): () =>
            _photo.currentState?.fit(),
        const SingleActivator(LogicalKeyboardKey.space): () =>
            _player.currentState?.toggle(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: const Color(0xff202020),
          body: Stack(
            fit: StackFit.expand,
            children: [
              Column(
                children: [
                  _toolbar(),
                  Expanded(
                    child: _grid
                        ? _gallery()
                        : GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onSecondaryTapUp: (d) => _menu(d.globalPosition),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (item.video)
                                  KeyedSubtree(
                                    key: ValueKey(item.id),
                                    child: _InlineVideo(
                                      key: _player,
                                      entry: item.id,
                                      path: item.path,
                                      expanded: true,
                                      windowed: true,
                                    ),
                                  )
                                else
                                  _ViewerPhoto(key: _photo, item: item),
                                if (_index > 0) _sideButton(-1),
                                if (_index < _items.length - 1) _sideButton(1),
                              ],
                            ),
                          ),
                  ),
                ],
              ),
              if (_feedback case final message?)
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 65,
                  child: IgnorePointer(
                    child: Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 8,
                          ),
                          child: Text(
                            message,
                            style: const TextStyle(
                              fontSize: 13,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
