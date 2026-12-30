part of 'app.dart';

/// The decoder owns a native texture, not a player window, public URI or
/// temporary export. Each private file is released before its timer removes it.
class _InlineVideo extends StatefulWidget {
  const _InlineVideo({
    super.key,
    required this.entry,
    required this.path,
    this.expanded = false,
  });
  final bool expanded;
  final Entry entry;
  final String path;
  @override
  State<_InlineVideo> createState() => _InlineVideoState();
}

class _InlineVideoState extends State<_InlineVideo> {
  static const _video = MethodChannel('airsub/video');
  static final _players = <Entry, _InlineVideoState>{};
  static Future<void> release(Entry e) async {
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
      state.failed = call.method == 'error';
    });
  }

  int? id;
  double aspect = 16 / 9;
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
      });
      id = result!['id'] as int;
      final w = result['width'] as num, h = result['height'] as num;
      if (w > 0 && h > 0) aspect = w / h;
      if (!mounted || stopping) return;
      setState(() {});
      await toggle();
    } catch (_) {
      if (mounted && !stopping) setState(() => failed = true);
    }
  }

  Future<void> toggle() async {
    if (busy || stopping || id == null) return;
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

  @override
  Widget build(BuildContext context) => ClipRRect(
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
