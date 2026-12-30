// All clients use temporary profiles and loopback only.
// dart tool/group_mesh_check.dart [number of devices]
import 'dart:async';
import 'dart:io';

import 'package:airsub/src/network/lan_link.dart';
import 'package:path/path.dart' as p;

Future<void> _until(String step, bool Function() ready) async {
  final clock = Stopwatch()..start();
  while (!ready()) {
    if (clock.elapsed.inSeconds > 90) throw TimeoutException(step);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<void> main(List<String> args) async {
  final count = args.isEmpty ? 8 : int.parse(args.single);
  if (count < 3 || count > GroupLinks.maxMembers) {
    throw ArgumentError('Use 3–${GroupLinks.maxMembers} devices');
  }
  final root = await Directory.systemTemp.createTemp('airsub-group-check-');
  final clients = <LanLink>[];
  final expected = <(int, String), (String, String)>{};
  late final String roomKey;
  var delivered = 0;

  Future<LanLink> create(int index) async {
    final home = Directory(p.join(root.path, '$index'));
    final client = LanLink(
      desktop: true,
      name: 'Device $index',
      home: home,
      inbox: Directory(p.join(home.path, 'inbox')),
      port: 0,
      loopbackOnly: true,
      loopbackPeerPort: clients.firstOrNull?.port,
      broadcastDiscovery: false,
      onChanged: () {},
      onProgress: (_, _, _) {},
      onMessage: (_) async => throw StateError('Unexpected private message'),
      onGroupMessage: (key, sender, message) async {
        if (key != roomKey ||
            expected.remove((index, message.id)) != (sender, message.text)) {
          throw StateError('Unexpected or repeated delivery to $index');
        }
        delivered++;
      },
    );
    clients.add(client);
    await client.start();
    if (!client.running) throw StateError('Cannot start client $index');
    return client;
  }

  Future<void> exchange(int first) async {
    final jobs = <Future<void>>[];
    final before = delivered;
    for (var i = first; i < count; i++) {
      final links = clients[i].groups;
      final group = links.list.single;
      final id = group.messageId();
      final text = 'From device $i in round $first';
      for (var j = first; j < count; j++) {
        if (i == j) continue;
        final target = clients[j].groups.list.single.me;
        expected[(j, id)] = (group.me, text);
        jobs.add(
          links.sendText(roomKey, target, id, text, DateTime.now(), null),
        );
      }
    }
    await Future.wait(jobs);
    if (expected.isNotEmpty || delivered - before != jobs.length) {
      throw StateError('Incomplete delivery');
    }
    stdout.writeln(
      '${count - first} online, ${jobs.length} deliveries verified.',
    );
  }

  try {
    final host = await create(0);
    for (var i = 1; i < count; i++) {
      final guest = await create(i);
      await guest.connectQr(host.pairingQr!);
      await _until('QR', () => host.qrRequest);
      await host.confirm();
      await _until('Pairing', () => host.online && guest.online);
      await guest.selectPeer(null);
      await host.selectPeer(null);
    }
    final room = await host.groups.create(
      'Loopback',
      host.pairedDevices.map((device) => device.key),
    );
    roomKey = room.key;
    bool connected(int start) => clients.skip(start).every((client) {
      final group = client.groups.find(roomKey);
      return group != null &&
          client.groups.onlineCount(group) == count - start - 1;
    });
    await _until('All members online', () => connected(0));
    await exchange(0);
    await host.stop();
    await _until('Creator offline', () => connected(1));
    await exchange(1);
    stdout.writeln('Group check passed. Verified $delivered deliveries.');
  } finally {
    await Future.wait(clients.map((client) => client.stop()));
    await root.delete(recursive: true);
  }
}
