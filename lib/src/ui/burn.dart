part of 'app.dart';

/// Payloads only live while revealed. Never place the clear text in a reply,
/// a route thumbnail, a file collection, or the deletion animation.
class _Payload {
  _Payload(this.bytes, this.video);
  final Uint8List? bytes;
  final String? video;
  late final String text = utf8.decode(bytes!, allowMalformed: true);

  void dispose() {
    final data = bytes;
    if (data != null) data.fillRange(0, data.length, 0);
  }
}

extension _BurnUI on _Home {
  Future<int?> _chooseSeconds({bool seal = false}) async {
    var seconds = c.burnDuration;
    return showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, change) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 16,
          ),
          title: Text(
            seal ? '设为阅后即焚' : '阅后时长',
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
          ),
          content: SingleChildScrollView(
            child: SizedBox(
              width: 336,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    seal ? '对方点开后计时，设置后不可撤销' : '对方点开后计时',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.65,
                      color: ctx.muted,
                    ),
                  ),
                  const SizedBox(height: 14),
                  DurationSelector(
                    seconds: seconds,
                    onChanged: (n) => change(() => seconds = n),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, seconds),
              child: Text(seal ? '确认' : '保存'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> editDuration() async {
    dismissKeyboard();
    final value = await _chooseSeconds();
    if (value != null && mounted) await c.setDuration(value);
  }

  void toggleBurn() {
    if (_submitting) return;
    if (!c.burnMode && sharedFiles.any((f) => !f.privateMedia)) {
      notice('阅后模式只支持图片和视频，请先移除其他附件');
      return;
    }
    if (!c.burnMode && c.link.online && !c.link.supportsBurn) {
      notice('请先更新另一台设备的同频');
      return;
    }
    draftSave?.cancel();
    c.setBurnMode(!c.burnMode, editor.text);
  }

  Widget burnSwitch(bool narrow) {
    final enabled = c.burnMode;
    final ink = enabled ? context.contrasting : context.ink;
    return Semantics(
      button: true,
      toggled: enabled,
      label: enabled ? '关闭阅后即焚，当前 ${c.burnDuration} 秒' : '开启阅后即焚',
      hint: '长按设置默认查看时长',
      child: Tooltip(
        message: enabled ? '退出阅后即焚' : '阅后即焚',
        triggerMode: TooltipTriggerMode.manual,
        child: GestureDetector(
          onSecondaryTap: editDuration,
          child: TextButton(
            key: const ValueKey('compose-burn'),
            onPressed: toggleBurn,
            onLongPress: editDuration,
            style: TextButton.styleFrom(
              padding: EdgeInsets.symmetric(horizontal: narrow ? 7 : 11),
              minimumSize: const Size(40, 36),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: enabled ? context.ink : Colors.transparent,
              foregroundColor: ink,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  enabled
                      ? Icons.local_fire_department_rounded
                      : Icons.local_fire_department_outlined,
                  color: ink,
                  size: narrow ? 21 : 19,
                ),
                if (enabled) ...[
                  const SizedBox(width: 4),
                  Text(
                    '${c.burnDuration} 秒',
                    style: TextStyle(color: ink, fontSize: 13),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<bool> _setPrivacy(bool enabled) async {
    if (enabled && (!mounted || !widget.autoStart)) return true;
    final requireApproval = enabled && c.ios;
    if (!requireApproval && _secure == enabled) return true;
    _secure = enabled;
    try {
      final allowed = await PlatformBridge.accepted('secureViewer', {
        'enabled': enabled,
      });
      return !requireApproval || allowed;
    } on PlatformException {
      return !requireApproval;
    } on MissingPluginException {
      return !requireApproval;
    }
  }

  void _restoreCapture() {
    if (!_secure) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disclosed.isEmpty && _loadingPrivate.isEmpty) {
        unawaited(_setPrivacy(false));
      }
    });
  }

  void hideContent(Entry e) {
    final route = _viewRoutes.remove(e);
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
    _loadingPrivate.remove(e);
    _disclosed.remove(e)?.dispose();
    if (e.videoOnly) unawaited(c.closeVideo(e));
    if (e.video) unawaited(_InlineVideoState.release(e));
    _restoreCapture();
  }

  void closeDisclosure(Entry e, {bool rebuild = true}) {
    hideContent(e);
    if (!e.mine && e.readAt != null) unawaited(c.destroy(e));
    if (rebuild) refresh();
  }

  void dismissDisclosures({bool rebuild = true}) {
    if (_disclosed.isEmpty && _loadingPrivate.isEmpty) return;
    for (final e in _loadingPrivate.where((e) => e.videoOnly)) {
      unawaited(c.closeVideo(e));
    }
    _loadingPrivate.clear();
    for (final e in _disclosed.keys.toList()) {
      closeDisclosure(e, rebuild: false);
    }
    _restoreCapture();
    if (rebuild) refresh();
  }

  Future<void> reveal(Entry e) async {
    if (!e.ephemeral ||
        !c.foreground ||
        !c.messages.contains(e) ||
        _disclosed.containsKey(e) ||
        !_loadingPrivate.add(e)) {
      return;
    }
    final client = c;
    inputFocus.unfocus();
    try {
      if (!await _setPrivacy(true)) {
        if (mounted) notice('停止录屏或镜像后再查看');
        return;
      }
      if (!mounted || !_loadingPrivate.contains(e) || !c.foreground) return;
      final video = e.videoOnly ? await c.openVideo(e) : null;
      final bytes = e.videoOnly
          ? null
          : e.mine
          ? await c.previewOwn(e)
          : await c.openOnce(e);
      final payload = _Payload(bytes, video);
      if (!mounted ||
          !_loadingPrivate.contains(e) ||
          !c.messages.contains(e) ||
          !c.foreground) {
        payload.dispose();
        if (!e.mine && e.readAt != null) await client.destroy(e);
        return;
      }
      if (bytes == null && video == null) {
        notice(e.mine ? '这条消息没有可预览的本机副本' : '消息已失效');
        return;
      }
      if (e.videoOnly) {
        for (final old in _disclosed.keys.where((m) => m.videoOnly).toList()) {
          closeDisclosure(old, rebuild: false);
        }
      }
      _disclosed[e] = payload;
      refresh();
    } catch (_) {
      if (mounted) notice('无法打开这条消息');
    } finally {
      _loadingPrivate.remove(e);
      _restoreCapture();
    }
  }

  Widget burnCover(Entry e) {
    final payload = _disclosed[e];
    final media = e.imageOnly || e.videoOnly;
    final opened = payload != null;
    final child = payload == null
        ? null
        : e.videoOnly
        ? _InlineVideo(key: ObjectKey(e), entry: e, path: payload.video!)
        : e.imageOnly
        ? _PrivatePhoto(bytes: payload.bytes!)
        : _textBubble(e, payload.text);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: e.mine
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        GestureDetector(
          key: ValueKey('sealed-${e.id}'),
          behavior: HitTestBehavior.opaque,
          onTap: opened ? null : () => reveal(e),
          child: Semantics(
            label: e.videoOnly ? '阅后即焚视频' : null,
            child: ParticleVeil(
              mine: e.mine,
              revealed: opened,
              seconds: e.burnSeconds,
              image: media,
              video: e.videoOnly,
              indicator: !opened && e.readAt != null
                  ? _ExpiryLine(entry: e)
                  : null,
              child: child,
            ),
          ),
        ),
        if (opened) _ExpiryLine(entry: e, onClose: () => closeDisclosure(e)),
      ],
    );
  }
}

class _ExpiryLine extends StatelessWidget {
  const _ExpiryLine({required this.entry, this.onClose});
  final Entry entry;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final embedded = onClose == null;
    final ink = embedded
        ? (entry.mine ? context.contrasting : context.ink)
        : context.muted;
    final end = entry.expiresAt;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (end != null)
          _BurnCountdown(expires: end, duration: entry.burnSeconds, ink: ink),
        if (!embedded)
          IconButton(
            tooltip: entry.mine ? '隐藏' : '提前销毁',
            onPressed: onClose,
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.all(5),
            constraints: const BoxConstraints(minWidth: 34, minHeight: 32),
            icon: Icon(
              entry.mine ? Icons.visibility_off_outlined : Icons.close_rounded,
              size: 17,
              color: ink,
            ),
          ),
      ],
    );
  }
}

/// The expiry stored by the controller is authoritative. Only the ring paints
/// every frame; numbers rebuild once per second without shifting the label.
class _BurnCountdown extends StatefulWidget {
  const _BurnCountdown({
    required this.expires,
    required this.duration,
    required this.ink,
  });
  final DateTime expires;
  final int duration;
  final Color ink;
  @override
  State<_BurnCountdown> createState() => _BurnCountdownState();
}

class _BurnCountdownState extends State<_BurnCountdown>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _clock = AnimationController(vsync: this)..addListener(_digit);
  int _seconds = 0;
  bool _synchronizing = false, _reduced = false, _canTick = true;
  Timer? _alarm;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(_BurnCountdown old) {
    super.didUpdateWidget(old);
    if (old.expires != widget.expires || old.duration != widget.duration) {
      _sync();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    _canTick = TickerMode.valuesOf(context).enabled;
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (mounted) setState(_sync);
    } else {
      _clock.stop();
      _alarm?.cancel();
    }
  }

  void _digit() {
    if (_synchronizing || !mounted) return;
    final next = (_clock.value * widget.duration).ceil().clamp(
      1,
      widget.duration,
    );
    if (next != _seconds) setState(() => _seconds = next);
  }

  void _sync() {
    _alarm?.cancel();
    _clock.stop();
    final total = widget.duration * Duration.microsecondsPerSecond;
    final left = widget.expires
        .difference(DateTime.now())
        .inMicroseconds
        .clamp(0, total);
    _synchronizing = true;
    _clock.value = left / total;
    _seconds = math.max(1, (left / Duration.microsecondsPerSecond).ceil());
    _synchronizing = false;
    if (left <= 0 || !_canTick) return;
    if (_reduced) {
      _alarm = Timer(
        Duration(microseconds: 1 + (left - 1) % Duration.microsecondsPerSecond),
        () {
          if (mounted) setState(_sync);
        },
      );
    } else {
      _clock.animateTo(
        0,
        duration: Duration(microseconds: left),
        curve: Curves.linear,
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock.dispose();
    _alarm?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 12,
      height: 1.32,
      fontWeight: FontWeight.w500,
      fontFeatures: const [ui.FontFeature.tabularFigures()],
      color: widget.ink,
    );
    return Semantics(
      label: '$_seconds 秒后销毁',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          RepaintBoundary(
            child: CustomPaint(
              key: const ValueKey('expiry-ring'),
              size: const Size.square(14),
              painter: _CountdownRing(_clock, widget.ink),
            ),
          ),
          const SizedBox(width: 5),
          ClipRect(
            child: AnimatedSwitcher(
              duration: _duration(context, 180),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              layoutBuilder: (current, old) => Stack(
                alignment: Alignment.center,
                children: [
                  Opacity(opacity: 0, child: Text('00', style: style)),
                  ...old,
                  ?current,
                ],
              ),
              transitionBuilder: (child, animation) => AnimatedBuilder(
                animation: animation,
                child: child,
                builder: (_, digit) {
                  final t = animation.value;
                  final going = animation.status == AnimationStatus.reverse;
                  return FractionalTranslation(
                    translation: Offset(0, (going ? 1 : -1) * (1 - t) * .94),
                    child: Opacity(opacity: t, child: digit),
                  );
                },
              ),
              child: Text(
                '$_seconds',
                key: ValueKey('expiry-digit-$_seconds'),
                style: style,
              ),
            ),
          ),
          const SizedBox(width: 2),
          Text('秒', style: style),
        ],
      ),
    );
  }
}

class _CountdownRing extends CustomPainter {
  _CountdownRing(this.progress, this.ink) : super(repaint: progress);
  final Animation<double> progress;
  final Color ink;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1.1);
    final line = Paint()
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    canvas.drawOval(rect, line..color = ink.withValues(alpha: .18));
    if (progress.value > 0) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        math.pi * 2 * progress.value,
        false,
        line..color = ink,
      );
    }
  }

  @override
  bool shouldRepaint(_CountdownRing old) =>
      old.ink != ink || old.progress != progress;
}

class _PrivatePhoto extends StatefulWidget {
  const _PrivatePhoto({required this.bytes});
  final Uint8List bytes;
  @override
  State<_PrivatePhoto> createState() => _PrivatePhotoState();
}

class _PrivatePhotoState extends State<_PrivatePhoto> {
  ui.Image? image;
  bool failed = false;
  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  Future<void> load() async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? desc;
    ui.Codec? codec;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(widget.bytes);
      desc = await ui.ImageDescriptor.encoded(buffer);
      if (desc.width * desc.height > 64000000) {
        throw const FormatException('图片太大');
      }
      final longest = math.max(desc.width, desc.height);
      codec = await desc.instantiateCodec(
        targetWidth: longest > 1800 && desc.width == longest ? 1800 : null,
        targetHeight: longest > 1800 && desc.height == longest ? 1800 : null,
      );
      final frame = (await codec.getNextFrame()).image;
      if (!mounted) {
        frame.dispose();
        return;
      }
      setState(() => image = frame);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      codec?.dispose();
      desc?.dispose();
      buffer?.dispose();
    }
  }

  @override
  void dispose() {
    image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: context.compact ? 260 : 350,
        maxHeight: 300,
      ),
      child: image == null
          ? SizedBox(
              width: 230,
              height: 138,
              child: Center(child: Text(failed ? '图片无法显示' : '正在打开…')),
            )
          : RawImage(image: image, fit: BoxFit.contain),
    ),
  );
}
