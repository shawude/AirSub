part of 'lan_link.dart';

// A membership ID belongs to a single join. Re-inviting a device must never
// make it a recipient of messages that were queued for an earlier membership.
final _memberPattern = RegExp(r'^[0-9a-f]{32}$');
String _newMemberId() => _hash(_random()).substring(0, 32);
String _groupKey(String pin, String nonce) =>
    'g-${_hash('airsub/group/1|$pin|$nonce')}';
String _pairId(String a, String b) => a.compareTo(b) < 0 ? '$a.$b' : '$b.$a';
String _senderPrefix(String room, String id) =>
    _hash('$room/$id').substring(0, 32);

String _groupName(String value) {
  final name = value.trim();
  if (name.isEmpty ||
      name.runes.length > 40 ||
      name.contains(RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]'))) {
    throw const LanException('请输入 1～40 个字的群名称');
  }
  return name;
}

class GroupMember {
  const GroupMember._(
    this.id,
    this.name,
    this._pin,
    this._ip,
    this._port,
    this._pair,
  );
  final String id, name;
  final String _pin, _ip;
  final int _port;
  // A device's local pairing reference is never included in a group roster.
  final String? _pair;

  _Json _encode({bool local = false}) => {
    'id': id,
    'name': name,
    'pin': _pin,
    'ip': _ip,
    'port': _port,
    if (local) 'pair': ?_pair,
  };

  factory GroupMember._decode(_Json row, {String? pair}) {
    final id = _field(row, 'id'), pin = _field(row, 'pin');
    final port = row['port'];
    final ip = _field(row, 'ip', max: 15);
    if (!_memberPattern.hasMatch(id) ||
        !_pinPattern.hasMatch(pin) ||
        port is! int ||
        port < 1 ||
        port > 65535 ||
        InternetAddress.tryParse(ip)?.type != InternetAddressType.IPv4) {
      throw _invalid;
    }
    return GroupMember._(
      id,
      _displayName(_field(row, 'name')),
      pin,
      ip,
      port,
      pair,
    );
  }
}

class LanGroup {
  LanGroup._(
    this._nonce,
    this.name,
    this.revision,
    this.me,
    List<GroupMember> members,
    Map<String, String> grants,
  ) : members = List.unmodifiable(members),
      _grants = Map.unmodifiable(grants);
  final String _nonce;
  final String name, me;
  final int revision;
  final List<GroupMember> members;
  // The creator hands each endpoint only the credentials for its own edges.
  final Map<String, String> _grants;
  GroupMember get creator => members.first;
  bool get isOwner => me == creator.id;
  late final String key = _groupKey(creator._pin, _nonce);
  Iterable<GroupMember> get others => members.where((m) => m.id != me);
  GroupMember? member(String id) =>
      members.where((m) => m.id == id).firstOrNull;
  bool includesDevice(String key) => members.any((m) => m._pair == key);
  String messageId() => _senderPrefix(key, me) + _newMemberId();

  _Json _encode({String? recipient}) => {
    'nonce': _nonce,
    'name': name,
    'version': revision,
    'me': recipient ?? me,
    'members': [for (final m in members) m._encode(local: recipient == null)],
    'grants': {
      for (final e in _grants.entries)
        if (recipient == null ||
            e.key.startsWith('$recipient.') ||
            e.key.endsWith('.$recipient'))
          e.key: e.value,
    },
  };

  factory LanGroup._decode(_Json row, {String? pair}) {
    final nonce = _field(row, 'nonce');
    final me = _field(row, 'me');
    final revision = row['version'];
    final raw = row['members'];
    final grants = row['grants'];
    if (!_memberPattern.hasMatch(nonce) ||
        !_memberPattern.hasMatch(me) ||
        revision is! int ||
        revision < 1 ||
        raw is! List ||
        raw.isEmpty ||
        raw.length > GroupLinks.maxMembers ||
        grants is! _Json) {
      throw _invalid;
    }
    final members = <GroupMember>[];
    final pins = <String>{}, ids = <String>{};
    for (final data in raw) {
      if (data is! _Json) throw _invalid;
      final member = GroupMember._decode(
        data,
        pair: pair == null
            ? data['pair'] as String?
            : members.isEmpty
            ? pair
            : null,
      );
      if (!pins.add(member._pin) || !ids.add(member.id)) throw _invalid;
      members.add(member);
    }
    if (!ids.contains(me) || (pair != null && me == members.first.id)) {
      throw _invalid;
    }
    final keys = <String, String>{};
    for (final a in ids) {
      for (final b in ids) {
        if (a.compareTo(b) >= 0 ||
            (me != members.first.id && a != me && b != me)) {
          continue;
        }
        final edge = _pairId(a, b);
        final token = _field(grants, edge, max: 44);
        if (base64Url.decode(token).length != 32) throw _invalid;
        keys[edge] = token;
      }
    }
    if (keys.length != grants.length) throw _invalid;
    return LanGroup._(
      nonce,
      _groupName(_field(row, 'name')),
      revision,
      me,
      members,
      keys,
    );
  }

  LanGroup _revise(List<GroupMember> next, {String? title}) {
    final grants = <String, String>{};
    for (final a in next) {
      for (final b in next) {
        if (a.id.compareTo(b.id) >= 0) continue;
        final edge = _pairId(a.id, b.id);
        grants[edge] = _grants[edge] ?? _random();
      }
    }
    return LanGroup._(_nonce, title ?? name, revision + 1, me, next, grants);
  }
}

class _GroupChange {
  const _GroupChange(
    this.room,
    this.pair,
    this.action,
    this.member,
    this.version,
  );
  final String room, pair, action, member;
  final int version;
  String get key => '$room/$pair';
  _Json encode() => {
    'group': room,
    'pair': pair,
    'action': action,
    'member': member,
    'version': version,
  };
  factory _GroupChange.decode(_Json row) => _GroupChange(
    _field(row, 'group'),
    _field(row, 'pair'),
    _field(row, 'action'),
    _field(row, 'member'),
    row['version'] as int,
  );
}

class _GroupBook {
  _GroupBook();
  final rooms = <String, LanGroup>{};
  final pending = <String, _GroupChange>{};
  final left = <String, ({int version, String member})>{};

  _GroupBook copy() => _GroupBook()
    ..rooms.addAll(rooms)
    ..pending.addAll(pending)
    ..left.addAll(left);

  _Json encode() => {
    'rooms': [for (final room in rooms.values) room._encode()],
    'pending': [for (final change in pending.values) change.encode()],
    'left': {
      for (final e in left.entries)
        e.key: {'version': e.value.version, 'member': e.value.member},
    },
  };

  _GroupBook.decode(_Json data) {
    for (final raw in data['rooms'] as List) {
      final room = LanGroup._decode(raw as _Json);
      rooms[room.key] = room;
    }
    for (final raw in data['pending'] as List) {
      final change = _GroupChange.decode(raw as _Json);
      pending[change.key] = change;
    }
    for (final e in (data['left'] as _Json).entries) {
      left[e.key] = (
        version: e.value['version'] as int,
        member: e.value['member'] as String,
      );
    }
  }

  LanGroup managed(String key) {
    final room = rooms[key];
    if (room == null || !room.isOwner) throw const LanException('仅群主可以管理群聊');
    return room;
  }

  void enqueue(_GroupChange change) => pending[change.key] = change;

  void publish(LanGroup room) {
    rooms[room.key] = room;
    for (final member in room.others) {
      enqueue(
        _GroupChange(room.key, member._pair!, 'sync', member.id, room.revision),
      );
    }
  }

  void remove(LanGroup room, GroupMember member, {bool notify = true}) {
    if (!room.isOwner || member.id == room.me) throw _invalid;
    final next = room._revise(room.members.where((m) => m != member).toList());
    publish(next);
    pending.remove('${room.key}/${member._pair}');
    if (notify) {
      enqueue(
        _GroupChange(
          room.key,
          member._pair!,
          'remove',
          member.id,
          next.revision,
        ),
      );
    }
  }

  void retire(LanGroup room, {bool notify = true}) {
    rooms.remove(room.key);
    left[room.key] = (version: room.revision, member: room.me);
    if (room.isOwner) {
      for (final member in room.others) {
        enqueue(
          _GroupChange(
            room.key,
            member._pair!,
            'remove',
            member.id,
            room.revision + 1,
          ),
        );
      }
    } else if (notify) {
      enqueue(
        _GroupChange(
          room.key,
          room.creator._pair!,
          'leave',
          room.me,
          room.revision,
        ),
      );
    }
  }
}

/// Encrypted with the same device vault as the saved pairings. Roster and
/// outgoing changes are committed in one atomic write before touching sockets.
class GroupLinks {
  GroupLinks._(this._link);
  static const maxMembers = 32;
  final LanLink _link;
  _GroupBook _book = _GroupBook();
  Future<void> _writes = Future.value();
  bool _loaded = false;
  int _writing = 0;
  final _transport = _GroupTransport();
  List<LanGroup> get list => List.unmodifiable(_book.rooms.values);
  LanGroup? find(String? key) => _book.rooms[key];
  bool get busy => _writing > 0 || _transport.busy;
  bool get connected => _transport.live.isNotEmpty;
  bool pending(LanGroup room, GroupMember m) =>
      _book.pending['${room.key}/${m._pair}']?.action == 'sync';

  Future<void> _load() async {
    if (_loaded) return;
    final file = _link._store._file('groups');
    if (await file.exists()) {
      _book = _GroupBook.decode(await _link._store._read(file));
    }
    _loaded = true;
  }

  Future<T> _change<T>(T Function(_GroupBook) apply) {
    _writing++;
    final next = _writes
        .then((_) async {
          final book = _book.copy();
          final result = apply(book);
          await _link._store._save(
            _link._store._file('groups'),
            book.encode().cast<String, Object>(),
          );
          _book = book;
          _reconcile();
          _link.onGroupsChanged?.call();
          _wake();
          return result;
        })
        .whenComplete(() => _writing--);
    _writes = next.then<void>(
      (_) {},
      onError: (Object error) {
        if (LanLink._storageFailure(error)) {
          _link.systemLog?.failure(
            LogEvent.storage,
            error,
            prompt: true,
            throttle: true,
          );
        }
      },
    );
    return next;
  }

  List<GroupMember> _invite(Iterable<String> keys, List<GroupMember> existing) {
    final pins = existing.map((m) => m._pin).toSet();
    final result = [...existing];
    for (final key in keys.toSet()) {
      final peer = _link._store._known[key];
      if (peer == null) throw const LanException('请先配对设备');
      final pin = peer.groupPin;
      if (pin == null) throw const LanException('请先用新版同频与这台设备连接一次');
      if (!pins.add(pin)) throw const LanException('这台设备已在群内');
      if (result.length >= maxMembers) throw const LanException('每个群最多 32 台设备');
      result.add(
        GroupMember._(
          _newMemberId(),
          peer.name,
          pin,
          peer.ip,
          peer.groupPort,
          key,
        ),
      );
    }
    return result;
  }

  Future<LanGroup> create(String name, Iterable<String> devices) =>
      _change((book) {
        final identity = _link._identity;
        if (identity == null || !_loaded) throw const LanException('请先启动局域网服务');
        final me = GroupMember._(
          _newMemberId(),
          _link._name,
          identity.pin,
          _link.localIps.firstOrNull ?? '0.0.0.0',
          _link.port,
          null,
        );
        final members = _invite(devices, [me]);
        if (members.length < 3) throw const LanException('至少选择两台已配对设备');
        final room = LanGroup._(_newMemberId(), _groupName(name), 0, me.id, [
          me,
        ], {})._revise(members);
        book.publish(room);
        return room;
      });

  Future<void> edit(
    String key, {
    String? name,
    Iterable<String> invite = const [],
    String? remove,
  }) => _change((book) {
    final room = book.managed(key);
    if (remove != null) {
      final target = room.member(remove);
      if (target == null || target.id == room.me) {
        throw const LanException('无法移除这名成员');
      }
      book.remove(room, target);
    } else {
      final next = _invite(invite, room.members);
      book.publish(
        room._revise(next, title: name == null ? null : _groupName(name)),
      );
    }
  });

  Future<void> leave(String key) => _change((book) {
    final room = book.rooms[key];
    if (room != null) book.retire(room);
  });

  // Give an online contact a final roster update before discarding the
  // pairing that authorizes it. Offline contacts cannot delay local unpair.
  final _departing = <String, Completer<void>>{};
  Future<void> prepareUnpair(String key) async {
    if (!_enabled || !list.any((r) => r.includesDevice(key))) return;
    final connected =
        (_link.peerKey == key && _link.online) ||
        list.any(
          (r) => r.others.any((m) => m._pair == key && online(r.key, m.id)),
        );
    await _forget(key, notify: true);
    if (!connected || !_book.pending.values.any((c) => c.pair == key)) return;
    final done = _departing[key] = Completer<void>();
    try {
      _pump();
      await done.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    } finally {
      _departing.remove(key);
    }
  }

  Future<void> _forget(String key, {bool notify = false}) async {
    if (!_loaded ||
        (!_book.rooms.values.any((r) => r.includesDevice(key)) &&
            !_book.pending.values.any((c) => c.pair == key))) {
      return;
    }
    await _change((book) {
      for (final room in book.rooms.values.toList()) {
        if (!room.includesDevice(key)) continue;
        if (room.isOwner) {
          book.remove(
            room,
            room.members.firstWhere((m) => m._pair == key),
            notify: notify,
          );
        } else {
          book.retire(room, notify: notify);
        }
      }
      if (!notify) book.pending.removeWhere((_, c) => c.pair == key);
    });
  }

  Future<void> _apply(_Peer peer, _Json data) => _change((book) {
    if (!_link._store.hasKey(peer.queueId)) throw _invalid;
    final key = _field(data, 'group');
    final existing = book.rooms[key];
    final version = data['version'];
    if (version is! int || version < 1) throw _invalid;
    final id = _field(data, 'member');
    switch (_field(data, 'action')) {
      case 'leave':
        if (existing == null) return;
        final member = existing.member(id);
        if (member == null) return;
        if (!existing.isOwner || member._pair != peer.queueId) throw _invalid;
        book.remove(existing, member, notify: false);
      case 'remove':
        if (existing == null || version <= existing.revision) return;
        // Offline devices may have missed an entire remove/rejoin cycle.
        // A newer revision from their own creator supersedes that old ID.
        if (existing.isOwner || existing.creator._pair != peer.queueId) {
          throw _invalid;
        }
        book.retire(existing, notify: false);
        book.left[key] = (version: version, member: id);
      case 'sync':
        final room = LanGroup._decode(
          data['roster'] as _Json,
          pair: peer.queueId,
        );
        if (room.key != key ||
            room.me != id ||
            room.revision != version ||
            room.creator._pin != peer.groupPin ||
            room.member(id)?._pin != _link._identity!.pin ||
            (existing != null &&
                (existing.isOwner || existing.creator._pair != peer.queueId))) {
          throw _invalid;
        }
        final left = book.left[key];
        if (version <= (existing?.revision ?? 0) ||
            (left != null && (version <= left.version || left.member == id))) {
          return;
        }
        book.rooms[key] = room;
        book.left.remove(key);
        book.pending.remove('$key/${peer.queueId}');
      default:
        throw _invalid;
    }
  });
}
