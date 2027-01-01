part of 'app.dart';

// Camera JPEGs and HEIFs may carry a wide-gamut profile or an HDR gain map.
// Use the same SDR conversion for the draft, chat bubble and zoomed picture.
// Animated GIF/WebP and other platforms retain their normal Flutter codecs.
Future<ui.ImmutableBuffer> _photoBuffer(String path, int edge) async {
  if (Platform.isAndroid &&
      const {
        '.jpg',
        '.jpeg',
        '.jpe',
        '.jfif',
        '.heic',
        '.heif',
        '.avif',
      }.contains(p.extension(path).toLowerCase())) {
    try {
      final preview = await PlatformBridge.channel.invokeMethod<Uint8List>(
        'photoPreview',
        {'path': path, 'edge': edge},
      );
      if (preview != null && preview.isNotEmpty) {
        return await ui.ImmutableBuffer.fromUint8List(preview);
      }
    } on PlatformException {
      // Keep the ordinary decoder as a fallback for unsupported codecs.
    } on MissingPluginException {
      // Older hosts can still display standard photos.
    }
  }
  return ui.ImmutableBuffer.fromFilePath(path);
}

class _ChatPhoto extends ImageProvider<_ChatPhoto> {
  const _ChatPhoto(this.path, this.edge);
  final String path;
  final int edge;

  @override
  Future<_ChatPhoto> obtainKey(ImageConfiguration configuration) async => this;

  @override
  ImageStreamCompleter loadImage(_ChatPhoto key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: _photoBuffer(
          key.path,
          key.edge,
        ).then((buffer) => decode(buffer)),
        scale: 1,
      );
}

/// Decode one small, still frame per visible attachment. Keep it out of Flutter's
/// shared image cache, which can outlive a discarded or private attachment.
class _MediaPreview extends StatelessWidget {
  const _MediaPreview({
    super.key,
    required this.path,
    required this.video,
    this.bubble = false,
    this.album = false,
    this.decodeSize,
  });
  final String path;
  final bool video, bubble, album;
  // Animated album tiles provide the bounds of both endpoints.
  final Size? decodeSize;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // Screenshots need spare samples for fine text, especially at 100% DPI.
    // Keep the native and Flutter decoders out of per-pixel resize steps.
    final scale = math.max(album ? 2.0 : 1.5, dpr * 1.25);
    double pixels(double side) =>
        ((side.clamp(1.0, 1280.0) * scale / 32).ceil() * 32)
            .clamp(64, 1280)
            .toDouble();
    Widget frame(Size box) => _ThumbnailFrame(
      key: ValueKey((path, video)),
      path: path,
      video: video,
      bubble: bubble,
      target: Size(pixels(box.width), pixels(box.height)),
    );
    if (decodeSize case final size?) return frame(size);
    return LayoutBuilder(builder: (_, box) => frame(box.biggest));
  }
}

class _ThumbnailFrame extends StatefulWidget {
  const _ThumbnailFrame({
    required super.key,
    required this.path,
    required this.video,
    required this.bubble,
    required this.target,
  });

  final String path;
  final bool video, bubble;
  final Size target;

  @override
  State<_ThumbnailFrame> createState() => _ThumbnailFrameState();
}

class _ThumbnailFrameState extends State<_ThumbnailFrame> {
  static Future<void>? _videos;
  ui.Image? _image;
  bool _failed = false;
  int _generation = 0;
  late Size _requested;

  @override
  void initState() {
    super.initState();
    _request();
  }

  @override
  void didUpdateWidget(_ThumbnailFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.target;
    if (next == oldWidget.target && widget.bubble == oldWidget.bubble) return;
    // Keep a slightly larger frame while a window is being resized.
    if (widget.bubble == oldWidget.bubble &&
        next.width <= _requested.width &&
        next.height <= _requested.height &&
        next.longestSide * 2 > _requested.longestSide) {
      return;
    }
    _request();
  }

  void _request() {
    _requested = widget.target;
    final generation = ++_generation;
    if (widget.video) {
      final task = _videos?.then((_) => _load(generation)) ?? _load(generation);
      _videos = task;
      unawaited(
        task.whenComplete(() {
          if (identical(_videos, task)) _videos = null;
        }),
      );
    } else {
      unawaited(_load(generation));
    }
  }

  Future<void> _load(int generation) async {
    bool current() => mounted && generation == _generation;
    if (!current()) return;
    final path = widget.path;
    final target = _requested;
    // The native SDR decoder and video host limit the longest edge before
    // we know the aspect ratio. Allow enough for a portrait cropped square.
    final edge = math.min(
      1280,
      (target.longestSide * (widget.bubble ? 1.5 : 2.5)).ceil(),
    );
    final log = context.findAncestorStateOfType<_Home>()?.c.systemLog;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      if (widget.video) {
        final bytes = await PlatformBridge.channel
            .invokeMethod<Uint8List>('videoThumbnail', {
              'path': path,
              'edge': edge,
            })
            .timeout(const Duration(seconds: 5));
        if (!current()) return;
        if (bytes == null || bytes.isEmpty) {
          log?.record(
            LogEvent.preview,
            code: LogCode.unavailable,
            level: LogLevel.warning,
            throttle: true,
          );
          return;
        }
        buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      } else {
        buffer = await _photoBuffer(path, edge);
      }
      if (!current()) return;
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width, h = descriptor.height;
      if (!current() || w < 1 || h < 1 || w * h > 120000000) return;
      // BoxFit.cover must fill both axes. Sizing by the long edge alone
      // leaves too few pixels across the crop of a tall screenshot.
      final box = widget.bubble
          ? applyBoxFit(
              BoxFit.contain,
              Size((w / h).clamp(.60, 2.35), 1),
              target,
            ).destination
          : target;
      final cover = math.max(box.width / w, box.height / h);
      final budget = widget.bubble ? 1024 * 1024 : 768 * 768;
      final scale = math.min(cover, math.sqrt(budget / (w * h)));
      final longest = math.min(1280, (math.max(w, h) * scale).ceil());
      codec = await descriptor.instantiateCodec(
        targetWidth: w > h ? math.min(longest, w) : null,
        targetHeight: h >= w ? math.min(longest, h) : null,
      );
      if (!current()) return;
      final image = (await codec.getNextFrame()).image;
      if (current()) {
        _image?.dispose();
        setState(() => _image = image);
      } else {
        image.dispose();
      }
    } catch (error) {
      log?.failure(LogEvent.preview, error, warning: true, throttle: true);
      // A missing system codec does not make an ordinary file unsendable.
    } finally {
      if (current() && _image == null) setState(() => _failed = true);
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    final video = widget.video;
    final content = Stack(
      fit: StackFit.expand,
      children: [
        if (image != null)
          RawImage(
            key: ValueKey('thumbnail-${widget.path}'),
            image: image,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
          )
        else if (!video || !widget.bubble)
          Center(
            child: Icon(
              video
                  ? Icons.movie_outlined
                  : _failed
                  ? Icons.broken_image_outlined
                  : Icons.image_outlined,
              color: context.muted,
            ),
          ),
        if (video)
          Align(
            alignment: widget.bubble ? Alignment.center : Alignment.bottomLeft,
            child: Padding(
              padding: EdgeInsets.all(widget.bubble ? 0 : 5),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: .56),
                  shape: BoxShape.circle,
                ),
                child: Padding(
                  padding: EdgeInsets.all(widget.bubble ? 9 : 0),
                  child: Icon(
                    Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: widget.bubble ? 30 : 17,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    if (!widget.bubble) return content;
    final ratio = image != null
        ? image.width / image.height
        : video
        ? 16 / 9
        : 4 / 3;
    return AspectRatio(aspectRatio: ratio.clamp(.60, 2.35), child: content);
  }
}
