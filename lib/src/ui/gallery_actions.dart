part of 'app.dart';

enum _GalleryAction {
  more,
  forward,
  share,
  favorite,
  qr,
  save,
  edit,
  locate,
  grid,
  export,
  reply,
  info,
}

typedef _GalleryChoice = ({_GalleryAction action, String? target});

extension _ChatGallery on _MediaGalleryState {
  _Home get _home => widget.home;

  Widget _chatViewer(BuildContext context) {
    final entry = _current.owner as Entry;
    final progress = (_pull / 300).clamp(0.0, 1.0);
    final motion = _dragging ? Duration.zero : _duration(context, 170);
    final allowed = !_zoomed && !_opening;
    void reset() => _update(() {
      _dragging = false;
      _pull = 0;
    });
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedContainer(
              duration: motion,
              color: Colors.black.withValues(alpha: 1 - progress * .85),
            ),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPress: () => _runAction(_GalleryAction.more),
              onVerticalDragUpdate: !allowed
                  ? null
                  : (d) {
                      if (_pull == 0 && d.delta.dy <= 0) return;
                      _update(() {
                        _dragging = true;
                        _pull = math.max(0, _pull + d.delta.dy);
                      });
                    },
              onVerticalDragCancel: reset,
              onVerticalDragEnd: !allowed
                  ? null
                  : (d) {
                      if (_pull > 96 ||
                          _pull > 16 && (d.primaryVelocity ?? 0) > 750) {
                        Navigator.pop(context);
                      } else {
                        reset();
                      }
                    },
              child: AnimatedContainer(
                duration: motion,
                curve: Curves.easeOutCubic,
                transformAlignment: Alignment.center,
                transform: Matrix4.identity()
                  ..translateByDouble(0, _pull, 0, 1)
                  ..scaleByDouble(1 - .24 * progress, 1 - .24 * progress, 1, 1),
                child: _pager(),
              ),
            ),
            IgnorePointer(
              ignoring: _dragging || !_controls,
              child: AnimatedOpacity(
                duration: _duration(context, 150),
                opacity: _dragging || !_controls ? 0 : 1,
                child: SafeArea(
                  minimum: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          _glass(
                            child: const CloseButton(color: Colors.white),
                            size: 34,
                          ),
                          if (_items.length > 1)
                            Expanded(
                              child: Center(
                                child: DecoratedBox(
                                  decoration: _frost,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 5,
                                    ),
                                    child: Text(
                                      '${_index + 1} / ${_items.length}',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        fontFeatures: [
                                          ui.FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          const SizedBox(width: 46),
                        ],
                      ),
                      const Spacer(),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: _actionBar(entry),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  BoxDecoration get _frost => BoxDecoration(
    color: const Color(0xb3434345),
    borderRadius: BorderRadius.circular(40),
    border: Border.all(color: Colors.white.withValues(alpha: .11), width: .7),
  );

  Widget _glass({required Widget child, double size = 36}) => SizedBox.square(
    dimension: 46,
    child: Center(
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(width: size, height: size, decoration: _frost),
          child,
        ],
      ),
    ),
  );

  Widget _actionBar(Entry e) {
    Widget button(_GalleryAction action, String label, IconData icon) => _glass(
      child: IconButton(
        key: ValueKey('gallery-${action.name}'),
        tooltip: label,
        padding: EdgeInsets.zero,
        color: Colors.white,
        icon: Icon(icon, size: 21),
        onPressed: () => _runAction(action),
      ),
    );
    final size = e.size > 0 ? formatSize(e.size) : '';
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 4),
              child: e.video
                  ? (size.isEmpty
                        ? const SizedBox.shrink()
                        : DecoratedBox(
                            decoration: _frost,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 7,
                              ),
                              child: Text(
                                size,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ))
                  : TextButton(
                      key: const ValueKey('gallery-original'),
                      onPressed: () {
                        final show = !_detail;
                        _update(() => _detail = show);
                        _photoKey.currentState?.detail(show);
                      },
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(48, 46),
                      ),
                      child: DecoratedBox(
                        decoration: _frost,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 13,
                            vertical: 8,
                          ),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _detail ? '适应屏幕' : '查看原图 $size'.trim(),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ),
        button(
          _GalleryAction.forward,
          '转发',
          _ios ? Icons.ios_share_rounded : Icons.shortcut_rounded,
        ),
        button(
          _GalleryAction.save,
          e.video ? '保存视频' : '保存图片',
          Icons.save_alt_rounded,
        ),
        button(_GalleryAction.grid, '此聊天的全部图片与视频', Icons.grid_view_rounded),
        button(_GalleryAction.more, '更多', Icons.more_horiz_rounded),
      ],
    );
  }

  Future<void> _runAction(_GalleryAction action) async {
    final source = _current;
    final entry = source.owner as Entry;
    if (_opening || !_home._available(entry)) return;
    _opening = true;
    bool active() =>
        mounted &&
        _current == source &&
        _home._available(entry) &&
        entry.path == source.path;
    try {
      final playing = _InlineVideoState._players[entry];
      if (playing != null && playing.playing) await playing.toggle();
      if (!mounted || !active()) return;
      String? target;
      if (action == _GalleryAction.more) {
        HapticFeedback.selectionClick();
        final result = await _mediaSheet(context, _home, entry);
        if (result == null || !mounted || !active()) return;
        action = result.action;
        target = result.target;
      }
      if (!mounted) return;
      switch (action) {
        case _GalleryAction.more:
          return;
        case _GalleryAction.forward:
          target ??= await _pickRecipient(context, _home);
          if (!mounted || target == null || !active()) return;
          final home = _home;
          Navigator.pop(context);
          await home._forwardTo(entry, target);
        case _GalleryAction.reply:
          final home = _home;
          Navigator.pop(context);
          await home.performAction(entry, 'reply');
        case _GalleryAction.favorite:
          await _home.c.favorite(entry);
          if (active()) _feedback(entry.star ? '已收藏' : '已取消收藏');
        case _GalleryAction.grid:
          final item = await Navigator.of(context).push<_GalleryItem>(
            MaterialPageRoute(
              builder: (_) => _ChatMediaGrid(
                items: List.of(_items),
                current: source,
                home: _home,
              ),
            ),
          );
          if (active() && item != null) _jump(item);
        case _GalleryAction.save:
          if (await _saveMediaCopy(
                _home,
                entry.path!,
                entry.fileName!,
                entry.video,
              ) &&
              active()) {
            _feedback(entry.video ? '视频已保存' : '图片已保存');
          }
        case _GalleryAction.export:
          if (await PlatformBridge.saveFile(
                _home.c.systemLog,
                entry.path!,
                entry.fileName!,
              ) &&
              active()) {
            _feedback('文件已保存');
          }
        case _GalleryAction.share:
          await PlatformBridge.accepted('shareChatMedia', {
            'path': entry.path!,
          });
        case _GalleryAction.edit:
          if (!entry.picture) return;
          final success = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              fullscreenDialog: true,
              builder: (_) => _PhotoEditor(
                frame: _home.c.frame,
                session: 0,
                turns: 0,
                item: (
                  id: entry.id,
                  name: entry.fileName!,
                  path: entry.path!,
                  video: false,
                ),
                mobileHome: _home,
              ),
            ),
          );
          if (success == true && active()) _feedback('已保存编辑副本');
        case _GalleryAction.locate:
          final home = _home;
          Navigator.pop(context);
          await home._locateMedia(entry);
        case _GalleryAction.qr:
          final result = await PlatformBridge.channel.invokeMethod<String>(
            'readChatQr',
            {'path': source.path},
          );
          if (!active()) return;
          if (result == null || result.isEmpty) {
            _feedback('未识别到二维码');
            return;
          }
          await _info('二维码内容', result, copy: true);
        case _GalleryAction.info:
          await _info(
            '文件信息',
            '${source.name}\n${formatSize(entry.size)}\n${fullTimestamp(entry.date)}',
          );
      }
    } on PlatformException catch (e) {
      if (active() && e.code != 'busy') _feedback('操作失败，请检查文件或系统权限');
    } catch (_) {
      if (active()) _feedback('暂时无法完成操作，请稍后重试');
    } finally {
      _opening = false;
    }
  }

  Future<void> _info(String title, String text, {bool copy = false}) =>
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: SelectableText(text)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
            if (copy)
              TextButton(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: text));
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) _feedback('已复制');
                },
                child: const Text('复制'),
              ),
          ],
        ),
      );

  void _feedback(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(20, 6, 20, 72),
        ),
      );
  }
}

Future<bool> _saveMediaCopy(
  _Home home,
  String path,
  String name,
  bool video,
) async {
  final saved = await PlatformBridge.accepted('saveChatMedia', {
    'path': path,
    'video': video,
  });
  if (saved || !home.mounted) return saved;
  return PlatformBridge.saveFile(home.c.systemLog, path, name);
}
