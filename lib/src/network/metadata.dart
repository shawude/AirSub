part of 'lan_link.dart';

const _actionsFeature = 'message-actions-v1';
const _videoFeature = 'burn-video-v1';
const _maxPrivateVideo = 512 * 1024 * 1024;
const _videoExtensions = {'.mp4', '.mov', '.m4v', '.webm', '.mkv'};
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

/// Check the same size, extension and magic bytes before sending or sealing.
/// This does not assert that every codec in the container can be played.
Future<bool> isBurnImageFile(String path, {String? name}) =>
    _privateMedia(path, name, video: false);

Future<bool> isBurnVideoFile(String path, {String? name}) =>
    _privateMedia(path, name, video: true);

bool _mediaAllowed(String ext, int size, bool video) =>
    size > 0 &&
    (video
        ? size <= _maxPrivateVideo && _videoExtensions.contains(ext)
        : size <= _maxPrivateImage && _imageExtensions.contains(ext));

bool _videoSignature(Uint8List bytes, String ext) {
  final data = ByteData.sublistView(bytes);
  if (ext == '.webm' || ext == '.mkv') {
    if (data.getUint32(0) != 0x1a45dfa3) return false;
    // The EBML DocType element distinguishes Matroska/WebM from generic EBML.
    final doc = ext == '.webm' ? 'webm' : 'matroska';
    final marker = String.fromCharCodes([
      0x42,
      0x82,
      0x80 + doc.length,
      ...doc.codeUnits,
    ]);
    return String.fromCharCodes(bytes).contains(marker);
  }
  // Registered ISO base-media/QuickTime file types. Do not admit an HEIF,
  // AVIF or M4A file merely because it has a file type box too.
  final length = data.getUint32(0);
  if (length < 16 ||
      length > bytes.length ||
      length % 4 != 0 ||
      data.getUint32(4) != 0x66747970) {
    return false;
  }
  final brand = String.fromCharCodes(bytes, 8, 12);
  return const {
    'isom',
    'iso2',
    'iso3',
    'iso4',
    'iso5',
    'iso6',
    'iso7',
    'iso8',
    'iso9',
    'mp41',
    'mp42',
    'mp71',
    'avc1',
    'hvc1',
    'M4V ',
    'M4VH',
    'M4VP',
    'qt  ',
    'dash',
    'MSNV',
    'XAVC',
  }.contains(brand);
}

Future<bool> _privateMedia(
  String path,
  String? name, {
  required bool video,
  PrivatePayload? payload,
}) async {
  final ext = p.extension(name ?? path).toLowerCase();
  RandomAccessFile? source;
  try {
    source = await File(path).open();
    final stored = await source.length();
    final size = payload == null ? stored : PrivatePayload.clearLength(stored);
    if (!_mediaAllowed(ext, size, video)) return false;
    final bytes = payload == null
        ? await source.read(video ? 4096 : 64)
        : await payload.readRecord(source, size, 0);
    if (video) return bytes.length >= 12 && _videoSignature(bytes, ext);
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
  } on VaultUnavailable {
    return false;
  } on FileSystemException {
    return false;
  } finally {
    await source?.close();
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
    'name': owner.discoveryName,
    'features': [
      'avatar-png',
      if (owner.onReceipt != null) ...[
        'receipts',
        'burn-5-60',
        _actionsFeature,
        _videoFeature,
      ],
    ],
  };

  void _negotiate(_Json item) {
    peerName = _displayName(_field(item, 'name'));
    final caps = item['features'];
    if (caps is! List) return;
    _profiles = caps.contains('avatar-png');
    _receipts = owner.onReceipt != null && caps.contains('receipts');
    _privateMessages = _receipts && caps.contains('burn-5-60');
    _actions = _privateMessages && caps.contains(_actionsFeature);
    _privateVideo = _privateMessages && caps.contains(_videoFeature);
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
        if (!group && owner.onGroupMessage != null) ...{
          'groupPin': owner._identity!.pin,
          'groupPort': owner.port,
        },
        if (_profiles && avatar != null) 'avatar': base64Encode(avatar),
      }),
    );
  }

  Future<void> _readProfile(_Json item) async {
    if (group) {
      owner.groups._profile(
        this,
        _displayName(_field(item, 'name')),
        _readAvatar(item['avatar']),
      );
      return;
    }
    final peer = owner._peer;
    if (peer == null) throw _credentialError;
    peerName = _displayName(_field(item, 'name'));
    final avatar = _profiles ? _readAvatar(item['avatar']) : null;
    final advertised = item['groupPin'];
    final service = item['groupPort'];
    final groupPin =
        advertised is String &&
            _pinPattern.hasMatch(advertised) &&
            advertised != owner._identity!.pin &&
            (incoming || advertised == pin) &&
            service is int &&
            service > 0 &&
            service <= 65535 &&
            (owner.loopbackOnly || service == 47871)
        ? advertised
        : null;
    final groupPort = groupPin == null ? 47871 : service as int;
    if (peer.name != peerName ||
        peer.ip != ip ||
        peer.groupPin != groupPin ||
        peer.groupPort != groupPort ||
        !_equalBytes(peer.avatar, avatar)) {
      await _remember(peer.key, avatar, groupPin, groupPort);
      if (groupPin != null) owner.groups._rememberPath(groupPin, ip, groupPort);
      owner.groups._wake();
      if (online) owner.onChanged();
    }
  }

  String? _replyId(String id, Object? value) {
    if ((!_actions && !group) ||
        value is! String ||
        value.isEmpty ||
        value.length > 128 ||
        value == id ||
        value.contains(RegExp(r'[\s\x00-\x1f\x7f]'))) {
      return null;
    }
    return value;
  }

  bool _validSeal(String type) {
    if (!type.startsWith('seal:') || type.length > 7) return false;
    final seconds = int.tryParse(type.substring(5));
    return seconds != null &&
        _validDuration(seconds) &&
        type == 'seal:$seconds';
  }

  bool _receiptAllowed(String type) => switch (type) {
    'read' => _receipts,
    'opened' || 'burned' => _privateMessages,
    'deleted' => _actions,
    _ => _actions && _validSeal(type),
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
          if (group) {
            await owner.onGroupRead!(route!.room, route!.member, id, at);
          } else {
            await owner.onReceipt!(id, type, at);
          }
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
