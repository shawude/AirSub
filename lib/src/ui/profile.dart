part of 'app.dart';

BorderRadius _avatarRadius(double side) => BorderRadius.circular(side * .22);

/// Messages, device details and settings use the same shape as the crop preview.
class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar({
    super.key,
    required this.bytes,
    required this.diameter,
    this.fallbackName,
  });

  final String? fallbackName;

  final Uint8List? bytes;
  final double diameter;

  Widget _original(BuildContext context) {
    // Preserve contrast for fine lines at chat size.
    final contrast = (4.8 / MediaQuery.devicePixelRatioOf(context)).clamp(
      1.0,
      4.5,
    );
    final bias = 255 * (1 - contrast);
    return ColorFiltered(
      colorFilter: ColorFilter.matrix(<double>[
        contrast,
        0,
        0,
        0,
        bias,
        0,
        contrast,
        0,
        0,
        bias,
        0,
        0,
        contrast,
        0,
        bias,
        0,
        0,
        0,
        1,
        0,
      ]),
      child: Image.asset(
        'assets/avatar.png',
        cacheWidth: _imageEdge(
          diameter,
          MediaQuery.devicePixelRatioOf(context),
          ceiling: 500,
        ),
        width: diameter,
        height: diameter,
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final image = bytes;
    final label = fallbackName?.trim();
    final initials =
        (image == null || image.isEmpty) && label != null && label.isNotEmpty;
    return Container(
      width: diameter,
      height: diameter,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: _avatarRadius(diameter),
        color: initials
            ? Color.alphaBlend(
                context.ink.withValues(alpha: .08),
                context.paper,
              )
            : Colors.white,
        border: Border.all(color: context.line, width: .6),
      ),
      alignment: Alignment.center,
      child: initials
          ? ExcludeSemantics(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label.characters.first,
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    fontSize: diameter * .46,
                    color: context.ink,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            )
          : image == null || image.isEmpty
          ? _original(context)
          : Image.memory(
              image,
              width: diameter,
              height: diameter,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
              excludeFromSemantics: true,
              errorBuilder: (ctx, error, stack) => _original(ctx),
            ),
    );
  }
}

const _avatarSide = 192;
const _maxAvatarZoom = 5.0;

/// Keep just the first frame, with enough detail to zoom a normal photo.
Future<ui.Image> _decodeAvatar(String path) async {
  final size = await File(path).length();
  if (size == 0) throw const FormatException('图片为空，请重新选择。');
  if (size > 16 * 1024 * 1024) {
    throw const FormatException('请使用不超过 16 MB 的图片。');
  }
  final buffer = await ui.ImmutableBuffer.fromFilePath(path);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final w = descriptor.width, h = descriptor.height;
    if (w <= 0 || h <= 0 || math.max(w, h) > 16384 || w * h > 50000000) {
      throw const FormatException('图片尺寸不合适，请缩小后重试。');
    }
    final longest = math.max(w, h);
    final scale = math.min(1.0, _avatarSide * _maxAvatarZoom / math.min(w, h));
    final target = math.min(4096, (longest * scale).round());
    codec = await descriptor.instantiateCodec(
      targetWidth: w >= h ? target : null,
      targetHeight: h > w ? target : null,
    );
    return (await codec.getNextFrame()).image;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

/// Only this metadata-free square ever reaches the transfer controller.
Future<Uint8List> _avatarPng(ui.Image frame, Rect crop) async {
  ui.Image? thumbnail;
  ui.Picture? picture;
  try {
    final recorder = ui.PictureRecorder();
    final painter = _AvatarPainter(frame, crop);
    painter.paint(ui.Canvas(recorder), Size.square(_avatarSide.toDouble()));
    picture = recorder.endRecording();
    thumbnail = await picture.toImage(_avatarSide, _avatarSide);
    final png = await thumbnail.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) throw const FormatException('无法生成头像，请更换图片。');
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } finally {
    thumbnail?.dispose();
    picture?.dispose();
  }
}

class _ProfileEditor extends StatefulWidget {
  const _ProfileEditor({
    required this.controller,
    required this.onNickname,
    required this.onAvatar,
    required this.onPicking,
  });

  final TransferController controller;
  final ValueChanged<String> onNickname;
  final ValueChanged<Uint8List?> onAvatar;
  final ValueChanged<bool> onPicking;

  @override
  State<_ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<_ProfileEditor> {
  late final _nickname = TextEditingController(
    text: widget.controller.nickname,
  );
  late Uint8List? _avatar = widget.controller.avatar;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _nickname.dispose();
    super.dispose();
  }

  void _preview(Uint8List? photo) {
    setState(() {
      _avatar = photo;
      _error = null;
    });
    widget.onAvatar(photo);
  }

  Future<void> _pick() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    widget.onPicking(true);
    final client = widget.controller;
    var files = const <String>[];
    ui.Image? frame;
    try {
      files = await PlatformBridge.chooseFiles(client.systemLog, avatar: true);
      if (!mounted || files.isEmpty) return;
      if (files.length != 1) throw const FormatException('请选择一张图片作为头像。');
      frame = await _decodeAvatar(files.single);
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      final crop = await _AvatarCrop.show(
        context,
        frame,
        desktop: client.desktop,
      );
      if (!mounted || crop == null) return;
      final thumbnail = await _avatarPng(frame, crop);
      if (mounted) _preview(thumbnail);
    } on FormatException catch (e) {
      client.systemLog.failure(LogEvent.pickAvatar, e, warning: true);
      _error = e.message;
    } on PlatformException {
      _error = '无法选择图片，请重试。';
    } catch (error) {
      client.systemLog.failure(LogEvent.pickAvatar, error);
      _error = '无法读取图片，请选择有效的 PNG 或 JPEG 图片。';
    } finally {
      frame?.dispose();
      await discardPickerFiles(files, client.home);
      if (mounted) {
        setState(() => _busy = false);
        widget.onPicking(false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            InkWell(
              onTap: _busy ? null : _pick,
              excludeFromSemantics: true,
              canRequestFocus: false,
              borderRadius: _avatarRadius(64),
              child: ProfileAvatar(bytes: _avatar, diameter: 64),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Wrap(
                spacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton(
                    key: const ValueKey('profile-pick'),
                    onPressed: _busy ? null : _pick,
                    child: Text(_busy ? '正在处理…' : '更换头像'),
                  ),
                  if (_avatar != null)
                    TextButton(
                      onPressed: _busy ? null : () => _preview(null),
                      child: const Text('恢复默认'),
                    ),
                ],
              ),
            ),
          ],
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(
              liveRegion: true,
              child: Text(
                _error!,
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          ),
        if (_error != null) LogExportButton(log: widget.controller.systemLog),
        const SizedBox(height: 18),
        TextFormField(
          key: const ValueKey('profile-nickname'),
          controller: _nickname,
          onChanged: widget.onNickname,
          maxLength: 24,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            labelText: '昵称',
            hintText: widget.controller.deviceName,
            floatingLabelBehavior: FloatingLabelBehavior.always,
            counterText: '',
            helperText: '留空使用本机设备名',
            suffixIcon: ValueListenableBuilder(
              valueListenable: _nickname,
              builder: (_, value, _) => value.text.isEmpty
                  ? const SizedBox.shrink()
                  : IconButton(
                      tooltip: '恢复设备名',
                      onPressed: () {
                        _nickname.clear();
                        widget.onNickname('');
                      },
                      icon: const Icon(Icons.restore_rounded, size: 20),
                    ),
            ),
          ),
        ),
      ],
    );
  }
}
