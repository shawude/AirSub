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
    if (key == null || !_available(e)) return;
    final path = e.path!;
    if (!await File(path).exists()) {
      if (mounted) notice('文件已被移走或删除');
      return;
    }
    if (!_available(e)) return;
    if (key != c.chatKey) await _switchDevice(key);
    if (!_canAcceptFiles(key)) return;
    await receiveFiles([path]);
    inputFocus.requestFocus();
  }

  Future<bool> openMediaWindow(Entry e, {bool edit = false}) async {
    if (!_available(e)) return false;
    final items = c.messages
        .where((m) => !m.ephemeral && m.path != null && (m.picture || m.video))
        .toSet();
    if (!items.contains(e)) return false;
    final session = ++_viewerSession;
    _viewerItems = items;
    try {
      if (await PlatformBridge.accepted('openMediaWindow', {
        'session': session,
        'edit': edit,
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
    unawaited(
      PlatformBridge.call('closeMediaWindow').catchError((Object _) {}),
    );
  }

  void invalidateMedia(Entry entry) {
    if (!_viewerItems.contains(entry)) return;
    if (_viewerItems.length == 1) {
      closeMediaWindow();
      return;
    }
    _viewerItems.remove(entry);
    unawaited(
      PlatformBridge.call('discardMedia', {
        'session': _viewerSession,
        'id': entry.id,
      }).catchError((Object _) {
        if (mounted) closeMediaWindow();
      }),
    );
  }
}
