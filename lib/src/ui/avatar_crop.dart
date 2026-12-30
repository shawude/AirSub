part of 'app.dart';

class _AvatarCrop extends StatefulWidget {
  const _AvatarCrop(this.image, {required this.desktop});

  final ui.Image image;
  final bool desktop;

  static Future<Rect?> show(
    BuildContext context,
    ui.Image image, {
    required bool desktop,
  }) async {
    final route = DialogRoute<Rect>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: .7),
      builder: (_) => _AvatarCrop(image, desktop: desktop),
    );
    final crop = await Navigator.of(context, rootNavigator: true).push(route);
    // Keep the frame alive while the preview animates out, even on cancel.
    await route.completed;
    return crop;
  }

  @override
  State<_AvatarCrop> createState() => _AvatarCropState();
}

class _AvatarCropState extends State<_AvatarCrop> {
  late final _source = Size(
    widget.image.width.toDouble(),
    widget.image.height.toDouble(),
  );
  late final _initial = Rect.fromCenter(
    center: _source.center(Offset.zero),
    width: _source.shortestSide,
    height: _source.shortestSide,
  );
  late Rect _crop = _initial;
  double _zoom = 1;
  double _startZoom = 1;

  // Keep the same image pixel under the fingers. Coordinates are fractions
  // of the viewport so a window resize does not change the selected region.
  void _adjust(
    double zoom, {
    Offset from = const Offset(.5, .5),
    Offset to = const Offset(.5, .5),
  }) {
    final next = zoom.clamp(1.0, _maxAvatarZoom);
    final side = _source.shortestSide / next;
    final origin = _crop.topLeft + from * _crop.width - to * side;
    setState(() {
      _zoom = next;
      _crop = Rect.fromLTWH(
        origin.dx.clamp(0.0, _source.width - side),
        origin.dy.clamp(0.0, _source.height - side),
        side,
        side,
      );
    });
  }

  Widget _preview(double side) => MouseRegion(
    cursor: SystemMouseCursors.move,
    child: Listener(
      onPointerSignal: (event) {
        if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
        WidgetsBinding.instance.pointerSignalResolver.register(event, (_) {
          final focus = event.localPosition / side;
          _adjust(
            _zoom * math.exp(-event.scrollDelta.dy / 300),
            from: focus,
            to: focus,
          );
        });
      },
      child: GestureDetector(
        key: const ValueKey('avatar-crop'),
        behavior: HitTestBehavior.opaque,
        onScaleStart: (_) => _startZoom = _zoom,
        onScaleUpdate: (details) => _adjust(
          _startZoom * details.scale,
          from: (details.localFocalPoint - details.focalPointDelta) / side,
          to: details.localFocalPoint / side,
        ),
        child: Container(
          width: side,
          height: side,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: _avatarRadius(side),
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: _avatarRadius(side),
            border: Border.all(color: context.ink.withValues(alpha: .12)),
          ),
          child: CustomPaint(painter: _AvatarPainter(widget.image, _crop)),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final title = Row(
      children: [
        const Expanded(
          child: Text(
            '调整头像',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          ),
        ),
        TextButton(
          onPressed: _crop == _initial
              ? null
              : () => setState(() {
                  _zoom = 1;
                  _crop = _initial;
                }),
          child: const Text('重置'),
        ),
      ],
    );
    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 12),
        Text(
          widget.desktop ? '拖动调整位置，滚轮缩放' : '拖动调整位置，双指缩放',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: context.muted),
        ),
        Row(
          children: [
            IconButton(
              tooltip: '缩小',
              onPressed: _zoom > 1 ? () => _adjust(_zoom - .25) : null,
              icon: const Icon(Icons.remove_rounded),
            ),
            Expanded(
              child: Slider(
                min: 1,
                max: _maxAvatarZoom,
                value: _zoom,
                semanticFormatterCallback: (v) => '${(v * 100).round()}%',
                onChanged: _adjust,
              ),
            ),
            IconButton(
              tooltip: '放大',
              onPressed: _zoom < _maxAvatarZoom
                  ? () => _adjust(_zoom + .25)
                  : null,
              icon: const Icon(Icons.add_rounded),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: Wrap(
            spacing: 8,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, _crop),
                child: const Text('完成'),
              ),
            ],
          ),
        ),
      ],
    );
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width >= 540 && size.height < 500;
    return Dialog(
      constraints: BoxConstraints(maxWidth: landscape ? 640 : 408),
      insetPadding: const EdgeInsets.all(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        child: LayoutBuilder(
          builder: (_, bounds) {
            if (landscape) {
              return Row(
                children: [
                  _preview(math.min(bounds.maxWidth * .48, bounds.maxHeight)),
                  const SizedBox(width: 20),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(children: [title, controls]),
                    ),
                  ),
                ],
              );
            }
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  title,
                  const SizedBox(height: 8),
                  _preview(bounds.maxWidth),
                  controls,
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Use the same source rectangle and sampling for the preview and saved PNG.
class _AvatarPainter extends CustomPainter {
  const _AvatarPainter(this.image, this.crop);
  final ui.Image image;
  final Rect crop;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawImageRect(
    image,
    crop,
    Offset.zero & size,
    Paint()..filterQuality = FilterQuality.medium,
  );

  @override
  bool shouldRepaint(_AvatarPainter oldDelegate) =>
      image != oldDelegate.image || crop != oldDelegate.crop;
}
