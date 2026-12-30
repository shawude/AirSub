// Pass a Windows Release directory to exercise the native DPAPI bridge.
// Without a path, this remains a platform-independent loopback test.
// This fixture owns a temporary directory and only uses IPv4 loopback.
import 'dart:async';
import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/network/lan_link.dart';
import 'package:airsub/src/runtime/tray_host.dart';
import 'package:airsub/src/runtime/windows_tray.dart';
import 'package:path/path.dart' as p;

Future<void> _until(bool Function() ready) async {
  final clock = Stopwatch()..start();
  while (!ready()) {
    if (clock.elapsed > const Duration(seconds: 12)) {
      throw StateError('Timed out waiting for local session');
    }
    await Future<void>.delayed(const Duration(milliseconds: 12));
  }
}

Future<void> main(List<String> args) async {
  if (args.length > 1 || (args.isNotEmpty && !Platform.isWindows)) {
    throw ArgumentError('Expected an optional Windows Release directory');
  }
  final tray = args.isEmpty
      ? null
      : NativeTray(Directory(args.single).absolute.path);
  final home = await Directory.systemTemp.createTemp('airsub-standby-');
  PlatformBridge.name = 'Test PC';
  PlatformBridge.lanInterfaces = () async => null;
  PlatformBridge.dispatch = (_, _) {};
  Future<TransferController> start(int port) async {
    final vault = await tray?.unlock(home);
    final c = TransferController(
      desktop: true,
      loopback: true,
      home: home,
      testPort: port,
      inbox: Directory(p.join(home.path, 'inbox')),
      library: await Library.open(home, vault: vault),
      vault: vault,
    )..foreground = false;
    await c.init();
    await c.start();
    return c;
  }

  var pc = await start(0);
  final port = pc.link.port;
  final phone = LanLink(
    name: 'Test phone',
    desktop: false,
    home: Directory(p.join(home.path, 'phone')),
    inbox: Directory(p.join(home.path, 'received')),
    port: 0,
    loopbackPeerPort: port,
    loopbackOnly: true,
    broadcastDiscovery: false,
    onChanged: () {},
    onMessage: (_) async {},
    onReceipt: (_, _, _) async {},
    onProgress: (_, _, _) {},
  );
  try {
    await phone.start();
    await phone.connectQr(pc.link.pairingQr!);
    await _until(() => pc.link.qrRequest);
    await pc.link.confirm();
    await _until(() => pc.link.online && phone.online);
    pc.draft = 'draft';
    pc.frame.restorePreference(false);
    await pc.shutdown();
    await _until(() => !phone.online);
    pc = await start(port);
    await _until(() => pc.link.online && phone.online);
    if (pc.foreground || pc.draft != 'draft' || pc.frame.custom) {
      throw StateError('Tray lost user settings');
    }
    await phone.sendText(newId(), 'standby');
    await _until(() => pc.messages.isNotEmpty && pc.canHandOver);
    final entry = pc.messages.single;
    if (!entry.unread || entry.text != 'standby') {
      throw StateError('Background delivery must remain unread');
    }
    var observedInFlight = false;
    pc.addListener(() {
      if (pc.incoming.isNotEmpty && !pc.canHandOver) observedInFlight = true;
    });
    final file = await File(p.join(home.path, 'fixture.bin')).create();
    final handle = await file.open(mode: FileMode.write);
    await handle.truncate(2 * 1024 * 1024);
    await handle.close();
    await phone.sendFile(newId(), file.path);
    await _until(() => pc.canHandOver && pc.messages.length == 2);
    if (!observedInFlight) {
      throw StateError('Standby yielded during an active transfer');
    }
    await pc.shutdown();
    final restored = await tray?.unlock(home);
    final check = await Library.open(home, vault: restored);
    try {
      if ((await check.read()).where((m) => m.unread).length != 2) {
        throw StateError('Unread state was not saved');
      }
    } finally {
      await check.close();
      restored?.dispose();
    }
    if (tray != null) stdout.writeln('Native tray DPAPI round-trip passed');
    stdout.writeln('Standby loopback passed');
  } finally {
    await phone.stop();
    await pc.shutdown();
    await home.delete(recursive: true);
  }
}
