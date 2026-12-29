part of 'lan_link.dart';

class _Outbound {
  _Outbound(this.id);
  final String id;
  final accepted = Completer<void>();
  final result = Completer<String?>();

  void finish([String? reason]) {
    if (!accepted.isCompleted) accepted.complete();
    if (!result.isCompleted) result.complete(reason);
  }
}

class _Incoming {
  _Incoming(this.id, this.name, this.size, this.part, this.writer);
  final String id, name;
  final int size;
  final File part;
  final RandomAccessFile writer;
  int bytes = 0;
  bool closed = false;
  bool canceled = false;
  final stopwatch = Stopwatch()..start();

  static Future<_Incoming> open(
    Directory inbox,
    String id,
    String name,
    int size,
  ) async {
    await inbox.create(recursive: true);
    final file = File(p.join(inbox.path, '.airsub-${_random(18)}.part'));
    await file.create(exclusive: true);
    try {
      final writer = await file.open(mode: FileMode.writeOnly);
      return _Incoming(id, name, size, file, writer);
    } catch (_) {
      try {
        await file.delete();
      } on FileSystemException {
        /* Gone already. */
      }
      rethrow;
    }
  }

  Future<File> commit(Directory inbox) async {
    await writer.flush();
    await writer.close();
    closed = true;
    final base = p.basenameWithoutExtension(name);
    final ext = p.extension(name);
    for (var i = 0; i < 10000; i++) {
      final candidate = i == 0 ? name : '$base ($i)$ext';
      final target = File(p.join(inbox.path, candidate));
      // Reserve with exclusive create instead of exists-then-write. Never
      // open an existing file for writing, including a preexisting link.
      try {
        await target.create(exclusive: true);
      } on PathExistsException {
        continue;
      }
      try {
        return await part.rename(target.path);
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
      if (reason != null) throw LanException(reason);
    } on TimeoutException {
      await _abort(id);
      close(_tooSlow);
      throw const LanException(_tooSlow);
    } on FileSystemException {
      await _abort(id);
      throw const LanException('源文件无法读取或已移动');
    } finally {
      _out = null;
    }
  }

  Future<void> sendText(String id, String text) =>
      _sending(id, (outbound) async {
        if (text.isEmpty || utf8.encode(jsonEncode(text)).length > _maxText) {
          throw const LanException('文字为空或过长，请改用文件发送');
        }
        await send({'op': 'text', 'id': id, 'text': text});
      });

  Future<void> sendFile(String id, File file, String name) =>
      _sending(id, (outbound) async {
        final size = await file.length();
        if (outbound.result.isCompleted) return;
        await send({
          'op': 'offer',
          'id': id,
          'name': _fileName(name),
          'size': size,
        });
        await outbound.accepted.future.timeout(const Duration(seconds: 30));
        if (outbound.result.isCompleted) return;
        final reader = await file.open();
        try {
          var bytes = 0;
          final timer = Stopwatch()..start();
          owner.onProgress(id, 0, size);
          while (bytes < size && !outbound.result.isCompleted) {
            final data = await reader.read(min(size - bytes, _chunk));
            if (outbound.result.isCompleted) return;
            if (data.isEmpty) {
              await _abort(id);
              throw const LanException('传输期间源文件发生变化');
            }
            await _write(data, binary: true);
            bytes += data.length;
            if (timer.elapsedMilliseconds >= 90 || bytes == size) {
              owner.onProgress(id, bytes, size);
              timer.reset();
            }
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
      _in!.canceled = true;
      unawaited(send({'op': 'failed', 'id': id, 'reason': '对方取消了传输'}));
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
          outgoing.accepted.complete();
        }
      case 'delivered':
        if (outgoing?.id == id) outgoing!.finish();
      case 'failed':
        if (outgoing?.id == id) {
          outgoing!.finish(_field(record, 'reason', max: 72));
          await _abort(id);
        }
      case 'text':
      case 'offer':
        if (_in != null) throw _invalid;
        if (owner.hasMessage?.call(id) == true) {
          await send({'op': 'delivered', 'id': id});
          return;
        }
        if (op == 'text') {
          final text = _field(record, 'text', max: _maxText);
          await _deliver(LanMessage(id: id, text: text));
        } else {
          final size = record['size'];
          if (size is! int || size < 0) throw _invalid;
          final name = _fileName(_field(record, 'name', max: 1024));
          try {
            _in = await _Incoming.open(owner.inbox, id, name, size);
            owner.onProgress(id, 0, size);
            await send({'op': 'ready', 'id': id});
          } on FileSystemException {
            await send({'op': 'failed', 'id': id, 'reason': '接收端无法创建文件'});
          }
        }
      case 'abort':
        if (_in?.id == id) {
          owner.onProgress(id, -1, _in!.size);
          await _in!.discard();
          _in = null;
        }
      case 'end':
        if (_in?.id != id) return;
        final current = _in!;
        _in = null;
        if (current.canceled || _closed || current.bytes != current.size) {
          owner.onProgress(id, -1, current.size);
          await current.discard();
          await send({'op': 'failed', 'id': id, 'reason': '传输中断，请重试'});
          return;
        }
        try {
          final file = await current.commit(owner.inbox);
          await _deliver(
            LanMessage(
              id: id,
              name: p.basename(file.path),
              path: file.path,
              size: current.size,
            ),
          );
        } on FileSystemException {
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
    if (inbound == null || inbound.canceled) return;
    if (inbound.bytes + data.length > inbound.size) throw _invalid;
    try {
      await inbound.writer.writeFrom(data);
      inbound.bytes += data.length;
      if (inbound.stopwatch.elapsedMilliseconds >= 90 ||
          inbound.bytes == inbound.size) {
        owner.onProgress(inbound.id, inbound.bytes, inbound.size);
        inbound.stopwatch.reset();
      }
    } on FileSystemException {
      _in = null;
      owner.onProgress(inbound.id, -1, inbound.size);
      await inbound.discard();
      await send({
        'op': 'failed',
        'id': inbound.id,
        'reason': '接收端写入失败，请检查可用空间',
      });
    }
  }

  Future<void> _deliver(LanMessage message) async {
    try {
      await owner.onMessage(message);
      await send({'op': 'delivered', 'id': message.id});
    } catch (_) {
      await send({'op': 'failed', 'id': message.id, 'reason': '接收端保存记录失败'});
    }
  }
}
