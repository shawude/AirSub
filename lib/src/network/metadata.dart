part of 'lan_link.dart';

const _maxPrivateImage = 32 * 1024 * 1024;
bool _validDuration(int seconds) => seconds >= 5 && seconds <= 60;

const _maxAvatar = 256 * 1024;
const _imageExtensions = {'.jpg', '.jpeg', '.png', '.gif', '.bmp', '.webp'};

bool _equalBytes(Uint8List? a, Uint8List? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _png(Uint8List bytes) =>
    bytes.length >= 33 &&
    ByteData.sublistView(bytes).getUint64(0) == 0x89504e470d0a1a0a &&
    ByteData.sublistView(bytes).getUint32(8) == 13 &&
    ByteData.sublistView(bytes).getUint32(12) == 0x49484452;

Uint8List? _thumbnail(Uint8List? bytes) {
  if (bytes == null || bytes.length > _maxAvatar || !_png(bytes)) return null;
  // Limit decoded dimensions as well as transport bytes. Only static PNGs
  // with complete IHDR, IDAT and IEND chunks are eligible for the avatar.
  final data = ByteData.sublistView(bytes);
  final w = data.getUint32(16), h = data.getUint32(20);
  if (w == 0 || h == 0 || w > 1024 || h > 1024) return null;
  var image = false;
  for (var pos = 33; pos + 12 <= bytes.length;) {
    final length = data.getUint32(pos), tag = data.getUint32(pos + 4);
    pos += 12 + length;
    if (pos > bytes.length || tag == 0x6163544c || tag == 0x49484452) {
      return null;
    }
    if (tag == 0x49444154 && length > 0) image = true;
    if (tag == 0x49454e44) {
      if (!image || length != 0 || pos != bytes.length) return null;
      return Uint8List.fromList(bytes).asUnmodifiableView();
    }
  }
  return null;
}

Uint8List? _readAvatar(Object? value) {
  if (value is! String || value.length > ((_maxAvatar + 2) ~/ 3) * 4) {
    return null;
  }
  try {
    return _thumbnail(base64Decode(value));
  } on FormatException {
    return null;
  }
}

/// Reject extension mismatches on both sides of a private picture transfer.
/// The renderer is still responsible for handling a corrupt image safely.
Future<bool> _imageSignature(File file, String name) async {
  final ext = p.extension(name).toLowerCase();
  if (!_imageExtensions.contains(ext)) return false;
  final source = await file.open();
  try {
    final bytes = await source.read(64);
    if (bytes.length < 12) return false;
    final data = ByteData.sublistView(bytes);
    return switch (ext) {
      '.png' => _png(bytes),
      '.jpg' || '.jpeg' => data.getUint16(0) == 0xffd8 && bytes[2] == 0xff,
      '.webp' =>
        data.getUint32(0) == 0x52494646 && data.getUint32(8) == 0x57454250,
      '.bmp' => data.getUint16(0) == 0x424d,
      '.gif' =>
        data.getUint32(0) == 0x47494638 &&
            (bytes[4] == 55 || bytes[4] == 57) &&
            bytes[5] == 97,
      _ => false,
    };
  } finally {
    await source.close();
  }
}

DateTime? _timeValue(Object? value) {
  if (value is! int || value < 0 || value > 253402300799999999) return null;
  return DateTime.fromMicrosecondsSinceEpoch(value);
}

extension _Metadata on _Session {
  // Protocol v1 peers ignore unrecognized fields. Do not expose the image
  // in the handshake, discovery packets, or any pre-approval message.
  _Json get _hello => {
    'name': owner._name,
    'features': [
      'avatar-png',
      if (owner.onReceipt != null) ...['receipts', 'burn-5-60'],
    ],
  };

  void _negotiate(_Json item) {
    peerName = _displayName(_field(item, 'name'));
    final caps = item['features'];
    if (caps is! List) return;
    _profiles = caps.contains('avatar-png');
    _receipts = owner.onReceipt != null && caps.contains('receipts');
    _privateMessages = _receipts && caps.contains('burn-5-60');
  }

  void syncProfile() {
    if (!online) {
      _profileDirty = true;
    } else {
      _writeProfile();
    }
  }

  void _writeProfile() {
    _profileDirty = false;
    final avatar = owner._avatar;
    unawaited(
      send({
        'op': 'name',
        'name': owner._name,
        if (_profiles && avatar != null) 'avatar': base64Encode(avatar),
      }),
    );
  }

  Future<void> _readProfile(_Json item) async {
    final peer = owner._peer;
    if (peer == null) throw _credentialError;
    peerName = _displayName(_field(item, 'name'));
    final avatar = _profiles ? _readAvatar(item['avatar']) : null;
    if (peer.name != peerName ||
        peer.ip != ip ||
        !_equalBytes(peer.avatar, avatar)) {
      await _remember(peer.key, avatar);
      if (online) owner.onChanged();
    }
  }

  bool _receiptAllowed(String type) => switch (type) {
    'read' => _receipts,
    'opened' || 'burned' => _privateMessages,
    _ => false,
  };

  Future<void> receipt(String id, String type, DateTime at) async {
    if (!online || !_receiptAllowed(type)) {
      throw const LanException('当前连接不支持此回执');
    }
    if (id.isEmpty ||
        id.length > 128 ||
        _timeValue(at.microsecondsSinceEpoch) == null) {
      throw const LanException('回执信息无效');
    }
    // Every attempt gets its own token. A late ACK cannot complete a retry
    // or collide with a message delivery ACK using the same entry ID.
    final token = _random(16);
    final result = Completer<bool>();
    _receiptAcks[token] = result;
    try {
      await send({
        'op': 'receipt',
        'token': token,
        'id': id,
        'type': type,
        'atUs': at.microsecondsSinceEpoch,
      });
      final ok = await result.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => false,
      );
      if (!ok) throw const LanException('回执暂未确认');
    } finally {
      _receiptAcks.remove(token);
    }
  }

  void _acceptReceipt(String op, _Json item) {
    final token = _field(item, 'token', max: 64);
    if (op == 'receiptAck') {
      final waiter = _receiptAcks.remove(token);
      if (waiter != null && !waiter.isCompleted) {
        waiter.complete(item['ok'] == true);
      }
      return;
    }
    final id = _field(item, 'id', max: 128);
    final type = _field(item, 'type', max: 16);
    final at = _timeValue(item['atUs']);
    Future<void> confirm(bool ok) =>
        send({'op': 'receiptAck', 'token': token, 'ok': ok});
    if (at == null || !_receiptAllowed(type) || _receiptBacklog >= 512) {
      unawaited(confirm(false));
      return;
    }
    final key = (id, type, at.microsecondsSinceEpoch);
    // Preserve receipt order without holding up normal message/data ACKs.
    // The app persists cross-connection deduplication and retry state.
    _receiptBacklog++;
    _receiptQueue = _receiptQueue.then((_) async {
      try {
        if (!online) return;
        if (!_applied.contains(key)) {
          await owner.onReceipt!(id, type, at);
          if (_applied.length >= 512) _applied.remove(_applied.first);
          _applied.add(key);
        }
        await confirm(true);
      } catch (_) {
        await confirm(false);
      } finally {
        _receiptBacklog--;
      }
    });
  }
}
