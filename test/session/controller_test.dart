import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Future<void> waitFor(bool Function() condition) async {
  final clock = Stopwatch()..start();
  while (!condition()) {
    if (clock.elapsed > const Duration(seconds: 10)) fail('超时');
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
}

void main() {
  late Directory root;
  late TransferController a, b;
  Future<TransferController> create(bool host, int port) async {
    final dir = Directory(p.join(root.path, host ? 'pc' : 'phone'));
    final c = TransferController(
      desktop: host,
      home: dir,
      inbox: Directory(p.join(dir.path, 'received')),
      library: await Library.open(dir),
      loopback: true,
      testPort: host ? port : 0,
      testPeerPort: host ? null : port,
    );
    await c.init();
    await c.start();
    return c;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('airsub-spec-');
    a = await create(true, 0);
    b = await create(false, a.link.port);
    await b.link.connect('127.0.0.1');
    await waitFor(() => a.link.code != null && b.link.code != null);
    expect(a.link.code, b.link.code);
    await a.link.confirm();
    await b.link.confirm();
    await waitFor(() => a.link.online && b.link.online);
  });
  tearDown(() async {
    await a.shutdown();
    await b.shutdown();
    await root.delete(recursive: true);
  });
  test('Offline queue survives restart and is delivered once', () async {
    await b.pause();
    await waitFor(() => !a.link.online);
    await b.enqueueText('从手机发出');
    final message = b.messages.single;
    expect(message.delivery, Delivery.queued);
    await b.favorite(message);
    b.draft = '保留的草稿';
    b.appearance = Appearance.dark;
    await b.shutdown();
    b = await create(false, a.link.port);
    await waitFor(
      () => b.link.online && b.messages.single.delivery == Delivery.sent,
    );
    expect(b.messages.single.star, isTrue);
    expect(b.draft, '保留的草稿');
    expect(b.appearance, Appearance.dark);
    expect(a.messages.single.text, '从手机发出');
  });
  test('Text and file queue is ordered and receiver retains files after record removal', () async {
    final file = await File(p.join(root.path, '出行清单.txt'))
        .writeAsString('周末带好充电线');
    await a.enqueueText('第一条');
    await a.enqueueFile(file.path);
    await a.enqueueText('第三条');
    await waitFor(
      () => b.messages.length == 3 && a.messages.last.delivery == Delivery.sent,
    );
    final doc = b.messages[1];
    expect(doc.fileName, '出行清单.txt');
    expect(b.messages.last.text, '第三条');
    await b.delete(doc);
    expect(await File(doc.path!).readAsString(), '周末带好充电线');
    expect((await b.library.read()).length, 2);
  });
  test('Unpair cancels stale sends', () async {
    await b.pause();
    await waitFor(() => !a.link.online);
    await a.enqueueText('不发送到下一台设备');
    await a.forget();
    expect(a.messages, isEmpty);
    expect((await a.library.read()).single.delivery, Delivery.cancelled);
    expect(a.link.paired, isFalse);
  });
}
