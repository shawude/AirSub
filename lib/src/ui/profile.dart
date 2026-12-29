part of 'app.dart';

/// The same circular preview is used in messages, device details and settings.
class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar({super.key, required this.bytes, required this.diameter});

  final Uint8List? bytes;
  final double diameter;

  Widget _original(BuildContext context) {
    // Keep the lettering and hand inside the circle, and retain the original
    // contrast compensation for the fine lines at chat size.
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
        width: diameter * .86,
        height: diameter * .86,
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final image = bytes;
    return Container(
      width: diameter,
      height: diameter,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white,
        border: Border.all(color: context.line, width: .6),
      ),
      alignment: Alignment.center,
      child: image == null || image.isEmpty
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

/// Decode only the first frame, crop the center and encode a metadata-free PNG.
/// Never give the original file or its path to the transfer controller.
Future<Uint8List> _avatarPng(String path) async {
  const side = 192;
  final size = await File(path).length();
  if (size == 0) throw const FormatException('图片为空，请重新选择。');
  if (size > 16 * 1024 * 1024) {
    throw const FormatException('请使用不超过 16 MB 的图片。');
  }
  final buffer = await ui.ImmutableBuffer.fromFilePath(path);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? frame, thumbnail;
  ui.Picture? picture;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final w = descriptor.width, h = descriptor.height;
    if (w <= 0 || h <= 0 || math.max(w, h) > 16384 || w * h > 50000000) {
      throw const FormatException('图片尺寸不合适，请缩小后重试。');
    }
    final target = math.min(math.min(w, h), side * 2);
    codec = await descriptor.instantiateCodec(
      targetWidth: w <= h ? target : null,
      targetHeight: h < w ? target : null,
    );
    frame = (await codec.getNextFrame()).image;
    final crop = math.min(frame.width, frame.height).toDouble();
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      frame,
      Rect.fromLTWH(
        (frame.width - crop) / 2,
        (frame.height - crop) / 2,
        crop,
        crop,
      ),
      Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble()),
      Paint()..filterQuality = FilterQuality.medium,
    );
    picture = recorder.endRecording();
    thumbnail = await picture.toImage(side, side);
    final png = await thumbnail.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) throw const FormatException('无法生成头像，请更换图片。');
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } finally {
    thumbnail?.dispose();
    picture?.dispose();
    frame?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

// Android's picker creates one private cache subdirectory per selected URI.
// Do not touch the user's source file or another selection's directory.
Future<void> _discardAvatarPicks(List<String> paths, Directory home) async {
  if (!Platform.isAndroid) return;
  final roots = {
    p.join(Directory.systemTemp.path, 'airsub-picks'),
    p.join(home.parent.parent.path, 'cache', 'airsub-picks'),
  };
  for (final path in paths) {
    final file = File(p.normalize(path));
    if (!roots.contains(file.parent.parent.path)) continue;
    try {
      await file.delete();
      await file.parent.delete();
    } on FileSystemException {
      // Android can evict staged files at any time.
    }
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
    final home = widget.controller.home;
    var files = const <String>[];
    try {
      files = await PlatformBridge.paths('pickFiles', {'images': true});
      if (!mounted || files.isEmpty) return;
      if (files.length != 1) throw const FormatException('请选择一张图片作为头像。');
      final thumbnail = await _avatarPng(files.single);
      if (mounted) _preview(thumbnail);
    } on FormatException catch (e) {
      _error = e.message;
    } on PlatformException catch (e) {
      _error = e.message ?? '无法选择图片，请重试。';
    } catch (_) {
      _error = '无法读取图片，请选择有效的 PNG 或 JPEG 图片。';
    } finally {
      await _discardAvatarPicks(files, home);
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
              customBorder: const CircleBorder(),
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
