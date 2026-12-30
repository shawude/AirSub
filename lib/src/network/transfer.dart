part of 'lan_link.dart';

class _Outbound {
  _Outbound(this.id);
  final String id;
  final accepted = Completer<void>();
  int offset = 0;
  String? prefix;
  final result = Completer<String?>();

  void finish([String? reason]) {
    if (!accepted.isCompleted) accepted.complete();
    if (!result.isCompleted) result.complete(reason);
  }
}

class _Incoming {
  _Incoming(
    this.id,
    this.name,
    this.size,
    this.part,
    this.writer,
    this.sentAt,
    this.burnSeconds,
    this.replyTo,
    this.video,
    this.photoGroup,
    this.destination,
    this.resumable,
    this.bytes,
    this.prefix,
    this.protectedSink,
  );
  final DateTime? sentAt;
  final int burnSeconds;
  final String? replyTo;
  final bool video;
  final PhotoGroup? photoGroup;
  final String id, name;
  final int size;
  final PrivatePayloadSink? protectedSink;
  final File part;
  final RandomAccessFile writer;
  final Directory destination;
  final bool resumable;
  int bytes;
  String? prefix;
  bool closed = false;
  bool canceled = false;
  final stopwatch = Stopwatch()..start();
  Future<void>? _pendingWrite;
  FileSystemException? _writeError;

  Future<void> drain() async {
    await _pendingWrite;
    _pendingWrite = null;
    if (_writeError case final error?) throw error;
  }

  // _decode alternates between two buffers. Hold only the last frame
  // until its disk write completes, overlapping I/O with TLS reception.
  Future<void> append(Uint8List frame) async {
    if (protectedSink case final sink?) {
      await sink.add(frame);
      bytes += frame.length;
      return;
    }
    // Phone-to-PC trials favoured back-pressure at every frame on the
    // Windows sink. Keep that cadence and reuse the decoder's storage.
    if (Platform.isWindows) {
      await writer.writeFrom(frame);
      bytes += frame.length;
      return;
    }
    if (_pendingWrite != null) await drain();
    if (canceled) return;
    _pendingWrite = writer
        .writeFrom(frame)
        .then<void>(
          (_) {},
          onError: (Object err) {
            _writeError = err is FileSystemException
                ? err
                : const FileSystemException('写入失败');
          },
        );
    bytes += frame.length;
  }

  static Future<_Incoming> open(
    Directory inbox,
    String id,
    String name,
    int size,
    DateTime? sentAt,
    int burnSeconds,
    String? replyTo,
    bool video,
    PhotoGroup? photoGroup,
    File? retained,
    PrivatePayload? payload,
  ) async {
    await inbox.create(recursive: true);
    final file =
        retained ?? File(p.join(inbox.path, '.airsub-${_random(18)}.part'));
    var offset = 0;
    String? digest;
    if (retained != null) {
      await file.parent.create(recursive: true);
      final kind = await FileSystemEntity.type(file.path, followLinks: false);
      if (kind == FileSystemEntityType.file) {
        final info = await file.stat();
        if (info.size > 0 &&
            info.size <= size &&
            DateTime.now().difference(info.modified) < _keepPartial) {
          offset = info.size;
          digest = await _prefixDigest(file, offset);
          if (digest == null) offset = 0;
        }
      } else if (kind != FileSystemEntityType.notFound) {
        throw const FileSystemException('无法使用暂存目录');
      } else {
        await file.create(exclusive: true);
      }
    } else {
      await file.create(exclusive: true);
    }
    try {
      final writer = await file.open(
        mode: offset == 0 ? FileMode.writeOnly : FileMode.writeOnlyAppend,
      );
      return _Incoming(
        id,
        name,
        size,
        file,
        writer,
        sentAt,
        burnSeconds,
        replyTo,
        video,
        photoGroup,
        inbox,
        retained != null,
        offset,
        digest,
        payload == null ? null : PrivatePayloadSink(payload, writer, size),
      );
    } catch (_) {
      if (offset == 0) {
        try {
          await file.delete();
        } on FileSystemException {
          // Already removed.
        }
      }
      rethrow;
    }
  }

  Future<void> reset() async {
    if (!resumable || prefix == null || _pendingWrite != null) throw _invalid;
    await writer.truncate(0);
    await writer.setPosition(0);
    bytes = 0;
    prefix = null;
    stopwatch.reset();
  }

  Future<void> disconnected() async {
    if (!resumable || canceled || bytes == 0) return discard();
    try {
      await drain();
      await writer.flush();
      await writer.close();
      closed = true;
    } on FileSystemException {
      await discard();
    }
  }

  Future<File> commit() async {
    await drain();
    await writer.flush();
    await writer.close();
    closed = true;
    if (burnSeconds != 0 &&
        !await _privateMedia(
          part.path,
          name,
          video: video,
          payload: protectedSink?.payload,
        )) {
      throw const FileSystemException('阅后媒体格式不匹配');
    }
    final marker = protectedSink == null ? '' : PrivatePayload.marker;
    final base = p.basenameWithoutExtension(name);
    final ext = p.extension(name);
    for (var i = 0; i < 10000; i++) {
      final candidate = i == 0 ? name : '$base ($i)$ext';
      final target = File(
        p.join(
          destination.path,
          burnSeconds == 0
              ? candidate
              : '${_random(18)}$marker${ext.toLowerCase()}',
        ),
      );
      // Reserve with exclusive create instead of exists-then-write. Never
      // open an existing file for writing, including a preexisting link.
      try {
        await target.create(exclusive: true);
      } on PathExistsException {
        continue;
      }
      try {
        return await _moveCompleted(part, target);
      } catch (_) {
        try {
          await target.delete();
        } on FileSystemException {
          /* Best effort. */
        }
        rethrow;
      }
    }
    throw const FileSystemException('没有可用文件名');
  }

  Future<void> discard() async {
    protectedSink?.clear();
    await _pendingWrite;
    if (!closed) {
      try {
        await writer.close();
      } on FileSystemException {
        /* Already closed. */
      }
      closed = true;
    }
    try {
      await part.delete();
    } on FileSystemException {
      /* Already moved. */
    }
  }
}

String _fileName(String incoming) {
  var name = p.posix.basename(incoming.replaceAll('\\', '/')).trim();
  name = name.replaceAll(
    RegExp(r'[\x00-\x1f\x7f<>:"/\\|?*\u202a-\u202e\u2066-\u2069]'),
    '_',
  );
  name = name
      .replaceFirst(RegExp(r'^[. ]+'), '')
      .replaceFirst(RegExp(r'[. ]+$'), '');
  if (name.isEmpty) name = '收到的文件';
  if (RegExp(
    r'^(con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³])[ ]*(\.|$)',
    caseSensitive: false,
  ).hasMatch(name)) {
    name = '_$name';
  }
  if (utf8.encode(name).length > 190) {
    var ext = p.extension(name);
    if (utf8.encode(ext).length > 22) ext = '';
    final prefix = StringBuffer();
    var length = 0;
    for (final rune in p.basenameWithoutExtension(name).runes) {
      length += utf8.encode(String.fromCharCode(rune)).length;
      if (length > 164) break;
      prefix.writeCharCode(rune);
    }
    name = '$prefix$ext'.replaceFirst(RegExp(r'[. ]+$'), '');
  }
  return name;
}

extension _Transfer on _Session {
  Future<void> _sending(
    String id,
    Future<void> Function(_Outbound) action,
  ) async {
    if (!online) throw const LanException('设备尚未连接');
    if (_out != null) throw const LanException('请等待上一条消息发送完成');
    if (id.isEmpty || id.length > 128) throw const LanException('消息编号无效');
    final outbound = _Outbound(id);
    _out = outbound;
    try {
      await action(outbound);
      final reason = await outbound.result.future.timeout(
        const Duration(seconds: 45),
      );
      if (reason == const TransferDeclined().message) {
        throw const TransferDeclined();
      }
      if (reason != null) throw LanException(reason);
    } on TimeoutException {
      await _abort(id);
      close(_tooSlow);
      throw const LanException(_tooSlow);
    } on VaultUnavailable {
      await _abort(id);
      throw const LanException('阅后文件无法解锁');
    } on FileSystemException {
      await _abort(id);
      throw const LanException('源文件无法读取或已移动');
    } finally {
      _out = null;
    }
  }

  void _checkBurn(int seconds) {
    if (seconds != 0 && (!_validDuration(seconds) || !_privateMessages)) {
      throw const LanException('当前连接不支持此阅后即焚设置');
    }
  }

  Future<void> sendText(
    String id,
    String text,
    DateTime sentAt,
    int burnSeconds,
    String? replyTo,
  ) => _sending(id, (outbound) async {
    _checkBurn(burnSeconds);
    if (text.isEmpty || utf8.encode(jsonEncode(text)).length > _maxText) {
      throw const LanException('文字为空或过长，请改用文件发送');
    }
    // A private payload never uses a legacy ordinary text/offer opcode.
    await send({
      'op': burnSeconds == 0 ? 'text' : 'burnText',
      'id': id,
      'sentUs': sentAt.microsecondsSinceEpoch,
      'replyTo': ?_replyId(id, replyTo),
      if (burnSeconds != 0) 'burnSeconds': burnSeconds,
      'text': text,
    });
  });

  Future<void> sendFile(
    String id,
    File file,
    String name,
    DateTime sentAt,
    int burnSeconds,
    String? replyTo,
    bool video,
    PhotoGroup? photoGroup,
  ) => _sending(id, (outbound) async {
    _checkBurn(burnSeconds);
    if (video && (burnSeconds == 0 || !_privateVideo)) {
      throw const LanException('当前连接不支持阅后即焚视频');
    }
    final key = owner._store.vault;
    final payload =
        burnSeconds != 0 &&
            key != null &&
            p.isWithin(owner._burn.path, file.path) &&
            PrivatePayload.encrypted(file.path)
        ? PrivatePayload(key, id)
        : null;
    final stored = await file.length();
    final size = payload == null ? stored : PrivatePayload.clearLength(stored);
    final resumable = burnSeconds == 0 && size >= _resumeMinimum;
    var wireName = _fileName(name);
    if (burnSeconds != 0) {
      final ext = p.extension(name).toLowerCase();
      if (!_mediaAllowed(ext, size, video) ||
          !await _privateMedia(
            file.path,
            name,
            video: video,
            payload: payload,
          )) {
        throw LanException(
          video ? '请选择支持的视频，最大 512 MiB' : '请选择支持的图片，最大 32 MiB',
        );
      }
      wireName = video ? 'video$ext' : 'image$ext';
    }
    if (outbound.result.isCompleted) return;
    await send({
      'op': video
          ? 'burnVideo'
          : burnSeconds == 0
          ? 'offer'
          : 'burnOffer',
      'sentUs': sentAt.microsecondsSinceEpoch,
      'replyTo': ?_replyId(id, replyTo),
      if (burnSeconds != 0) 'burnSeconds': burnSeconds,
      'id': id,
      'name': wireName,
      if (burnSeconds == 0) 'photos': ?photoGroup?.toMap(),
      if (resumable) 'resume': true,
      'size': size,
    });
    await outbound.accepted.future.timeout(const Duration(seconds: 30));
    if (outbound.result.isCompleted) return;
    final reader = await file.open();
    try {
      var bytes = 0;
      if (resumable && outbound.offset > 0) {
        if (outbound.offset <= size &&
            await _prefixDigest(file, outbound.offset) == outbound.prefix) {
          await reader.setPosition(outbound.offset);
          bytes = outbound.offset;
        } else {
          await send({'op': 'restart', 'id': id});
        }
        if (outbound.result.isCompleted) return;
      }
      final timer = Stopwatch()..start();
      _progress(id, bytes, size);
      // On the phone, keep single-frame writes: large bursts hurt Wi-Fi
      // upload latency. Desktop can read ahead while a batch is flushing.
      final batch = Platform.isAndroid ? _chunk : _fileBatch;
      Future<void>? flushing;
      void report() {
        if ((timer.elapsedMilliseconds >= 90 || bytes == size) &&
            !outbound.result.isCompleted) {
          _progress(id, bytes, size);
          timer.reset();
        }
      }

      while (bytes < size && !outbound.result.isCompleted) {
        final data = payload == null
            ? await reader.read(min(size - bytes, batch))
            : await payload.readRecord(reader, size, bytes);
        if (flushing != null) {
          await flushing;
          report();
        }
        if (outbound.result.isCompleted) return;
        if (data.isEmpty) {
          await _abort(id);
          throw const LanException('传输期间源文件发生变化');
        }
        final write = _write(data, binary: true);
        bytes += data.length;
        if (Platform.isAndroid) {
          await write;
          report();
        } else {
          flushing = write;
        }
      }
      if (flushing != null) {
        await flushing;
        report();
      }
      if (!outbound.result.isCompleted) {
        await send({'op': 'end', 'id': id});
      }
    } finally {
      await reader.close();
    }
  });

  Future<void> _abort(String id) => send({'op': 'abort', 'id': id});

  void cancel(String id) {
    final current = _out;
    if (current != null && current.id == id && !current.result.isCompleted) {
      current.finish('传输已取消');
      unawaited(_abort(id));
    } else if (_in?.id == id) {
      if (_in!.canceled) return;
      _in!.canceled = true;
      owner._declined.add((_scope, id));
      _progress(id, -1, _in!.size);
      unawaited(
        send({
          'op': 'failed',
          'id': id,
          'reason': const TransferDeclined().message,
        }),
      );
    }
  }

  Future<void> _receive(String op, _Json record) async {
    final id = _field(record, 'id', max: 128);
    final outgoing = _out;
    switch (op) {
      case 'ready':
        if (outgoing != null &&
            outgoing.id == id &&
            !outgoing.accepted.isCompleted) {
          final offset = record['offset'];
          final prefix = record['prefix'];
          if (offset is int &&
              offset > 0 &&
              prefix is String &&
              _hashText.hasMatch(prefix)) {
            outgoing.offset = offset;
            outgoing.prefix = prefix;
          }
          outgoing.accepted.complete();
        }
      case 'restart':
        final current = _in;
        if (current == null || current.id != id) return;
        await current.reset();
        _progress(id, 0, current.size);
      case 'delivered':
        if (outgoing?.id == id) outgoing!.finish();
      case 'failed':
        if (outgoing?.id == id) {
          outgoing!.finish(_field(record, 'reason', max: 72));
          await _abort(id);
        }
      case 'text':
      case 'offer':
      case 'burnText':
      case 'burnOffer':
      case 'burnVideo':
        if (_in != null || (group && !route!.accepts(id))) throw _invalid;
        final video = op == 'burnVideo';
        final private = video || op == 'burnText' || op == 'burnOffer';
        final seconds = record.containsKey('burnSeconds')
            ? record['burnSeconds']
            : 0;
        final at = _timeValue(record['sentUs']);
        final replyTo = _replyId(id, record['replyTo']);
        if ((video && !_privateVideo) ||
            seconds is! int ||
            (private
                ? (!_privateMessages || !_validDuration(seconds) || at == null)
                : seconds != 0)) {
          await send({'op': 'failed', 'id': id, 'reason': '不支持此阅后即焚设置'});
          return;
        }
        if (owner._declined.contains((_scope, id))) {
          await send({
            'op': 'failed',
            'id': id,
            'reason': const TransferDeclined().message,
          });
          return;
        }
        if (owner.hasMessage?.call(id) == true) {
          await send({'op': 'delivered', 'id': id});
          return;
        }
        if (op == 'text' || op == 'burnText') {
          final text = _field(record, 'text', max: _maxText);
          await _deliver(
            LanMessage(
              id: id,
              text: text,
              sentAt: at,
              burnSeconds: seconds,
              replyTo: replyTo,
            ),
          );
        } else {
          final size = record['size'];
          if (size is! int || size < 0) throw _invalid;
          var name = _fileName(_field(record, 'name', max: 1024));
          if (private) {
            final ext = p.extension(name).toLowerCase();
            if (!_mediaAllowed(ext, size, video)) {
              await send({
                'op': 'failed',
                'id': id,
                'reason': video ? '不支持此视频或超过 512 MiB' : '不支持此图片或超过 32 MiB',
              });
              return;
            }
            name = video ? 'video$ext' : 'image$ext';
          }
          try {
            _in = await _Incoming.open(
              private ? owner._burn : owner.inbox,
              id,
              name,
              size,
              at,
              seconds,
              replyTo,
              video,
              private ? null : PhotoGroup.parse(record['photos']),
              !private && record['resume'] == true
                  ? owner._checkpoint(id, name, size, _scope)
                  : null,
              private && owner._store.vault != null
                  ? PrivatePayload(owner._store.vault!, id)
                  : null,
            );
            final offset = _in!.bytes;
            _progress(id, offset, size);
            if (_in!.canceled) return;
            await send({
              'op': 'ready',
              'id': id,
              if (offset > 0) 'offset': offset,
              if (offset > 0) 'prefix': _in!.prefix,
            });
          } on FileSystemException catch (error) {
            _receiveFailure(error);
            await send({'op': 'failed', 'id': id, 'reason': '接收端无法创建文件'});
          }
        }
      case 'abort':
        owner._declined.remove((_scope, id));
        if (_in?.id == id) {
          if (!_in!.canceled) _progress(id, -1, _in!.size);
          await _in!.discard();
          _in = null;
        }
      case 'end':
        if (_in?.id != id) return;
        final current = _in!;
        _in = null;
        if (current.canceled || _closed || current.bytes != current.size) {
          _progress(id, -1, current.size);
          await current.discard();
          await send({'op': 'failed', 'id': id, 'reason': '传输中断，请重试'});
          return;
        }
        try {
          final file = await current.commit();
          await _deliver(
            LanMessage(
              id: id,
              name: current.burnSeconds == 0
                  ? p.basename(file.path)
                  : current.name,
              sentAt: current.sentAt,
              burnSeconds: current.burnSeconds,
              replyTo: current.replyTo,
              photoGroup: current.photoGroup,
              video: current.video,
              path: file.path,
              size: current.size,
            ),
          );
        } on FileSystemException catch (error) {
          // Invalid private media also fails validation here, without an OS error.
          _receiveFailure(error, prompt: error.osError != null);
          await current.discard();
          await send({'op': 'failed', 'id': id, 'reason': '接收端无法保存文件'});
        }
      default:
        throw _invalid;
    }
  }

  Future<void> _receiveBytes(Uint8List data) async {
    final inbound = _in;
    // Ignore bytes already in flight when the receiver canceled a transfer.
    if (inbound == null) return;
    if (inbound.canceled) {
      // The next decode may reuse the previous frame's backing storage.
      await inbound._pendingWrite;
      return;
    }
    if (inbound.bytes + data.length > inbound.size) throw _invalid;
    try {
      inbound.prefix = null;
      await inbound.append(data);
      if (inbound.canceled) return;
      if (inbound.stopwatch.elapsedMilliseconds >= 90 ||
          inbound.bytes == inbound.size) {
        _progress(inbound.id, inbound.bytes, inbound.size);
        inbound.stopwatch.reset();
      }
    } on FileSystemException catch (error) {
      _receiveFailure(error);
      _in = null;
      _progress(inbound.id, -1, inbound.size);
      await inbound.discard();
      await send({
        'op': 'failed',
        'id': inbound.id,
        'reason': '接收端写入失败，请检查可用空间',
      });
    }
  }

  void _receiveFailure(Object error, {bool prompt = true}) {
    final interrupted = error is LanException;
    owner.systemLog?.failure(
      LogEvent.receive,
      error,
      code: interrupted ? LogCode.interrupted : null,
      warning: interrupted,
      prompt: prompt && !interrupted,
      throttle: true,
    );
  }

  Future<void> _deliver(LanMessage message) async {
    try {
      if (_closed && message.burnSeconds != 0) {
        throw const LanException('连接已断开');
      }
      if (group) {
        if (_closed || !owner.groups._current(this)) throw _invalid;
        await owner.onGroupMessage!(route!.room, route!.member, message);
      } else {
        await owner.onMessage(message);
      }
      owner.systemLog?.record(LogEvent.receive, throttle: true);
      await send({'op': 'delivered', 'id': message.id});
    } catch (error) {
      _receiveFailure(error);
      if ((group || message.burnSeconds != 0) && message.path != null) {
        try {
          await File(message.path!).delete();
        } on PathNotFoundException {
          // The receiver may already have discarded this private image.
        }
      }
      await send({'op': 'failed', 'id': message.id, 'reason': '接收端保存记录失败'});
    }
  }
}
