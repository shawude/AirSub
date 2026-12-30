// Local end-to-end transfer benchmark; no user profiles or LAN traffic.
// dart run tool/transfer_benchmark.dart [size in MiB] [rounds]
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:airsub/src/network/lan_link.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  final mib = args.isEmpty ? 64 : int.parse(args.first);
  final rounds = args.length < 2 ? 5 : int.parse(args[1]);
  if (mib < 1 || mib > 1024 || rounds < 1 || rounds > 30) {
    throw ArgumentError('Use 1–1024 MiB and 1–30 runs.');
  }
  final root = await Directory.systemTemp.createTemp('airsub-rate-');
  final received = <String, File>{};
  final clients = <LanLink>[];
  Future<void> until(bool Function() ok) async {
    final clock = Stopwatch()..start();
    while (!ok()) {
      if (clock.elapsed.inSeconds > 20) {
        throw TimeoutException('Pairing timeout');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<LanLink> create(bool host, int port) async {
    final home = Directory(p.join(root.path, host ? 'host' : 'client'));
    final link = LanLink(
      desktop: host,
      name: host ? 'host' : 'client',
      home: home,
      inbox: Directory(p.join(home.path, 'inbox')),
      port: 0,
      loopbackPeerPort: host ? null : port,
      loopbackOnly: true,
      onChanged: () {},
      onProgress: (_, _, _) {},
      onMessage: (message) async {
        received[message.id] = File(message.path!);
      },
    );
    clients.add(link);
    await link.start();
    return link;
  }

  try {
    final host = await create(true, 0);
    final client = await create(false, host.port);
    await client.connectQr(host.pairingQr!);
    await until(() => host.qrRequest);
    await host.confirm();
    await until(() => host.online && client.online);
    final rng = Random(71);
    final block = Uint8List.fromList(
      List.generate(1 << 20, (_) => rng.nextInt(256)),
    );
    final source = File(p.join(root.path, 'source.bin'));
    final writer = await source.open(mode: FileMode.write);
    try {
      for (int i = 0; i < mib; i++) {
        ByteData.sublistView(block).setUint32(0, i);
        await writer.writeFrom(block);
      }
      await writer.flush();
    } finally {
      await writer.close();
    }
    final digest = await sha256.bind(source.openRead()).first;
    final results = <String, List<double>>{};
    Future<void> run(String direction, int trial) async {
      final id = '$direction-$trial';
      final sender = direction == 'upload' ? host : client;
      final watch = Stopwatch()..start();
      await sender.sendFile(id, source.path);
      watch.stop();
      final target = received.remove(id)!;
      if (await target.length() != mib << 20 ||
          (await sha256.bind(target.openRead()).first) != digest) {
        throw StateError('File integrity check failed');
      }
      await target.delete();
      final rate = mib * 1000000 / watch.elapsedMicroseconds;
      if (trial >= 0) (results[direction] ??= []).add(rate);
      stdout.writeln(
        '$id ${watch.elapsedMilliseconds} ms ${rate.toStringAsFixed(2)} MiB/s',
      );
    }

    for (int i = -1; i < rounds; i++) {
      await run(i.isEven ? 'upload' : 'download', i);
      await run(i.isEven ? 'download' : 'upload', i);
    }
    for (final entry in results.entries) {
      final sorted = entry.value..sort();
      final median =
          (sorted[sorted.length ~/ 2] + sorted[(sorted.length - 1) ~/ 2]) / 2;
      stdout.writeln(
        '${entry.key} median ${median.toStringAsFixed(2)} MiB/s ($mib MiB x $rounds, SHA-256 OK)',
      );
    }
  } finally {
    for (final link in clients.reversed) {
      await link.stop();
    }
    await root.delete(recursive: true);
  }
}
