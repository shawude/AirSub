part of 'app.dart';

class _DraftFile {
  _DraftFile(this.path);
  final String path;
  late final name = p.basename(path);
  late final info = File(path).stat();
  bool get privateMedia => isPrivateMediaName(name);
  bool get video => isVideoName(name);
  bool get visual => video || isPhotoName(name);
}

class _AttachmentTray extends StatelessWidget {
  const _AttachmentTray({
    required this.files,
    required this.compact,
    required this.onRemove,
    required this.onPreview,
  });
  final List<_DraftFile> files;
  final bool compact;
  final ValueChanged<_DraftFile>? onRemove;
  final ValueChanged<_DraftFile>? onPreview;

  @override
  Widget build(BuildContext context) {
    // Group only for display. The send order remains the original drop order.
    final visuals = files.where((f) => f.visual).toList();
    final documents = files.where((f) => !f.visual).toList();
    final narrow = context.compact;
    final side = compact
        ? 42.0
        : narrow
        ? 56.0
        : 55.0;
    return Padding(
      key: const ValueKey('attachment-tray'),
      padding: EdgeInsets.symmetric(horizontal: narrow ? 12 : 26),
      child: AnimatedSize(
        duration: _duration(context, 145),
        alignment: Alignment.bottomLeft,
        curve: Curves.easeOutCubic,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (visuals.isNotEmpty)
              Row(
                children: [
                  Expanded(
                    child: _DraftLane(
                      key: const ValueKey('draft-media'),
                      files: visuals,
                      height: side + 13,
                      buildTile: (f) => _MediaTile(
                        file: f,
                        side: side,
                        onRemove: onRemove,
                        onPreview: onPreview,
                      ),
                    ),
                  ),
                  if (onPreview != null)
                    TextButton(
                      key: const ValueKey('review-media'),
                      onPressed: () => onPreview!(visuals.first),
                      child: Text('预览 (${visuals.length})'),
                    ),
                ],
              ),
            if (documents.isNotEmpty)
              _DraftLane(
                key: const ValueKey('draft-documents'),
                files: documents,
                height: narrow ? 39 : 34,
                buildTile: (f) => _FileChip(file: f, onRemove: onRemove),
              ),
          ],
        ),
      ),
    );
  }
}

class _DraftLane extends StatefulWidget {
  const _DraftLane({
    super.key,
    required this.files,
    required this.height,
    required this.buildTile,
  });
  final List<_DraftFile> files;
  final double height;
  final Widget Function(_DraftFile) buildTile;
  @override
  State<_DraftLane> createState() => _DraftLaneState();
}

class _DraftLaneState extends State<_DraftLane> {
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(_DraftLane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.files.length > oldWidget.files.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final end = _scroll.position.maxScrollExtent;
        if (MediaQuery.disableAnimationsOf(context)) {
          _scroll.jumpTo(end);
        } else {
          _scroll.animateTo(
            end,
            duration: const Duration(milliseconds: 190),
            curve: Curves.easeOutCubic,
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    return SizedBox(
      height: widget.height,
      child: Listener(
        onPointerSignal: (event) {
          if (event is! PointerScrollEvent ||
              event.scrollDelta.dy == 0 ||
              !_scroll.hasClients ||
              _scroll.position.maxScrollExtent == 0) {
            return;
          }
          WidgetsBinding.instance.pointerSignalResolver.register(event, (_) {
            if (_scroll.hasClients) {
              _scroll.position.pointerScroll(event.scrollDelta.dy);
            }
          });
        },
        child: ScrollConfiguration(
          behavior: behavior.copyWith(
            dragDevices: {...behavior.dragDevices, ui.PointerDeviceKind.mouse},
            scrollbars: false,
          ),
          child: Scrollbar(
            controller: _scroll,
            thickness: 2,
            child: ListView.builder(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              itemCount: widget.files.length,
              findChildIndexCallback: (key) {
                if (key is! ObjectKey || key.value is! _DraftFile) return null;
                final index = widget.files.indexOf(key.value! as _DraftFile);
                return index < 0 ? null : index;
              },
              itemBuilder: (ctx, index) {
                final file = widget.files[index];
                return _Arrival(
                  key: ObjectKey(file),
                  phase: file,
                  enter: true,
                  offset: const Offset(0, 4),
                  grow: true,
                  millis: 140,
                  child: widget.buildTile(file),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _RemoveDraft extends StatelessWidget {
  const _RemoveDraft(this.file, this.onRemove, {this.media = false});
  final _DraftFile file;
  final ValueChanged<_DraftFile>? onRemove;
  final bool media;

  @override
  Widget build(BuildContext context) {
    final target = context.compact ? 34.0 : 26.0;
    return IconButton(
      key: ValueKey('remove-attachment-${file.path}'),
      tooltip: '移除 ${file.name}',
      onPressed: onRemove == null ? null : () => onRemove!(file),
      constraints: BoxConstraints.tightFor(width: target, height: target),
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: media
          ? DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: gray(25),
                border: Border.all(
                  color: context.dark ? gray(78) : Colors.white,
                ),
              ),
              child: SizedBox.square(
                dimension: context.compact ? 20 : 18,
                child: const Icon(
                  Icons.close_rounded,
                  color: Colors.white,
                  size: 12,
                ),
              ),
            )
          : Icon(
              Icons.close_rounded,
              color: context.muted,
              size: context.compact ? 16 : 13,
            ),
    );
  }
}

class _MediaTile extends StatelessWidget {
  const _MediaTile({
    required this.file,
    required this.side,
    required this.onRemove,
    required this.onPreview,
  });
  final _DraftFile file;
  final double side;
  final ValueChanged<_DraftFile>? onRemove;
  final ValueChanged<_DraftFile>? onPreview;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(context.compact ? 8 : 5);
    return SizedBox(
      width: side + (context.compact ? 15 : 11),
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 8,
            width: side,
            height: side,
            child: Tooltip(
              message: file.name,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: context.surface,
                  borderRadius: radius,
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: context.ink.withValues(alpha: .15),
                    width: .8,
                  ),
                ),
                child: GestureDetector(
                  key: ValueKey('preview-draft-${file.path}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: onPreview == null ? null : () => onPreview!(file),
                  child: Semantics(
                    button: onPreview != null,
                    label: onPreview == null ? null : '预览 ${file.name}',
                    child: _MediaPreview(
                      key: ObjectKey(file),
                      path: file.path,
                      video: file.video,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 0,
            right: 0,
            child: _RemoveDraft(file, onRemove, media: true),
          ),
        ],
      ),
    );
  }
}

class _FileChip extends StatelessWidget {
  const _FileChip({required this.file, required this.onRemove});
  final _DraftFile file;
  final ValueChanged<_DraftFile>? onRemove;

  @override
  Widget build(BuildContext context) {
    final narrow = context.compact;
    return Padding(
      padding: const EdgeInsets.only(right: 7, top: 3, bottom: 3),
      child: Container(
        constraints: BoxConstraints(maxWidth: narrow ? 238 : 270),
        padding: const EdgeInsets.only(left: 9),
        decoration: BoxDecoration(
          color: context.surface,
          borderRadius: BorderRadius.circular(narrow ? 8 : 5),
          border: Border.all(color: context.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _FileSymbol(name: file.name, side: narrow ? 20 : 18),
            const SizedBox(width: 6),
            Flexible(
              child: Tooltip(
                message: file.name,
                child: Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: narrow ? 13 : 12, height: 1.2),
                ),
              ),
            ),
            FutureBuilder<FileStat>(
              future: file.info,
              builder: (_, snapshot) {
                final stat = snapshot.data;
                final label = stat == null
                    ? ''
                    : stat.type == FileSystemEntityType.file
                    ? formatSize(stat.size)
                    : '已失效';
                return Text(
                  label.isEmpty ? '' : ' · $label',
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 11,
                    color: context.muted,
                    fontFeatures: const [ui.FontFeature.tabularFigures()],
                  ),
                );
              },
            ),
            _RemoveDraft(file, onRemove),
          ],
        ),
      ),
    );
  }
}
