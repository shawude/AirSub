part of 'lan_link.dart';

typedef _Json = Map<String, dynamic>;
const _chunk = 128 * 1024;
// Keep v1 framing while reading several chunks from disk per request.
// One batch may be flushing while the following batch is being read.
const _fileBatch = 4 * _chunk;
const _maxText = 1024 * 1024;
const _invalid = LanException('设备发送的数据格式异常');
const _credentialError = LanException('请确认两台设备都已选择对方');
const _tooSlow = '等待对方响应超时';

String _field(_Json json, String key, {int max = 256}) {
  final value = json[key];
  if (value is! String || value.isEmpty || value.length > max) throw _invalid;
  return value;
}

/// Every frame has a 32-bit length prefix (high bit selects file data).
/// Reject oversized frames before allocating. Awaiting the handler keeps
/// socket reads back-pressured if the disk is slower than the network.
Stream<({bool binary, Uint8List data})> _decode(
  Stream<Uint8List> socket,
) async* {
  final prefixBytes = Uint8List(4);
  final binaryBuffers = <Uint8List?>[null, null];
  var slot = 0;
  var buffer = prefixBytes;
  var header = true;
  var binary = false;
  var used = 0;
  await for (final part in socket) {
    var offset = 0;
    while (offset < part.length) {
      final length = min(part.length - offset, buffer.length - used);
      buffer.setRange(used, used + length, part, offset);
      used += length;
      offset += length;
      if (used < buffer.length) continue;
      used = 0;
      if (header) {
        final prefix = ByteData.sublistView(buffer).getUint32(0);
        binary = (prefix & 0x80000000) != 0;
        final size = prefix & 0x7fffffff;
        if (size < 1 || size > (binary ? _chunk : _maxText + 1024)) {
          throw _invalid;
        }
        if (binary) {
          // append() waits for the previous disk operation before handing
          // off the current frame. The alternate slot is now safe to reuse.
          final data = binaryBuffers[slot] ??= Uint8List(_chunk);
          slot = 1 - slot;
          buffer = size == _chunk ? data : Uint8List.sublistView(data, 0, size);
        } else {
          buffer = Uint8List(size);
        }
        header = false;
      } else {
        yield (binary: binary, data: buffer);
        buffer = prefixBytes;
        header = true;
      }
    }
  }
}

enum _Stage { welcome, hello, reveal, waiting, saving, issued, profile, live }

class _Session {
  _Session(
    this.owner,
    this.socket,
    this.pin,
    this.ticket, {
    required this.incoming,
    this.group = false,
    this.route,
  }) : ip = socket.remoteAddress.address,
       _stage = incoming ? _Stage.hello : _Stage.welcome;
  final LanLink owner;
  final SecureSocket socket;
  final String ip, pin;
  final String? ticket;
  final bool incoming;
  final bool group;
  _GroupRoute? route;
  String? get _scope => group ? route?.channel : owner.peerKey;
  void _progress(String id, int bytes, int total) {
    if (group) {
      owner.onGroupProgress?.call(route!.room, route!.member, id, bytes, total);
    } else {
      owner.onProgress(id, bytes, total);
    }
  }

  bool get scanPending =>
      incoming && _stage == _Stage.waiting && !_localOk && code == null;
  _Stage _stage;
  bool _closed = false;
  bool _localOk = false, _remoteOk = false;
  final _hostRandom = _random();
  String? _commitment;
  String? code, peerName;
  bool _profiles = false,
      _profileDirty = false,
      _receipts = false,
      _privateMessages = false,
      _privateVideo = false,
      _actions = false;
  final _receiptAcks = <String, Completer<bool>>{};
  final _applied = <(String, String, int)>{};
  Future<void> _receiptQueue = Future<void>.value();
  int _receiptBacklog = 0;
  bool _receiving = false;
  _Outbound? _out;
  _Incoming? _in;
  Future<void> _writes = Future.value();
  Timer? _deadline, _heartbeat;
  final _activity = Stopwatch()..start();
  bool get online => _stage == _Stage.live && !_closed;

  Future<void> _write(Uint8List bytes, {bool binary = false}) {
    if (_closed) return Future.value();
    return _writes = _writes
        .then((_) async {
          if (_closed) return;
          // Batch several v1 frames per flush without a second full-file-block copy.
          final stride = binary ? _chunk : bytes.length;
          for (int offset = 0; offset < bytes.length; offset += stride) {
            final end = min(bytes.length, offset + stride);
            final head = ByteData(4)
              ..setUint32(0, (end - offset) | (binary ? 0x80000000 : 0));
            socket.add(head.buffer.asUint8List());
            socket.add(
              offset == 0 && end == bytes.length
                  ? bytes
                  : Uint8List.sublistView(bytes, offset, end),
            );
          }
          await socket.flush().timeout(const Duration(seconds: 25));
        })
        .catchError((Object _) {
          close('网络连接中断');
        });
  }

  Future<void> send(_Json message) => _write(utf8.encode(jsonEncode(message)));

  void _timeout(int seconds) {
    _deadline?.cancel();
    _deadline = Timer(Duration(seconds: seconds), () => close(_tooSlow));
  }

  // Grow a small Winsock send buffer to hold the in-flight file batch.
  // Leave TCP receive window auto-tuning and adapter settings alone.
  void _sizeSendBuffer() {
    if (!Platform.isWindows) return;
    const sendBuffer = 0x1001; // Winsock SO_SNDBUF
    const capacity = 2 * _fileBatch;
    try {
      final level = RawSocketOption.levelSocket;
      final data = socket.getRawOption(
        RawSocketOption.fromInt(level, sendBuffer, 0),
      );
      final current = ByteData.sublistView(data).getInt32(0, Endian.host);
      if (current > 0 && current < capacity) {
        socket.setRawOption(
          RawSocketOption.fromInt(level, sendBuffer, capacity),
        );
      }
    } on OSError {
      // Socket buffer tuning is optional.
    } on SocketException {
      return;
    } on UnsupportedError {
      return;
    }
  }

  Future<void> run() async {
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
      unawaited(
        socket.done.then<void>(
          (_) {},
          onError: (Object _) {
            close('网络连接中断');
          },
        ),
      );
      _timeout(12);
      if (group && incoming) {
        await send({'op': 'challenge', 'nonce': _hostRandom});
      } else if (incoming) {
        await send({
          'op': 'welcome',
          'version': 1,
          ..._hello,
          'paired': owner.paired,
          if (owner.paired)
            'challenge': _hostRandom
          else
            'commit': _hash('airsub/1/commit|$pin|$_hostRandom'),
        });
      }
      await for (final frame in _decode(socket)) {
        if (_closed) break;
        _activity.reset();
        if (frame.binary) {
          if (!online) throw _invalid;
          await _receiveBytes(frame.data);
          continue;
        }
        final item = jsonDecode(utf8.decode(frame.data));
        if (item is! _Json) throw _invalid;
        final op = _field(item, 'op', max: 18);
        if (online) {
          if (op == 'ping') {
            await send({'op': 'pong'});
          } else if (op == 'name') {
            await _readProfile(item);
          } else if (op == 'receipt' || op == 'receiptAck') {
            _acceptReceipt(op, item);
          } else if (op != 'pong') {
            _receiving = true;
            try {
              await _receive(op, item);
            } finally {
              _receiving = false;
            }
          }
        } else if (group) {
          await _groupHandshake(op, item);
        } else {
          await _handshake(op, item);
        }
      }
    } on LanException catch (e) {
      close(e.message);
    } on FileSystemException catch (error) {
      close('保存配对信息或文件失败', error);
    } on VaultUnavailable catch (error) {
      close('连接中断，请检查设备是否在线', error);
    } on Object {
      close('连接中断，请检查设备是否在线');
    } finally {
      close();
      final current = _in;
      _in = null;
      await current?.disconnected();
      await _receiptQueue;
    }
  }

  Future<void> _handshake(String op, _Json item) async {
    if (op == 'reject') throw const LanException('对方取消了配对');
    if (op == 'mismatch') throw _credentialError;
    if (op == 'qrExpired') throw const LanException('二维码已失效，请重新扫码');
    final pairing = owner._peer;
    switch (_stage) {
      case _Stage.welcome:
        if (op != 'welcome' || item['version'] != 1) throw _invalid;
        if (item['paired'] != owner.paired) {
          await send({'op': 'mismatch'});
          throw _credentialError;
        }
        _negotiate(item);
        if (pairing != null) {
          if (pin != pairing.pin) throw _credentialError;
          _stage = _Stage.issued;
          await send({
            'op': 'hello',
            ..._hello,
            'proof': _proof(pairing.key, pin, _field(item, 'challenge')),
          });
        } else if (ticket != null) {
          _timeout(90);
          _stage = _Stage.waiting;
          _localOk = true;
          await send({'op': 'qrHello', ..._hello, 'ticket': ticket});
        } else {
          _stage = _Stage.reveal;
          _commitment = _field(item, 'commit');
          await send({'op': 'hello', ..._hello, 'nonce': _hostRandom});
        }
      case _Stage.hello:
        if (op == 'qrHello' && pairing == null) {
          _negotiate(item);
          if (!owner._consumeTicket(_field(item, 'ticket', max: 32))) {
            await send({'op': 'qrExpired'});
            close();
            return;
          }
          _timeout(90);
          _stage = _Stage.waiting;
          _remoteOk = true;
          owner.onChanged();
          return;
        }
        if (op != 'hello') throw _invalid;
        _negotiate(item);
        if (pairing != null) {
          if (!_match(
            _proof(pairing.key, pin, _hostRandom),
            _field(item, 'proof'),
          )) {
            await send({'op': 'mismatch'});
            throw _credentialError;
          }
          await send({'op': 'ok'});
          await _connected();
        } else {
          final clientNonce = _field(item, 'nonce');
          await send({'op': 'reveal', 'nonce': _hostRandom});
          _showCode(_hostRandom, clientNonce);
        }
      case _Stage.reveal:
        if (op != 'reveal') throw _invalid;
        final nonce = _field(item, 'nonce');
        if (_commitment != _hash('airsub/1/commit|$pin|$nonce')) throw _invalid;
        _showCode(nonce, _hostRandom);
      case _Stage.waiting:
        if (incoming && op == 'confirm') {
          _remoteOk = true;
          await _issueIfReady();
        } else if (!incoming && _localOk && op == 'paired') {
          _stage = _Stage.saving;
          final secret = _field(item, 'key');
          if (base64Url.decode(secret).length != 32) throw _invalid;
          await _remember(secret);
          await send({'op': 'ok'});
          await _connected();
        } else {
          throw _invalid;
        }
      case _Stage.issued:
        if (op != 'ok' || pairing == null) throw _invalid;
        await _connected();
      case _Stage.profile:
        if (op != 'name') throw _invalid;
        await _readProfile(item);
        await _goLive();
      default:
        throw _invalid;
    }
  }

  // The short authentication string binds a fresh nonce from each side
  // to the actual TLS certificate. The listener commits before the dialer
  // contributes its nonce, and the user must compare both screens.
  void _showCode(String server, String client) {
    if (_closed) return;
    _timeout(120);
    _stage = _Stage.waiting;
    final digest = _hash('airsub/1/code|$pin|$server|$client');
    code = (int.parse(digest.substring(0, 12), radix: 16) % 1000000)
        .toString()
        .padLeft(6, '0');
    owner.onChanged();
  }

  Future<void> confirm() async {
    if (_stage != _Stage.waiting || _localOk || _closed) return;
    _localOk = true;
    code = null;
    owner.onChanged();
    if (incoming) {
      await _issueIfReady();
    } else {
      await send({'op': 'confirm'});
    }
  }

  Future<void> reject() async {
    if (online || _closed) return;
    await send({'op': 'reject'});
    close();
  }

  Future<void> _issueIfReady() async {
    if (!_localOk || !_remoteOk || _closed || _stage != _Stage.waiting) return;
    _stage = _Stage.saving;
    final key = _random();
    try {
      await _remember(key);
      if (_closed) return;
      _stage = _Stage.issued;
      await send({'op': 'paired', 'key': key});
    } on FileSystemException catch (error) {
      close('配对信息保存失败，请确认本机有可用空间', error);
    }
  }

  Future<void> _remember(
    String key, [
    Uint8List? avatar,
    String? groupPin,
    int? groupPort,
  ]) async {
    if (_closed) return;
    // A temporary local route (for instance a USB debug connection)
    // must not replace the last usable LAN address of a saved pairing.
    final previous = owner._peer;
    final savedIp =
        previous != null &&
            previous.key == key &&
            socket.remoteAddress.isLoopback
        ? previous.ip
        : ip;
    final peer = _Peer(
      peerName!,
      savedIp,
      pin,
      key,
      avatar,
      groupPin: groupPin,
      groupPort: groupPort ?? 47871,
    );
    await owner._store.savePeer(peer);
  }

  Future<void> _connected() async {
    if (_closed) return;
    final peer = owner._peer;
    if (peer == null) throw _credentialError;
    if (_profiles) {
      // Both endpoints have authenticated. Read in parallel with the write so
      // two large thumbnails cannot fill both TLS send buffers and deadlock.
      _stage = _Stage.profile;
      _timeout(30);
      _writeProfile();
      return;
    }
    if (peer.name != peerName || peer.ip != ip || peer.avatar != null) {
      await _remember(peer.key);
    }
    await _goLive();
  }

  Future<void> _goLive() async {
    if (_closed) return;
    _deadline?.cancel();
    _stage = _Stage.live;
    if (!group) owner._stopServices();
    owner.systemLog?.record(LogEvent.session);
    _sizeSendBuffer();
    if (!group) {
      owner._nearby.clear();
      owner._qrTicket = null;
      if (_profileDirty) syncProfile();
    }
    _heartbeat = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_activity.elapsed.inSeconds > 42) {
        close('设备连接超时');
      } else {
        unawaited(send({'op': 'ping'}));
      }
    });
    _activity.reset();
    if (group) {
      owner.groups._connected(this);
      syncProfile();
    } else {
      owner.onChanged();
    }
  }

  void close([String? reason, Exception? storageError]) {
    if (_closed) return;
    if (storageError != null) {
      owner.systemLog?.failure(
        LogEvent.storage,
        storageError,
        prompt: true,
        throttle: true,
      );
    } else if (reason != null) {
      final code = switch (reason) {
        '二维码已失效，请重新扫码' => LogCode.expired,
        '对方取消了配对' => LogCode.cancelled,
        '设备连接超时' || _tooSlow => LogCode.timeout,
        _ => LogCode.interrupted,
      };
      owner.systemLog?.record(
        LogEvent.session,
        code: code,
        level: code == LogCode.cancelled ? LogLevel.info : LogLevel.warning,
        throttle: true,
      );
    }
    _closed = true;
    _deadline?.cancel();
    _heartbeat?.cancel();
    _out?.finish(reason ?? '连接已断开');
    for (final ack in _receiptAcks.values) {
      if (!ack.isCompleted) ack.complete(false);
    }
    _receiptAcks.clear();
    socket.destroy();
    if (group) {
      owner.groups._detach(this);
    } else {
      owner._detach(this, reason);
    }
  }
}
