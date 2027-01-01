part of 'app.dart';

const _editGreen = Color(0xff009e65);

enum _ExportPhoto { finish, copy, save, forward }

class _PhotoEditor extends StatefulWidget {
  const _PhotoEditor({
    super.key,
    required this.item,
    required this.session,
    required this.turns,
    required this.frame,
    this.mobileHome,
  });
  final _ViewerItem item;
  final int session, turns;
  final WindowFrame frame;
  final _Home? mobileHome;

  @override
  State<_PhotoEditor> createState() => _PhotoEditorState();
}

class _PhotoEditorState extends State<_PhotoEditor> {
  final _tools = GlobalKey();
  final _field = TextEditingController();
  final _textFocus = FocusNode();
  final _canvasFocus = FocusNode();
  _EditImage? _image;
  _MarkTool? _tool;
  _Mark? _pending;
  _CropDrag? _drag;
  Rect? _crop;
  Offset? _textAt;
  int? _pointer;
  double _scale = 1, _anchor = 0;
  int _lastWidth = -1;
  bool _palette = false, _pinned = false, _failed = false, _asking = false;
  MouseCursor _cursor = SystemMouseCursors.basic;
  _ExportPhoto? _busy;
  Color _color = _inkColors.first;
  String _emoji = _stickers.first;
  final _sizes = <_MarkTool, int>{};
  int get _weight => _sizes[_tool] ?? 1;
  Timer? _timer;
  String? _message;

  @override
  void initState() {
    super.initState();
    _textFocus.onKeyEvent = _textKey;
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final edit = await _EditImage.load(
        widget.item.path,
        widget.turns,
        mobile: widget.mobileHome != null,
      );
      if (mounted) {
        setState(() => _image = edit);
      } else {
        edit.dispose();
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    _timer?.cancel();
    _field.dispose();
    _textFocus.dispose();
    _canvasFocus.dispose();
    super.dispose();
  }

  void _refresh(VoidCallback callback) {
    if (mounted) setState(callback);
  }

  void _notice(String message) {
    if (!mounted) return;
    _timer?.cancel();
    setState(() => _message = message);
    _timer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted) setState(() => _message = null);
    });
  }

  void _choose(_MarkTool tool, double anchor) {
    if (_busy != null || _image == null) return;
    _commitText();
    _endGesture(cancel: true);
    if (_crop != null && tool != _MarkTool.crop) _applyCrop();
    setState(() {
      _palette = tool != _MarkTool.crop && (_tool != tool || !_palette);
      _anchor = anchor;
      _crop = tool == _MarkTool.crop ? _crop ?? _image!.area : null;
      _tool = tool;
      _cursor = tool == _MarkTool.text
          ? SystemMouseCursors.text
          : SystemMouseCursors.precise;
    });
    _canvasFocus.requestFocus();
  }

  void _cancelCrop() {
    _endGesture(cancel: true);
    setState(() {
      _tool = null;
      _crop = null;
      _cursor = SystemMouseCursors.basic;
    });
  }

  void _applyCrop() {
    final crop = _crop, doc = _image;
    if (crop == null || doc == null) return;
    final bounds = Rect.fromLTRB(
      crop.left.roundToDouble(),
      crop.top.roundToDouble(),
      crop.right.roundToDouble(),
      crop.bottom.roundToDouble(),
    ).intersect(doc.area);
    if (!bounds.isEmpty && bounds != doc.area) doc.add(_Crop(bounds));
    _cancelCrop();
  }

  void _history({bool redo = false}) {
    final doc = _image;
    if (doc == null || _busy != null) return;
    if (_crop != null) {
      _cancelCrop();
      return;
    }
    _endGesture(cancel: true);
    setState(() {
      _palette = false;
      final from = redo ? doc.redo : doc.history,
          to = redo ? doc.history : doc.redo;
      if (from.isNotEmpty) to.add(from.removeLast());
    });
    _canvasFocus.requestFocus();
  }

  double get _stroke =>
      switch (_tool) {
        _MarkTool.text => const [15.0, 22.0, 32.0][_weight],
        _MarkTool.emoji => const [32.0, 52.0, 78.0][_weight],
        _MarkTool.mosaic => const [12.0, 26.0, 48.0][_weight],
        _ => const [2.0, 3.5, 6.0][_weight],
      } /
      _scale;

  KeyEventResult _textKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent || _field.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _commitText(cancel: true);
    } else if ((event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        !HardwareKeyboard.instance.isShiftPressed) {
      _commitText();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _commitText({bool cancel = false}) {
    final at = _textAt, doc = _image;
    if (at == null || doc == null) return;
    setState(() {
      if (!cancel && _field.text.trim().isNotEmpty) {
        doc.add(
          _Mark(
            _MarkTool.text,
            _color,
            _stroke,
            at,
            text: _field.text,
            textWidth: doc.area.right - at.dx,
          ),
        );
      }
      _textAt = null;
      _field.clear();
    });
    _canvasFocus.requestFocus();
  }

  Offset _pixel(Offset local) {
    final bounds = _image!.area;
    final point = bounds.topLeft + local / _scale;
    return Offset(
      point.dx.clamp(bounds.left, bounds.right),
      point.dy.clamp(bounds.top, bounds.bottom),
    );
  }

  void _press(PointerDownEvent event) {
    if (_pointer != null ||
        _busy != null ||
        event.buttons != kPrimaryMouseButton) {
      return;
    }
    if (_textAt != null) {
      _commitText();
      return;
    }
    _canvasFocus.requestFocus();
    final doc = _image!, tool = _tool;
    final at = _pixel(event.localPosition);
    setState(() {
      _palette = false;
      if (tool == null) return;
      if (tool == _MarkTool.text) {
        final bounds = doc.area;
        _textAt = Offset(
          at.dx.clamp(
            bounds.left,
            math.max(bounds.left, bounds.right - 85 / _scale),
          ),
          at.dy.clamp(
            bounds.top,
            math.max(bounds.top, bounds.bottom - _stroke * 1.3),
          ),
        );
        _textFocus.requestFocus();
        return;
      }
      _pointer = event.pointer;
      if (tool == _MarkTool.crop) {
        _drag = _CropDrag(_crop!, doc.area, at, _scale);
      } else {
        _pending = _Mark(
          tool,
          _color,
          _stroke,
          at,
          text: tool == _MarkTool.emoji ? _emoji : '',
        );
        if (tool == _MarkTool.mosaic) _pending!.extend(at, doc);
      }
    });
  }

  void _move(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    final at = _pixel(event.localPosition);
    setState(() {
      if (_drag != null) _crop = _drag!.at(at);
      _pending?.extend(at, _image!);
    });
  }

  void _endGesture({bool cancel = false}) {
    if (_pointer == null) return;
    setState(() {
      if (cancel && _drag != null) _crop = _drag!.before;
      final mark = _pending;
      if (!cancel && mark != null) {
        final delta = mark.points.last - mark.points.first;
        if (mark.tool == _MarkTool.emoji ||
            mark.tool == _MarkTool.mosaic ||
            mark.tool == _MarkTool.pen ||
            delta.distance * _scale > 2) {
          _image!.add(mark);
        }
      }
      _pointer = null;
      _pending = null;
      _drag = null;
    });
  }

  void _escape() {
    if (_busy != null) return;
    if (_pointer != null) {
      _endGesture(cancel: true);
    } else if (_textAt != null) {
      _commitText(cancel: true);
    } else if (_palette) {
      setState(() => _palette = false);
    } else if (_crop != null) {
      _cancelCrop();
    } else {
      unawaited(requestClose());
    }
  }

  Future<void> requestClose() async {
    if (_asking || _busy != null || !mounted) return;
    _commitText();
    _endGesture();
    if (_image?.dirty == true || _crop != null && _crop != _image?.area) {
      _asking = true;
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('保留这次编辑吗？'),
          content: Text(
            widget.mobileHome != null
                ? '可以将编辑结果保存为副本，原图保持不变。'
                : '完成后会把编辑结果复制到剪贴板，原图保持不变。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('继续编辑'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: const Text('放弃'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'finish'),
              child: Text(widget.mobileHome == null ? '复制并完成' : '保存副本'),
            ),
          ],
        ),
      );
      _asking = false;
      if (!mounted || choice == null) return;
      if (choice == 'finish') {
        await _export(_ExportPhoto.finish);
        return;
      }
    }
    if (widget.mobileHome != null) {
      if (mounted) Navigator.pop(context, false);
    } else {
      await widget.frame.action('finishEditor');
    }
  }

  Future<String?> _target() async {
    final list = await MediaWindows.request('editorTargets', {
      'session': widget.session,
    });
    if (!mounted) return null;
    if (list is! List || list.isEmpty) {
      _notice('暂时没有可以转发的会话');
      return null;
    }
    return showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('转发编辑后的图片'),
        children: [
          for (final row in list)
            if (row case {
              'key': String key,
              'name': String name,
              'group': bool group,
            })
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, key),
                child: Row(
                  children: [
                    Icon(
                      group ? Icons.group_outlined : Icons.devices_outlined,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 10, 24, 4),
            child: Text(
              '图片会放入输入框，点「发送」后才会发出。',
              style: TextStyle(fontSize: 12, color: ctx.muted),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _export(_ExportPhoto action) async {
    final doc = _image;
    if (doc == null || _busy != null || _asking) return;
    _commitText();
    _endGesture();
    _applyCrop();
    try {
      _asking = action == _ExportPhoto.forward;
      final target = action == _ExportPhoto.forward ? await _target() : null;
      if (!mounted || action == _ExportPhoto.forward && target == null) return;
      setState(() {
        _busy = action;
        _palette = false;
      });
      final png = await doc.png();
      if (!mounted) return;
      if (widget.mobileHome case final home?) {
        final path = await stageEditedPhoto(home.c.home, png);
        try {
          if (!mounted || !home.mounted) return;
          final ok = await _saveMediaCopy(home, path, p.basename(path), false);
          if (mounted && ok) Navigator.pop(context, true);
        } finally {
          await discardPickerFiles([path], home.c.home);
        }
        return;
      }
      switch (action) {
        case _ExportPhoto.finish || _ExportPhoto.copy:
          if (!await PlatformBridge.accepted('copyEdited', {'png': png})) {
            _notice('未能复制图片，请稍后重试');
            return;
          }
          if (!mounted) return;
          if (action == _ExportPhoto.finish) {
            await widget.frame.action('finishEditor');
          } else {
            _notice('已复制编辑后的图片');
          }
        case _ExportPhoto.save:
          final saved = await PlatformBridge.accepted('saveAs', {
            'path': widget.item.path,
            'name': '${p.basenameWithoutExtension(widget.item.name)}-标注.png',
            'png': png,
          });
          if (saved) {
            doc.saved = doc.history.lastOrNull;
            _notice('标注副本已保存');
          }
        case _ExportPhoto.forward:
          final staged = await MediaWindows.accepted('forwardEdited', {
            'session': widget.session,
            'target': target!,
            'png': png,
          });
          _notice(staged ? '已添加到目标会话的输入框' : '未能添加，请先返回聊天并检查会话');
      }
    } catch (_) {
      _notice(
        widget.mobileHome != null
            ? '无法保存副本，请检查权限和存储空间'
            : switch (action) {
                _ExportPhoto.finish || _ExportPhoto.copy => '未能复制到剪贴板，请稍后重试',
                _ExportPhoto.save => '保存失败，请选择和原图不同的文件名或位置',
                _ExportPhoto.forward => '无法转发，请检查目标会话和存储空间',
              },
      );
    } finally {
      _asking = false;
      if (mounted) setState(() => _busy = null);
    }
  }

  Widget _canvas(_EditImage doc) => LayoutBuilder(
    builder: (context, box) {
      final area = doc.area;
      final scale = math.min(
        box.maxWidth / area.width,
        box.maxHeight / area.height,
      );
      if (scale <= 0) return const SizedBox.shrink();
      _scale = scale;
      final shown = Rect.fromCenter(
        center: box.biggest.center(Offset.zero),
        width: area.width * scale,
        height: area.height * scale,
      );
      Offset local(Offset pixel) => (pixel - area.topLeft) * scale;
      final crop = _crop == null
          ? null
          : Rect.fromPoints(local(_crop!.topLeft), local(_crop!.bottomRight));
      final input = _textAt == null ? null : shown.topLeft + local(_textAt!);
      return Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              _commitText();
              setState(() => _palette = false);
            },
          ),
          Positioned.fromRect(
            rect: shown,
            child: MouseRegion(
              cursor: _busy != null ? SystemMouseCursors.progress : _cursor,
              onHover: (e) {
                if (_crop == null || _drag != null) return;
                final next = _cropCursor(
                  _grip(_crop!, area, _pixel(e.localPosition), _scale),
                );
                if (_cursor != next) setState(() => _cursor = next);
              },
              child: Listener(
                key: const ValueKey('markup-canvas'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: _press,
                onPointerMove: _move,
                onPointerUp: (event) {
                  if (_pointer == event.pointer) _endGesture();
                },
                onPointerCancel: (event) {
                  if (_pointer != event.pointer) return;
                  // Windows can end mouse capture before button-up at an
                  // edge or on a focus change. Retain what was drawn up to
                  // the last move. Esc and interrupted touch still cancel.
                  final drawn =
                      (_pending?.points.length ?? 0) > 1 ||
                      (_drag != null && _crop != _drag!.before);
                  _endGesture(
                    cancel: event.kind != ui.PointerDeviceKind.mouse || !drawn,
                  );
                },
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: _MarkupPainter(doc, _pending),
                    foregroundPainter: crop == null ? null : _CropPainter(crop),
                  ),
                ),
              ),
            ),
          ),
          if (input != null)
            Positioned(
              left: math.max(0, input.dx - 4),
              top: math.max(0, input.dy - 4),
              width: math.max(70, shown.right - input.dx + 8),
              child: TextField(
                controller: _field,
                focusNode: _textFocus,
                autofocus: true,
                minLines: 1,
                maxLines: 6,
                maxLength: 1000,
                cursorColor: _color,
                style: TextStyle(
                  fontSize: _stroke * scale,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                  color: _color,
                  fontFamily: Platform.isWindows ? 'Microsoft YaHei UI' : null,
                  fontFamilyFallback: AppEmoji.usesAppleSystem
                      ? null
                      : AppEmoji.fallback,
                ),
                decoration: InputDecoration(
                  hintText: '输入文字',
                  counterText: '',
                  hintStyle: const TextStyle(
                    color: Colors.white60,
                    fontSize: 14,
                  ),
                  filled: true,
                  fillColor: Colors.black54,
                  isDense: true,
                  contentPadding: const EdgeInsets.all(4),
                  focusedBorder: const OutlineInputBorder(
                    borderRadius: BorderRadius.all(Radius.circular(2)),
                    borderSide: BorderSide(color: Colors.white54),
                  ),
                ),
              ),
            ),
          if (crop != null)
            Positioned(
              right: math
                  .max(6, box.maxWidth - shown.left - crop.right)
                  .clamp(6, math.max(6.0, box.maxWidth - 206))
                  .toDouble(),
              top:
                  (shown.top + crop.bottom + 8 <= box.maxHeight - 34
                          ? shown.top + crop.bottom + 8
                          : shown.top + crop.bottom - 43)
                      .clamp(4.0, math.max(4.0, box.maxHeight - 36)),
              child: Material(
                elevation: 4,
                color: gray(55),
                borderRadius: BorderRadius.circular(5),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(width: 10),
                    Text(
                      '${_crop!.width.round()} × ${_crop!.height.round()}',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(width: 5),
                    _editButton(
                      '取消裁剪',
                      Icons.close_rounded,
                      _cancelCrop,
                      side: 32,
                    ),
                    _editButton(
                      '应用裁剪',
                      Icons.check_rounded,
                      _applyCrop,
                      side: 32,
                      active: true,
                    ),
                  ],
                ),
              ),
            ),
          if (_palette && _tool != null) _settings(box.maxWidth),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (widget.mobileHome != null) return _mobileEditor(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _escape,
        if (_crop != null)
          const SingleActivator(LogicalKeyboardKey.enter): _applyCrop,
        if (_textAt == null) ...{
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () =>
              _history(),
          const SingleActivator(LogicalKeyboardKey.keyY, control: true): () =>
              _history(redo: true),
          const SingleActivator(
            LogicalKeyboardKey.keyZ,
            control: true,
            shift: true,
          ): () =>
              _history(redo: true),
          const SingleActivator(LogicalKeyboardKey.keyC, control: true): () =>
              _export(_ExportPhoto.copy),
        },
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
            _export(_ExportPhoto.save),
      },
      child: Focus(
        autofocus: true,
        focusNode: _canvasFocus,
        child: Scaffold(
          backgroundColor: const Color(0xff2e2e2e),
          body: Stack(
            fit: StackFit.expand,
            children: [
              Column(
                children: [
                  _toolbar(),
                  Expanded(
                    child: image != null
                        ? _canvas(image)
                        : Center(
                            child: _failed
                                ? const Text('无法编辑这张图片，请检查原文件')
                                : const SizedBox.square(
                                    dimension: 22,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                          ),
                  ),
                ],
              ),
              if (_message case final message?)
                Positioned(
                  bottom: 24,
                  left: 8,
                  right: 8,
                  child: IgnorePointer(
                    child: Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          child: Text(
                            message,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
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
