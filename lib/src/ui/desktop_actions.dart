part of 'app.dart';

/// The cursor is in global coordinates, which include any custom title bar.
class _DesktopMenuPanel extends StatelessWidget {
  const _DesktopMenuPanel({
    required this.at,
    required this.items,
    required this.choose,
    this.autofocus = false,
  });

  final Offset at;
  final List<BubbleAction> items;
  final ValueChanged<String> choose;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    return CustomSingleChildLayout(
      delegate: _MenuPosition(overlay.globalToLocal(at)),
      child: Material(
        key: const ValueKey('desktop-menu'),
        elevation: 7,
        shadowColor: Colors.black54,
        color: context.dark ? gray(36) : Colors.white,
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: context.ink.withValues(alpha: .11)),
        ),
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final item in items) ...[
                if (item != items.first && (item.danger || item.separate))
                  Divider(height: 9, thickness: 1, color: context.line),
                _row(context, item),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, BubbleAction item) {
    final color = item.danger
        ? (context.dark ? const Color(0xffff6461) : const Color(0xffc42b1c))
        : context.ink;
    return InkWell(
      key: ValueKey('context-${item.value}'),
      autofocus: autofocus && item == items.first,
      mouseCursor: SystemMouseCursors.basic,
      hoverColor: context.ink.withValues(alpha: .085),
      focusColor: context.ink.withValues(alpha: .08),
      splashFactory: NoSplash.splashFactory,
      borderRadius: BorderRadius.circular(5),
      onTap: () => choose(item.value),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 33),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            children: [
              Icon(item.icon, size: 16, color: color.withValues(alpha: .89)),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  item.label,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.35,
                    color: color,
                    letterSpacing: 0,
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

class _MenuPosition extends SingleChildLayoutDelegate {
  const _MenuPosition(this.at);
  final Offset at;
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxHeight: math.max(0, constraints.maxHeight - 16),
      ).tighten(width: math.min(183, math.max(0, constraints.maxWidth - 16)));

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    double place(double origin, double full, double menu) {
      final end = math.max(8.0, full - menu - 8);
      if (origin + 2 <= end) return math.max(8, origin + 2);
      if (origin - menu - 2 >= 8) return math.min(end, origin - menu - 2);
      // Neither side fits. Favor the side with more space so that the
      // closest menu edge stays near the pointer.
      return origin <= full / 2 ? end : 8;
    }

    return Offset(
      place(at.dx, size.width, childSize.width),
      place(at.dy, size.height, childSize.height),
    );
  }

  @override
  bool shouldRelayout(_MenuPosition oldDelegate) => at != oldDelegate.at;
}

class _AttachmentPan extends PanGestureRecognizer {
  _AttachmentPan()
    : super(supportedDevices: const {ui.PointerDeviceKind.mouse});
  late int pointer;

  @override
  bool hasSufficientGlobalDistanceToAccept(
    ui.PointerDeviceKind kind,
    double? slop,
  ) => globalDistanceMoved.abs() >= 4;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    pointer = event.pointer;
    super.addAllowedPointer(event);
  }
}

extension _DesktopActions on _Home {
  bool get _windows => c.desktop && Platform.isWindows;

  bool _available(Entry e) =>
      mounted &&
      !e.ephemeral &&
      e.fileName != null &&
      e.path != null &&
      c.messages.contains(e) &&
      !c.clearing &&
      !c.switching;

  Widget dragSource(Entry e, Widget child) {
    if (!_windows ||
        selecting ||
        e.ephemeral ||
        e.path == null ||
        e.fileName == null) {
      return child;
    }
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      gestures: {
        _AttachmentPan: GestureRecognizerFactoryWithHandlers<_AttachmentPan>(
          _AttachmentPan.new,
          (g) => g.onStart = (_) {
            // OLE consumes button-up. End Flutter's gesture before the shell
            // takes over so releasing outside the window cannot fire a tap.
            GestureBinding.instance.cancelPointer(g.pointer);
            unawaited(fileAction(e, 'dragFile'));
          },
        ),
      },
      child: child,
    );
  }

  Future<void> fileAction(Entry e, String method) async {
    if (!_available(e)) return;
    try {
      final path = e.path!;
      if (!await File(path).exists()) {
        if (mounted) notice('文件已被移走或删除');
        return;
      }
      if (!_available(e) || path != e.path) return;
      final success = await PlatformBridge.accepted(method, {
        'path': path,
        'image': e.picture,
      });
      if (!mounted) return;
      if (method == 'copyAttachment') {
        notice(success ? '已复制' : '无法复制文件');
      }
    } on PlatformException catch (error) {
      if (mounted && error.code != 'busy') notice('无法完成操作，请检查文件是否可用');
    } on MissingPluginException {
      if (mounted) notice('当前系统不支持此操作');
    }
  }

  Future<void> forwardAttachment(Entry e) async {
    if (!_available(e)) return;
    final chats = [
      for (final room in c.groups) (room.key, room.name, Icons.group_outlined),
      for (final peer in c.link.pairedDevices)
        (peer.key, peer.name, Icons.devices_outlined),
    ];
    final key = await showDialog<String>(
      context: context,
      builder: (ctx) {
        _viewRoutes[e] = ModalRoute.of(ctx)!;
        return SimpleDialog(
          title: const Text('转发到'),
          children: [
            for (final chat in chats)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, chat.$1),
                child: Row(
                  children: [
                    Icon(chat.$3, size: 20),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        chat.$2,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 10, 24, 4),
              child: Text('选择后添加到输入框，确认后发送。', style: TextStyle(fontSize: 12)),
            ),
          ],
        );
      },
    );
    _viewRoutes.remove(e);
    if (key != null) await _forwardTo(e, key);
  }

  Future<void> _forwardTo(Entry e, String key) async {
    if (!_available(e)) return;
    final path = e.path!;
    if (!await File(path).exists()) {
      if (mounted) notice('文件已被移走或删除');
      return;
    }
    if (!_available(e) || path != e.path) return;
    if (key != c.chatKey) await _switchDevice(key);
    if (!_canAcceptFiles(key)) return;
    if (page != 0 || searching || selecting) navigate(0);
    await receiveFiles([path]);
    inputFocus.requestFocus();
  }

  Future<bool> openMediaWindow(Entry e, {bool edit = false}) async {
    if (!_available(e)) return false;
    if (edit && e.picture) return openPhotoEditor(e, 0);
    final items = c.messages
        .where((m) => !m.ephemeral && m.path != null && (m.picture || m.video))
        .toSet();
    if (!items.contains(e)) return false;
    final session = ++_viewerSession;
    _viewerItems = items;
    try {
      if (await MediaWindows.accepted('openMediaWindow', {
        'session': session,
        'id': e.id,
        'items': [
          for (final m in items)
            {
              'id': m.id,
              'path': m.path!,
              'name': m.fileName!,
              'video': m.video,
            },
        ],
      })) {
        return true;
      }
    } on MissingPluginException {
      // Old desktop hosts retain the in-app viewer.
    } on PlatformException {
      // A failed native window creation should not block opening a photo.
    }
    if (_viewerSession == session) _viewerItems = {};
    return false;
  }

  void closeMediaWindow() {
    if (_viewerItems.isEmpty) return;
    _viewerItems = {};
    unawaited(MediaWindows.send('closeMediaWindow').catchError((Object _) {}));
  }

  void invalidateMedia(Entry entry) {
    closeEditorsFor((source) => identical(source, entry));
    if (!_viewerItems.contains(entry)) return;
    if (_viewerItems.length == 1) {
      closeMediaWindow();
      return;
    }
    _viewerItems.remove(entry);
    unawaited(
      MediaWindows.send('discardMedia', {
        'session': _viewerSession,
        'id': entry.id,
      }).catchError((Object _) {
        if (mounted) closeMediaWindow();
      }),
    );
  }

  void closeEditorsFor(bool Function(Entry) shouldClose) {
    for (final pair in _photoEditors.entries.toList()) {
      if (!shouldClose(pair.value)) continue;
      _photoEditors.remove(pair.key);
      unawaited(
        MediaWindows.send('closePhotoEditor', {
          'session': pair.key,
        }).catchError((Object _) {}),
      );
    }
  }

  Future<bool> openPhotoEditor(Entry source, int turns) async {
    if (!mounted ||
        source.ephemeral ||
        !source.picture ||
        source.path == null ||
        c.clearing ||
        !_windows) {
      return false;
    }
    final current = _photoEditors.entries
        .where((p) => identical(p.value, source))
        .firstOrNull;
    final session = current?.key ?? ++_nextEditor;
    _photoEditors[session] = source;
    try {
      final opened = await MediaWindows.accepted('openPhotoEditor', {
        'session': session,
        'edit': true,
        'turns': turns % 4,
        'id': source.id,
        'path': source.path!,
        'name': source.fileName!,
      });
      if (opened) return true;
    } on PlatformException {
      // The original photo remains available in the viewer.
    } on MissingPluginException {
      // Older hosts do not provide an editor.
    }
    _photoEditors.remove(session);
    return false;
  }

  Future<Object?> _mediaMessage(MethodCall call) async {
    if (!mounted) return null;
    if (call.method == 'editorClosed') {
      _photoEditors.remove(call.arguments);
      return null;
    }
    if (call.method == 'viewerClosed') {
      if (call.arguments == _viewerSession) _viewerItems.clear();
      return null;
    }
    if (!mounted || !c.desktop || c.clearing || call.arguments is! Map) {
      return false;
    }
    final args = call.arguments as Map;
    final session = args['session'];
    if (call.method == 'requestEditor') {
      if (session != _viewerSession) return false;
      final source = _viewerItems.where((e) => e.id == args['id']).firstOrNull;
      if (source == null || !source.picture || source.ephemeral) return false;
      final opened = await openPhotoEditor(source, args['turns'] as int? ?? 0);
      if (!opened && mounted) notice('无法打开编辑窗口');
      return opened;
    }
    final source = _photoEditors[session];
    if (source == null || !source.picture || source.ephemeral) return false;
    final chats = [
      for (final room in c.groups)
        {'key': room.key, 'name': room.name, 'group': true},
      for (final peer in c.link.pairedDevices)
        {'key': peer.key, 'name': peer.name, 'group': false},
    ];
    if (call.method == 'editorTargets') return chats;
    if (args case {'target': String target, 'png': Uint8List png}) {
      if (!chats.any((row) => row['key'] == target) ||
          choosing ||
          _submitting ||
          c.switching ||
          ModalRoute.of(context)?.isCurrent != true ||
          (c.burnMode &&
              target != c.chatKey &&
              (editor.text.isNotEmpty || sharedFiles.isNotEmpty))) {
        return false;
      }
      if (target != c.chatKey) await _switchDevice(target);
      if (!_canAcceptFiles(target) || _photoEditors[session] != source) {
        return false;
      }
      final home = c.home;
      final draft = await stageEditedPhoto(home, png);
      if (!_canAcceptFiles(target) || _photoEditors[session] != source) {
        await discardPickerFiles([draft], home);
        return false;
      }
      await receiveFiles([draft]);
      if (mounted) {
        await PlatformBridge.call('activateChat');
        if (mounted) inputFocus.requestFocus();
      }
      return true;
    }
    return false;
  }
}
