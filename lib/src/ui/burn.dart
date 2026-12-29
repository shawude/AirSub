part of 'app.dart';

extension _BurnUI on _Home {
  Future<void> composeBurn() async {
    if (!c.link.paired) return;
    if (c.link.online && !c.link.supportsBurn) {
      notice('请将两台设备更新到支持阅后即焚的版本');
      return;
    }
    inputFocus.unfocus();
    final sent = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _BurnComposer(controller: c),
    );
    if (mounted && sent == true) {
      toLatest();
      if (!c.link.online) notice('已暂存，设备重连后发送');
    }
  }

  Widget burnCover(Entry e) {
    final canView = !e.mine && e.readAt == null;
    final accent = e.mine ? context.contrasting : context.ink;
    final title = e.imageOnly ? '阅后即焚图片' : '阅后即焚文字';
    return Material(
      color: e.mine ? context.ink : context.surface,
      borderRadius: BorderRadius.circular(15),
      child: InkWell(
        key: ValueKey('sealed-${e.id}'),
        onTap: canView ? () => reveal(e) : null,
        borderRadius: BorderRadius.circular(15),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.local_fire_department_outlined,
                size: 26,
                color: accent,
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: accent,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      e.readAt != null
                          ? '已打开 · 销毁中'
                          : canView
                          ? '点击查看 · ${e.burnSeconds} 秒'
                          : '对方点开 ${e.burnSeconds} 秒后销毁',
                      style: TextStyle(
                        color: accent.withValues(alpha: .75),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              if (canView) ...[
                const SizedBox(width: 7),
                Icon(Icons.chevron_right_rounded, size: 18, color: accent),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> reveal(Entry e) async {
    if (_viewerActive ||
        e.mine ||
        e.readAt != null ||
        !e.ephemeral ||
        !c.messages.contains(e)) {
      return;
    }
    _viewerActive = true;
    inputFocus.unfocus();
    var secured = false;
    try {
      if (widget.autoStart) {
        try {
          secured = await PlatformBridge.accepted('secureViewer', {
            'enabled': true,
          });
        } on PlatformException {
          /* Unsupported host. */
        }
      }
      if (!mounted || !c.foreground) return;
      final payload = await c.openOnce(e);
      if (payload == null) {
        if (mounted) notice('消息已失效或当前设备未配对');
        return;
      }
      try {
        if (!mounted || !c.foreground || !c.messages.contains(e)) return;
        await showGeneralDialog<void>(
          context: context,
          barrierDismissible: false,
          transitionDuration: Duration.zero,
          barrierColor: Colors.black,
          pageBuilder: (_, _, _) => _BurnViewer(
            entry: e,
            controller: c,
            bytes: payload,
            register: (cb) => _closeViewer = cb,
          ),
        );
      } finally {
        _closeViewer = null;
        payload.fillRange(0, payload.length, 0);
        await c.destroy(e);
      }
    } catch (_) {
      notice('无法打开这条消息，内容已清理');
    } finally {
      _viewerActive = false;
      if (secured) {
        try {
          await PlatformBridge.accepted('secureViewer', {'enabled': false});
        } on PlatformException {
          /* Closing window. */
        }
      }
    }
  }
}

Future<Uint8List> _privateImage(String path) async {
  final length = await File(path).length();
  if (length == 0 || length > 32 * 1024 * 1024) {
    throw const FormatException('请选择 32 MB 以内的图片');
  }
  final buffer = await ui.ImmutableBuffer.fromFilePath(path);
  ui.ImageDescriptor? image;
  ui.Codec? codec;
  ui.Image? frame;
  try {
    image = await ui.ImageDescriptor.encoded(buffer);
    if (image.width * image.height > 64000000 ||
        image.width <= 0 ||
        image.height <= 0) {
      throw const FormatException('请使用尺寸更小的图片');
    }
    const limit = 2400;
    codec = await image.instantiateCodec(
      targetWidth: image.width >= image.height && image.width > limit
          ? limit
          : null,
      targetHeight: image.height > image.width && image.height > limit
          ? limit
          : null,
    );
    frame = (await codec.getNextFrame()).image;
    final data = await frame.toByteData(format: ui.ImageByteFormat.png);
    if (data == null || data.lengthInBytes > 32 * 1024 * 1024) {
      throw const FormatException('请使用尺寸更小的图片');
    }
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    frame?.dispose();
    codec?.dispose();
    image?.dispose();
    buffer.dispose();
  }
}

class _BurnComposer extends StatefulWidget {
  const _BurnComposer({required this.controller});
  final TransferController controller;
  @override
  State<_BurnComposer> createState() => _BurnComposerState();
}

class _BurnComposerState extends State<_BurnComposer> {
  late int seconds = widget.controller.burnDuration;
  final text = TextEditingController();
  Uint8List? image;
  bool busy = false;
  String? error;
  @override
  void dispose() {
    text.dispose();
    final bytes = image;
    if (bytes != null) unawaited(MemoryImage(bytes).evict());
    super.dispose();
  }

  Future<void> chooseImage() async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    List<String> files = [];
    try {
      files = await PlatformBridge.paths('pickFiles', {'images': true});
      if (!mounted || files.isEmpty) return;
      if (files.length > 1) throw const FormatException('每次请选择一张图片');
      final png = await _privateImage(files.single);
      if (mounted) setState(() => image = png);
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e is FormatException ? e.message : '无法读取图片，请重新选择',
        );
      }
    } finally {
      if (files.isNotEmpty) {
        await _discardAvatarPicks(files, widget.controller.home);
      }
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> submit() async {
    if (busy) return;
    final c = widget.controller;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (image != null) {
        await c.enqueueBurnImage(image!, seconds: seconds);
      } else {
        await c.enqueueBurnText(text.text, seconds: seconds);
      }
      c.burnDuration = seconds;
      unawaited(c.savePrefs());
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e is FormatException
              ? e.message
              : e is LanException
              ? e.message
              : '未能添加消息，请检查设备和存储';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        title: const Row(
          children: [
            Icon(Icons.local_fire_department_outlined),
            SizedBox(width: 8),
            Text(
              '阅后即焚',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: SizedBox(
            width: 390,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '发给${widget.controller.peer} · 对方打开后开始计时，提前关闭将立即销毁。',
                  style: TextStyle(
                    color: context.muted,
                    fontSize: 13,
                    height: 1.6,
                  ),
                ),
                const SizedBox(height: 14),
                if (image == null) ...[
                  TextField(
                    key: const ValueKey('burn-input'),
                    controller: text,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    autocorrect: false,
                    minLines: 2,
                    maxLines: 5,
                    enabled: !busy,
                    decoration: const InputDecoration(hintText: '输入一次性文字'),
                    onChanged: (_) => setState(() {}),
                  ),
                  TextButton.icon(
                    onPressed: busy || text.text.trim().isNotEmpty
                        ? null
                        : chooseImage,
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                    label: const Text('或选择一张图片'),
                  ),
                ] else ...[
                  Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.memory(
                        image!,
                        height: 140,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: busy
                        ? null
                        : () {
                            unawaited(MemoryImage(image!).evict());
                            setState(() => image = null);
                          },
                    icon: const Icon(Icons.close),
                    label: const Text('移除图片'),
                  ),
                ],
                const Divider(),
                const SizedBox(height: 4),
                const Text(
                  '查看时长',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                IgnorePointer(
                  ignoring: busy,
                  child: DurationSelector(
                    seconds: seconds,
                    onChanged: (value) => setState(() => seconds = value),
                  ),
                ),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: busy || image == null && text.text.trim().isEmpty
                ? null
                : submit,
            child: Text(busy ? '处理中…' : '发送'),
          ),
        ],
      ),
    );
  }
}

class _BurnViewer extends StatefulWidget {
  const _BurnViewer({
    required this.entry,
    required this.controller,
    required this.bytes,
    required this.register,
  });
  final Entry entry;
  final TransferController controller;
  final Uint8List bytes;
  final ValueChanged<VoidCallback> register;
  @override
  State<_BurnViewer> createState() => _BurnViewerState();
}

class _BurnViewerState extends State<_BurnViewer> {
  Timer? timer;
  ui.Image? image;
  String? text;
  bool closing = false;
  int get left => math.max(
    0,
    widget.entry.expiresAt!.difference(DateTime.now()).inMilliseconds,
  );
  @override
  void initState() {
    super.initState();
    widget.register(close);
    widget.controller.addListener(check);
    if (widget.entry.imageOnly) {
      unawaited(decodePicture());
    } else {
      text = utf8.decode(widget.bytes, allowMalformed: true);
    }
    timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (left <= 0) {
        close();
      } else if (mounted && !closing) {
        setState(() {});
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) check();
    });
  }

  Future<void> decodePicture() async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? desc;
    ui.Codec? codec;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(widget.bytes);
      desc = await ui.ImageDescriptor.encoded(buffer);
      if (desc.width * desc.height > 64000000) {
        throw const FormatException('尺寸过大');
      }
      codec = await desc.instantiateCodec(
        targetWidth: desc.width > 2400 ? 2400 : null,
      );
      final data = await codec.getNextFrame();
      if (!mounted || closing) {
        data.image.dispose();
        return;
      }
      setState(() => image = data.image);
    } catch (_) {
      if (mounted && !closing) setState(() => text = '图片无法显示，请关闭此消息。');
    } finally {
      codec?.dispose();
      desc?.dispose();
      buffer?.dispose();
    }
  }

  void check() {
    if (!widget.controller.foreground ||
        !widget.controller.messages.contains(widget.entry) ||
        left <= 0) {
      close();
    }
  }

  void close() {
    if (!mounted || closing) return;
    closing = true;
    timer?.cancel();
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  @override
  void dispose() {
    closing = true;
    timer?.cancel();
    widget.controller.removeListener(check);
    image?.dispose();
    text = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ms = left;
    final label = '${(ms / 1000).ceil()} 秒';
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): close},
      child: Focus(
        autofocus: true,
        child: Material(
          color: const Color(0xff121212),
          child: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 12, 12),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.local_fire_department_outlined,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 9),
                      const Expanded(
                        child: Text(
                          '阅后即焚',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Stack(
                        alignment: Alignment.center,
                        children: [
                          SizedBox.square(
                            dimension: 49,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.6,
                              backgroundColor: Colors.white24,
                              color: Colors.white,
                              value: (ms / (widget.entry.burnSeconds * 1000))
                                  .clamp(0, 1),
                            ),
                          ),
                          Text(
                            label,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ms == 0 || closing
                      ? const SizedBox.shrink()
                      : image != null
                      ? InteractiveViewer(
                          minScale: 1,
                          maxScale: 4,
                          child: Center(
                            child: RawImage(image: image, fit: BoxFit.contain),
                          ),
                        )
                      : Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(24),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 640),
                              child: SelectionContainer.disabled(
                                child: Text(
                                  text ?? '正在打开…',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 19,
                                    height: 1.65,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 24,
                  ),
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: Colors.black,
                    ),
                    onPressed: close,
                    icon: const Icon(Icons.close_rounded, size: 19),
                    label: const Text('关闭并销毁'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
