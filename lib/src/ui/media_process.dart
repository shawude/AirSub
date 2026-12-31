part of 'app.dart';

typedef HandleWindowMessage = Future<Object?> Function(MethodCall call);

/// Each top-level window has its own process and graphics context. The only
/// arguments are the window role. Paths, conversation metadata and edited
/// bytes are exchanged over the inherited pipes, never through a TCP port.
class MediaWindows {
  static HandleWindowMessage? handler;
  static final _children = <int, _WindowChild>{};
  static _WindowPipe? _parent;
  static bool _host = false;

  static void startHost() => _host = true;

  static void _connect() {
    _parent = _WindowPipe(
      stdin,
      stdout,
      (call) async => handler?.call(call),
      () {
        // EOF also covers an unexpected exit of the main process.
        unawaited(
          PlatformBridge.call('windowAction', {'action': 'dismissMedia'}),
        );
      },
    );
  }

  static Future<Object?> request(
    String method, [
    Map<String, Object>? args,
  ]) async {
    final parent = _parent;
    if (parent != null) return parent.request(method, args);
    // Embedded hosts may implement these methods on the platform channel.
    if (!_host) {
      return PlatformBridge.channel.invokeMethod<Object?>(method, args);
    }
    final editor = method == 'openPhotoEditor' || method == 'closePhotoEditor';
    final key = editor ? args!['session']! as int : 0;
    switch (method) {
      case 'openPhotoEditor' || 'openMediaWindow':
        final session = args!['session']! as int;
        final existing = _children[key];
        if (existing != null) {
          existing.session = session;
          existing.payload = args;
          if (!await existing.ready.future) return false;
          return existing.pipe?.request(
            editor ? 'activate' : 'showMedia',
            args,
          );
        }
        final child = _WindowChild(session, args);
        _children[key] = child;
        void detached() {
          if (!child.ready.isCompleted) child.ready.complete(false);
          if (!identical(_children[key], child)) return;
          _children.remove(key);
          handler?.call(
            MethodCall(editor ? 'editorClosed' : 'viewerClosed', child.session),
          );
        }
        try {
          final process = await Process.start(Platform.resolvedExecutable, [
            editor ? '--photo-editor' : '--media-viewer',
          ], workingDirectory: p.dirname(Platform.resolvedExecutable));
          unawaited(process.stderr.drain<void>());
          child.process = process;
          if (!identical(_children[key], child)) {
            process.kill();
            return false;
          }
          child.pipe = _WindowPipe(process.stdout, process.stdin, (call) async {
            if (!identical(_children[key], child)) return false;
            if (call.method == 'viewerReady') {
              if (!child.ready.isCompleted) child.ready.complete(true);
              return child.payload;
            }
            if (call.arguments case {'session': int id}
                when id == child.session) {
              if (editor
                  ? call.method == 'editorTargets' ||
                        call.method == 'forwardEdited'
                  : call.method == 'requestEditor') {
                return handler?.call(call);
              }
            }
            return false;
          }, detached);
          unawaited(process.exitCode.then((_) => child.pipe?.close()));
          return await child.ready.future.timeout(const Duration(seconds: 15));
        } on Object {
          detached();
          child.close();
          return false;
        }
      case 'closeMediaWindow' || 'closePhotoEditor':
        _children.remove(key)?.close();
        return true;
      case 'discardMedia':
        final child = _children[0];
        if (child == null || child.session != args?['session']) return false;
        // If rendering has not started yet, don't leave a stale attachment
        // in the initial batch.
        if (!child.ready.isCompleted) {
          _children.remove(0)?.close();
          await handler?.call(MethodCall('viewerClosed', child.session));
          return true;
        }
        return child.pipe?.request('discardMedia', args);
      default:
        return false;
    }
  }

  static Future<bool> accepted(String name, Map<String, Object> data) async =>
      await request(name, data) == true;

  static Future<void> send(String name, [Map<String, Object>? data]) async {
    await request(name, data);
  }
}

class _WindowChild {
  _WindowChild(this.session, this.payload);
  int session;
  Map<String, Object> payload;
  Process? process;
  _WindowPipe? pipe;
  final ready = Completer<bool>();
  void close() {
    if (!ready.isCompleted) ready.complete(false);
    pipe?.close();
    final child = process;
    if (child != null) {
      unawaited(
        child.exitCode.timeout(
          const Duration(seconds: 3),
          onTimeout: () {
            child.kill();
            return -1;
          },
        ),
      );
    }
  }
}

/// Binary envelopes preserve typed PNG data. The reader handles arbitrarily
/// split headers, partial frames and several frames arriving in one chunk.
class _WindowPipe {
  _WindowPipe(
    Stream<List<int>> input,
    this.output,
    this.handle,
    this.onClosed,
  ) {
    _subscription = input.listen(
      _read,
      onDone: close,
      onError: (Object _) => close(),
    );
    unawaited(
      output.done.then<void>((_) => close(), onError: (Object _) => close()),
    );
  }
  final IOSink output;
  final HandleWindowMessage handle;
  final VoidCallback onClosed;
  late final StreamSubscription<List<int>> _subscription;
  final _pending = <int, Completer<Object?>>{};
  static const _codec = StandardMessageCodec();
  static const _limit = 128 * 1024 * 1024;
  int _serial = 0;
  bool _closed = false;
  Uint8List _buffer = Uint8List(4);
  int _offset = 0;
  bool _header = true;

  Future<Object?> request(String method, Object? args) async {
    if (_closed) return null;
    final id = ++_serial;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    try {
      _send([id, method, args]);
      return await completer.future.timeout(
        const Duration(seconds: 25),
        onTimeout: () => null,
      );
    } finally {
      _pending.remove(id);
    }
  }

  void _send(List<Object?> message) {
    if (_closed) return;
    final data = _codec.encodeMessage(message)!;
    if (data.lengthInBytes > _limit) throw const FormatException('图片过大');
    final size = ByteData(4)..setUint32(0, data.lengthInBytes);
    output
      ..add(size.buffer.asUint8List())
      ..add(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
  }

  void _read(List<int> data) {
    try {
      int i = 0;
      while (i < data.length && !_closed) {
        final size = math.min(data.length - i, _buffer.length - _offset);
        _buffer.setRange(_offset, _offset + size, data, i);
        i += size;
        _offset += size;
        if (_offset < _buffer.length) return;
        final frame = ByteData.sublistView(_buffer);
        _offset = 0;
        if (_header) {
          final bytes = frame.getUint32(0);
          if (bytes == 0 || bytes > _limit) throw const FormatException();
          _buffer = Uint8List(bytes);
          _header = false;
        } else {
          _buffer = Uint8List(4);
          _header = true;
          switch (_codec.decodeMessage(frame)) {
            case [int id, String name, final args]:
              unawaited(_answer(id, MethodCall(name, args)));
            case [int id, final value]:
              _pending.remove(id)?.complete(value);
            default:
              throw const FormatException();
          }
        }
      }
    } catch (_) {
      close();
    }
  }

  Future<void> _answer(int id, MethodCall call) async {
    Object? result;
    try {
      result = await handle(call);
    } catch (_) {
      result = false;
    }
    try {
      _send([id, result]);
    } catch (_) {
      close();
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final pending in _pending.values) {
      pending.complete(null);
    }
    _pending.clear();
    unawaited(_subscription.cancel());
    unawaited(output.close().then<void>((_) {}, onError: (Object _) {}));
    onClosed();
  }
}
