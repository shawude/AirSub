import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../data/local_vault.dart';
import '../network/lan_link.dart';
import 'tray_host.dart';

typedef _Signal = Void Function(Int32);
typedef _Start = Int32 Function(Pointer<NativeFunction<_Signal>>);
typedef _Info = Int32 Function(Int32, Pointer<Utf16>, Int32);
typedef _Key = Int32 Function(
  Int32,
  Pointer<Uint8>,
  Int32,
  Pointer<Uint8>,
  Int32,
);
typedef _Notice = Void Function(
  Int32,
  Pointer<Utf16>,
  Pointer<Utf16>,
  Pointer<Utf8>,
  Int32,
  Int32,
);

/// No sockets or intermediate files for host calls. The wrapping operation
/// uses exactly the DPAPI implementation of the Windows UI executable.
class NativeTray {
  NativeTray(this.folder);
  final String folder;
  late final _dll = DynamicLibrary.open(p.join(folder, 'airsub_tray.dll'));
  late final _start = _dll
      .lookupFunction<_Start, int Function(Pointer<NativeFunction<_Signal>>)>(
        'TrayStart',
      );
  late final _stop = _dll.lookupFunction<Void Function(), void Function()>(
    'TrayStop',
  );
  late final _publish = _dll
      .lookupFunction<Void Function(Int32), void Function(int)>(
        'TrayPublishService',
      );
  late final _info = _dll
      .lookupFunction<_Info, int Function(int, Pointer<Utf16>, int)>(
        'TrayInfo',
      );
  late final _key = _dll
      .lookupFunction<
        _Key,
        int Function(int, Pointer<Uint8>, int, Pointer<Uint8>, int)
      >('TrayDataKey');
  late final _notice = _dll
      .lookupFunction<
        _Notice,
        void Function(
          int,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Pointer<Utf8>,
          int,
          int,
        )
      >('TrayNotice');
  NativeCallable<_Signal>? _listener;

  bool start(void Function(int) onAction) {
    final event = NativeCallable<_Signal>.listener(onAction);
    _listener = event;
    if (_start(event.nativeFunction) == 0) return false;
    PlatformBridge.name = _read(0);
    PlatformBridge.lanInterfaces = interfaces;
    PlatformBridge.dispatch = dispatch;
    return true;
  }

  void stop() {
    if (_listener != null) {
      _stop();
      _listener!.close();
      _listener = null;
    }
  }

  String _read(int field) => using((arena) {
    const capacity = 32768;
    final area = arena<Uint16>(capacity).cast<Utf16>();
    final length = _info(field, area, capacity);
    if (length < 0 || (field != 3 && length == 0)) {
      throw const OSError('Unavailable storage or system information');
    }
    return area.toDartString(length: length);
  });

  Directory get home => Directory(_read(1));
  Directory get inbox => Directory(_read(2));

  Future<List<LanInterface>> interfaces() async {
    final routes = <LanInterface>[];
    for (final line in _read(3).split('\n')) {
      if (line.isEmpty) continue;
      final parts = line.split('/');
      routes.add(
        LanInterface(
          parts.first,
          int.parse(parts.last),
          preferred: routes.isEmpty,
        ),
      );
    }
    return routes;
  }

  Future<Uint8List> _dataKey(Uint8List input, bool wrap) async =>
      using((arena) {
        const capacity = 16384;
        final src = arena<Uint8>(input.length);
        final dst = arena<Uint8>(capacity);
        try {
          src.asTypedList(input.length).setAll(0, input);
          final size = _key(wrap ? 1 : 0, src, input.length, dst, capacity);
          if (size <= 0 || size > capacity) throw const VaultUnavailable();
          return Uint8List.fromList(dst.asTypedList(size));
        } finally {
          src.asTypedList(input.length).fillRange(0, input.length, 0);
          dst.asTypedList(capacity).fillRange(0, capacity, 0);
        }
      });

  Future<LocalVault> unlock(Directory directory) => LocalVault.open(
    directory,
    wrap: (input) => _dataKey(input, true),
    unwrap: (input) => _dataKey(input, false),
  );

  void dispatch(String method, Map<String, Object> data) {
    if (method == 'nearbyServices') {
      _publish(data['port'] as int);
      return;
    }
    final action = switch (method) {
      'notify' => 0,
      'dismissNotification' => 1,
      'dismissAllNotifications' => 2,
      _ => null,
    };
    if (action == null) return;
    using((arena) {
      String text(String key) => data[key] as String? ?? '';
      _notice(
        action,
        text('title').toNativeUtf16(allocator: arena),
        text('body').toNativeUtf16(allocator: arena),
        text('peer').toNativeUtf8(allocator: arena),
        data['quiet'] == true ? 1 : 0,
        data['count'] as int? ?? 0,
      );
    });
  }
}
