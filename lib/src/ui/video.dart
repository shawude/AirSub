part of 'app.dart';

/// The decoder owns a native texture, not a player window, public URI or
/// temporary export. Each private file is released before its timer removes it.
class _InlineVideo extends StatefulWidget {
  const _InlineVideo({
    super.key,
    required this.entry,
    required this.path,
    this.expanded = false,
    this.windowed = false,
    this.floatingControls = false,
  });
  final bool expanded, windowed, floatingControls;
  final Object entry;
  final String path;
  @override
  State<_InlineVideo> createState() => _InlineVideoState();
}

class _InlineVideoState extends State<_InlineVideo> {
  static const _video = MethodChannel('airsub/video');
  static final _players = <Object, _InlineVideoState>{};
  static Future<void> release(Object e) async {
    final state = _players[e];
    if (state != null) await state._stop();
  }

  static Future<void> _event(MethodCall call) async {
    final index = (call.arguments as Map?)?['id'];
    final state = _players.values.where((p) => p.id == index).firstOrNull;
    if (state == null || !state.mounted || state.stopping) return;
    state.setState(() {
      state.playing = false;
      state.done = call.method == 'completed';
      if (state.done) state.position = state.duration;
      state.failed = call.method == 'error';
    });
  }

  int? id;
  double aspect = 16 / 9;
  double duration = 0, position = 0, volume = 1;
  double? _scrubbing;
  Timer? _timer;
  bool _reading = false;
  bool playing = false,
      failed = false,
      done = false,
      stopping = false,
      busy = false;
  late final Future<void> _ready;
  Future<void>? _finishing;
  @override
  void initState() {
    super.initState();
    _players[widget.entry] = this;
    _video.setMethodCallHandler(_event);
    _ready = _prepare();
  }

  Future<void> _prepare() async {
    try {
      final result = await _video.invokeMapMethod<String, dynamic>('create', {
        'path': widget.path,
        if (widget.windowed) 'expanded': true,
      });
      id = result!['id'] as int;
      final w = result['width'] as num, h = result['height'] as num;
      if (w > 0 && h > 0) aspect = w / h;
      final seconds = result['duration'];
      if (seconds is num && seconds.isFinite && seconds > 0) {
        duration = seconds.toDouble();
      }
      if (!mounted || stopping) return;
      setState(() {});
      await toggle();
      if (mounted && !stopping && widget.windowed && duration > 0) {
        _timer = Timer.periodic(
          const Duration(milliseconds: 350),
          (_) => _readPosition(),
        );
      }
    } catch (_) {
      if (mounted && !stopping) setState(() => failed = true);
    }
  }

  Future<void> toggle() async {
    if (busy || stopping || id == null || failed) return;
    busy = true;
    try {
      final next = !playing;
      final ok = await _video.invokeMethod<bool>(
        done
            ? 'replay'
            : playing
            ? 'pause'
            : 'play',
        {'id': id},
      );
      if (mounted && !stopping) {
        setState(() {
          playing = next;
          if (done) position = 0;
          done = false;
          failed = ok == false;
        });
      }
    } catch (_) {
      if (mounted && !stopping) setState(() => failed = true);
    } finally {
      busy = false;
    }
  }

  Future<void> _stop() => _finishing ??= _release();
  Future<void> _release() async {
    stopping = true;
    _timer?.cancel();
    final e = widget.entry;
    try {
      await _ready;
      if (id != null) await _video.invokeMethod<bool>('dispose', {'id': id});
    } catch (_) {
      /* Host is closing. */
    } finally {
      if (identical(_players[e], this)) _players.remove(e);
    }
  }

  @override
  void dispose() {
    unawaited(_stop());
    super.dispose();
  }

  Future<void> _readPosition() async {
    if (!playing || stopping || _reading || _scrubbing != null) return;
    _reading = true;
    try {
      final value = await _video.invokeMethod<Object?>('position', {'id': id});
      if (mounted &&
          !stopping &&
          playing &&
          value is double &&
          value.isFinite) {
        setState(() => position = value.clamp(0, duration));
      }
    } on PlatformException {
      // The player can be released while navigating.
    } finally {
      _reading = false;
    }
  }

  Future<void> _adjust(String method, double value) async {
    if (id == null || stopping || failed) return;
    try {
      final ok = await _video.invokeMethod<bool>(method, {
        'id': id,
        'value': value,
      });
      if (!mounted || stopping || ok != true) return;
      setState(() {
        if (method == 'seek') {
          position = value;
          done = false;
        } else {
          volume = value;
        }
      });
    } on PlatformException {
      // The player can be released while navigating.
    } finally {
      if (mounted && !stopping && method == 'seek') {
        setState(() => _scrubbing = null);
      }
    }
  }

  String _stamp(double seconds) {
    final t = seconds.floor();
    String pair(int v) => v.toString().padLeft(2, '0');
    return '${t ~/ 60}:${pair(t % 60)}';
  }

  Widget _windowVideo() {
    final icon = done
        ? Icons.replay_rounded
        : playing
        ? Icons.pause_rounded
        : Icons.play_arrow_rounded;
    final label = done
        ? '重播'
        : playing
        ? '暂停'
        : '播放';
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (failed)
            const Center(child: Text('无法播放该视频，可右键选择其他打开方式'))
          else if (id == null)
            const Center(child: CircularProgressIndicator(strokeWidth: 2))
          else ...[
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: toggle,
              onDoubleTap: () =>
                  PlatformBridge.call('windowAction', {'action': 'maximize'}),
              child: Center(
                child: AspectRatio(
                  aspectRatio: aspect,
                  child: Texture(textureId: id!),
                ),
              ),
            ),
            if (!playing)
              Center(
                child: IconButton.filledTonal(
                  onPressed: toggle,
                  icon: Icon(icon, size: 35),
                  tooltip: label,
                ),
              ),
            Align(
              alignment: Alignment.bottomCenter,
              child: ColoredBox(
                color: Colors.black.withValues(alpha: .65),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      IconButton(
                        tooltip: label,
                        icon: Icon(icon),
                        onPressed: toggle,
                      ),
                      Text(
                        _stamp(_scrubbing ?? position),
                        style: const TextStyle(fontSize: 12),
                      ),
                      Expanded(
                        child: Slider(
                          value: (_scrubbing ?? position).clamp(0, duration),
                          max: duration > 0 ? duration : 1,
                          onChanged: duration > 0
                              ? (v) => setState(() => _scrubbing = v)
                              : null,
                          onChangeEnd: (v) => _adjust('seek', v),
                        ),
                      ),
                      Text(
                        _stamp(duration),
                        style: const TextStyle(fontSize: 12),
                      ),
                      IconButton(
                        tooltip: volume == 0 ? '取消静音' : '静音',
                        icon: Icon(
                          volume == 0
                              ? Icons.volume_off_outlined
                              : Icons.volume_up_outlined,
                        ),
                        onPressed: () => _adjust('volume', volume == 0 ? 1 : 0),
                      ),
                      SizedBox(
                        width: 105,
                        child: Slider(
                          value: volume,
                          onChanged: (v) => _adjust('volume', v),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.windowed
      ? _windowVideo()
      : ClipRRect(
          borderRadius: BorderRadius.circular(13),
          child: ColoredBox(
            color: Colors.black,
            child: ConstrainedBox(
              constraints: widget.expanded
                  ? const BoxConstraints()
                  : const BoxConstraints(maxWidth: 340, maxHeight: 310),
              child: AspectRatio(
                aspectRatio: widget.expanded ? aspect : aspect.clamp(.55, 2.2),
                child: GestureDetector(
                  onTap: failed ? null : toggle,
                  behavior: HitTestBehavior.opaque,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (failed)
                        const Center(
                          child: Padding(
                            padding: EdgeInsets.all(15),
                            child: Text(
                              '此设备无法播放该视频',
                              style: TextStyle(color: Colors.white),
                            ),
                          ),
                        )
                      else if (id == null)
                        const Center(
                          child: CircularProgressIndicator(color: Colors.white),
                        )
                      else ...[
                        Center(
                          child: AspectRatio(
                            aspectRatio: aspect,
                            child: Texture(textureId: id!),
                          ),
                        ),
                        if (!widget.floatingControls || !playing)
                          Align(
                            alignment: playing
                                ? Alignment.bottomRight
                                : Alignment.center,
                            child: Padding(
                              padding: const EdgeInsets.all(7),
                              child: DecoratedBox(
                                decoration: const BoxDecoration(
                                  color: Colors.black45,
                                  shape: BoxShape.circle,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(7),
                                  child: Icon(
                                    done
                                        ? Icons.replay_rounded
                                        : playing
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    size: playing ? 18 : 28,
                                    color: Colors.white,
                                    semanticLabel: done
                                        ? '重播'
                                        : playing
                                        ? '暂停'
                                        : '播放',
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
}
