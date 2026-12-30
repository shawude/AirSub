import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/message_alerts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final shown = <MessageAlert>[];
  final dismissed = <String>[];
  bool previews = false;
  String? viewing;
  late MessageAlerts alerts;
  Entry incoming(
    String id, {
    String key = 'A',
    String? file,
    bool burn = false,
  }) => Entry(
    id: id,
    mine: false,
    date: DateTime(2026),
    peerKey: key,
    text: file == null ? '正文\n测试 $id' : null,
    fileName: file,
    burnSeconds: burn ? 8 : 0,
  );

  setUp(() {
    shown.clear();
    dismissed.clear();
    previews = false;
    viewing = null;
    alerts = MessageAlerts(
      visible: (key) => key == viewing,
      preview: () => previews,
      show: shown.add,
      dismiss: dismissed.add,
    );
  });

  testWidgets('查看当前会话不通知，等待合并时返回也不响', (t) async {
    viewing = 'A';
    alerts.receive(incoming('1'), '电脑');
    expect(alerts.has('A'), isFalse);
    viewing = null;
    alerts.receive(incoming('2'), '电脑');
    await t.pump(const Duration(milliseconds: 320));
    viewing = 'A';
    await t.pump(const Duration(milliseconds: 260));
    expect(shown, isEmpty);
    expect(alerts.has('A'), isFalse);
  });

  testWidgets('群通知按会话合并，只有开启预览后才展示发言人和正文', (t) async {
    final first = Entry(
      id: 'm1',
      mine: false,
      date: DateTime(2026),
      peerKey: 'group',
      text: '西门集合',
      group: GroupDelivery('member', '手机', const []),
    );
    alerts.receive(first, '周末徒步');
    await t.pump(const Duration(milliseconds: 600));
    expect(shown.single.title, '周末徒步');
    expect(shown.single.body, '收到一条新消息');
    alerts.clear('group');
    previews = true;
    alerts.receive(first, '周末徒步');
    await t.pump(const Duration(milliseconds: 600));
    expect(shown.last.body, '手机 · 西门集合');
    alerts.receive(incoming('m2', key: 'group'), '周末徒步');
    await t.pump(const Duration(milliseconds: 600));
    expect(shown.last.peer, 'group');
    expect(shown.last.body, '收到 2 条新消息');
    alerts.clearAll();
  });

  testWidgets('按设备合并，连发时静音更新，阅读后仅撤回对应会话', (t) async {
    alerts.receive(incoming('1'), '电脑');
    alerts.receive(incoming('2', file: '草稿.txt'), '电脑');
    alerts.receive(incoming('3', key: 'B', file: '素材.mp4'), '平板');
    await t.pump(const Duration(milliseconds: 600));
    expect(shown, hasLength(2));
    expect(shown.first.body, '收到 1 条消息和 1 个文件');
    expect(shown.first.count, 2);
    expect(shown.first.quiet, isFalse);
    expect(shown.last.body, '收到一个视频');
    alerts.receive(incoming('4', file: '照片.jpg'), '电脑');
    await t.pump(const Duration(milliseconds: 600));
    expect(shown.last.toMap()['peer'], 'A');
    expect(shown.last.count, 3);
    expect(shown.last.quiet, isTrue);
    alerts.clear('A');
    expect(dismissed, ['A']);
    expect(alerts.has('B'), isTrue);
    await t.pump(const Duration(seconds: 6));
    alerts.receive(incoming('5', key: 'B'), '平板');
    await t.pump(const Duration(milliseconds: 600));
    expect(shown.last.quiet, isFalse);
    alerts.clearAll();
    expect(dismissed, ['A', 'B']);
  });

  testWidgets('通知预览默认关闭，阅后不暴露内容，撤回和销毁取消未读通知', (t) async {
    final a = incoming('a');
    alerts.receive(a, '手机');
    await t.pump(const Duration(seconds: 1));
    expect(shown.single.body, '收到一条新消息');
    alerts.withdraw(a);
    expect(dismissed, ['A']);
    previews = true;
    alerts.receive(incoming('b'), '电脑');
    await t.pump(const Duration(seconds: 1));
    expect(shown.last.body, '正文 测试 b');
    alerts.clear('A');
    final burn = incoming('c', burn: true);
    alerts.receive(burn, '电脑');
    await t.pump(const Duration(seconds: 1));
    expect(shown.last.body, '收到一条阅后即焚消息');
    expect(shown.last.toMap().toString(), isNot(contains('正文')));
    alerts.withdraw(burn);
    expect(alerts.has('A'), isFalse);
    final x = incoming('d', file: '私密文件.png');
    alerts.receive(x, '电脑');
    alerts.withdraw(x);
    await t.pump(const Duration(seconds: 1));
    expect(shown.length, 3);
  });
}
