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
  const _ChatPhoto(this.path);
  final String path;

  @override
  Future<_ChatPhoto> obtainKey(ImageConfiguration configuration) async => this;

  @override
  ImageStreamCompleter loadImage(_ChatPhoto key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: _photoBuffer(key.path, 3000).then((buffer) => decode(buffer)),
        scale: 1,
      );
}

/// Decode one small, still frame per visible attachment. Keep it out of Flutter's
/// shared image cache, which can outlive a discarded or private attachment.
class _MediaPreview extends StatefulWidget {
  const _MediaPreview({
    super.key,
    required this.path,
    required this.video,
    this.bubble = false,
    this.album = false,
  });
  final String path;
  final bool video, bubble, album;

  @override
  State<_MediaPreview> createState() => _MediaPreviewState();
}

class _MediaPreviewState extends State<_MediaPreview> {
  static Future<void>? _videos;
  ui.Image? _image;
  bool _failed = false;

  int _edge = 0;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_edge != 0) return;
    _edge = _imageEdge(
      widget.bubble
          ? 338
          : widget.album
          ? 218
          : 78,
      MediaQuery.devicePixelRatioOf(context),
    );
    if (widget.video) {
      final task = _videos?.then((_) => _load()) ?? _load();
      _videos = task;
      unawaited(
        task.whenComplete(() {
          if (identical(_videos, task)) _videos = null;
        }),
      );
    } else {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    if (!mounted) return;
    final path = widget.path;
    final log = context.findAncestorStateOfType<_Home>()?.c.systemLog;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      if (widget.video) {
        final bytes = await PlatformBridge.channel
            .invokeMethod<Uint8List>('videoThumbnail', {'path': path})
            .timeout(const Duration(seconds: 5));
        if (!mounted) return;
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
        buffer = await _photoBuffer(path, _edge);
      }
      if (!mounted) return;
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width, h = descriptor.height;
      if (!mounted || w < 1 || h < 1 || w * h > 120000000) return;
      final longest = _edge;
      codec = await descriptor.instantiateCodec(
        targetWidth: w > h ? math.min(longest, w) : null,
        targetHeight: h >= w ? math.min(longest, h) : null,
      );
      final image = (await codec.getNextFrame()).image;
      if (mounted) {
        setState(() => _image = image);
      } else {
        image.dispose();
      }
    } catch (error) {
      log?.failure(LogEvent.preview, error, warning: true, throttle: true);
      // A missing system codec does not make an ordinary file unsendable.
    } finally {
      if (mounted && _image == null) setState(() => _failed = true);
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
