import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:airsub/src/data/local_vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _KeyHost {
  Uint8List? _memory;
  int provisions = 0;

  Future<Uint8List> protect(Uint8List raw) async {
    provisions++;
    _memory = Uint8List.fromList(raw);
    return Uint8List(72)..last = 41;
  }

  Future<Uint8List> unprotect(Uint8List wrapper) async {
    if (_memory == null || wrapper.length != 72 || wrapper.last != 41) {
      throw StateError('Unavailable device key');
    }
    return Uint8List.fromList(_memory!);
  }

  Future<LocalVault> open(Directory dir) =>
      LocalVault.open(dir, wrap: protect, unwrap: unprotect);
}

void main() {
  late Directory root;
  late _KeyHost host;
  setUp(() async {
    host = _KeyHost();
    root = await Directory.systemTemp.createTemp('airsub-storage-');
  });
  tearDown(() async => root.delete(recursive: true));

  test('首次托管前先确认系统能解开，重启后同一安装可解锁', () async {
    final vault = await host.open(root);
    final data = <String, Object>{'value': '普通消息 · 资料集', 'n': 123};
    final sealed = vault.sealJson(data, 'history');
    final again = vault.sealJson(data, 'history');
    expect(sealed, isNot(orderedEquals(again)));
    expect(utf8.decode(sealed, allowMalformed: true), isNot(contains('普通消息')));
    expect(vault.readJson(sealed, 'history'), data);
    vault.dispose();
    expect(
      () => vault.readJson(sealed, 'history'),
      throwsA(isA<VaultUnavailable>()),
    );
    final next = await host.open(root);
    expect(host.provisions, 1);
    expect(next.readJson(sealed, 'history'), data);
    expect(await File(p.join(root.path, LocalVault.keyName)).length(), 72);
    next.dispose();
  });
  test('损坏、错用途、错设备的记录都不能加载', () async {
    final vault = await host.open(root);
    final other = await _KeyHost().open(Directory(p.join(root.path, 'other')));
    final plain = Uint8List.fromList(List.generate(65537, (i) => i % 251));
    final sealed = vault.seal(plain, 'record');
    expect(vault.unseal(sealed, 'record'), orderedEquals(plain));
    expect(
      () => vault.unseal(sealed, 'pairing'),
      throwsA(isA<VaultUnavailable>()),
    );
    expect(
      () => other.unseal(sealed, 'record'),
      throwsA(isA<VaultUnavailable>()),
    );
    final changed = Uint8List.fromList(sealed)..last = sealed.last ^ 1;
    expect(
      () => vault.unseal(changed, 'record'),
      throwsA(isA<VaultUnavailable>()),
    );
    expect(
      () => vault.unseal(sealed.sublist(0, 20), 'record'),
      throwsA(isA<VaultUnavailable>()),
    );
    vault.dispose();
    other.dispose();
  });
  test('系统拒绝解锁、密钥缺失或封装损坏时不覆盖任何已有数据', () async {
    (await host.open(root)).dispose();
    final file = File(p.join(root.path, LocalVault.keyName));
    final history = File(p.join(root.path, LocalVault.databaseName));
    await history.writeAsString('placeholder');
    final saved = await file.readAsBytes();
    final foreign = _KeyHost();
    await expectLater(foreign.open(root), throwsA(isA<VaultUnavailable>()));
    expect(await file.readAsBytes(), orderedEquals(saved));
    await file.writeAsBytes([2, 3]);
    await expectLater(host.open(root), throwsA(isA<VaultUnavailable>()));
    expect(await file.length(), 2);
    await file.delete();
    await expectLater(host.open(root), throwsA(isA<VaultUnavailable>()));
    expect(await file.exists(), isFalse);
    expect(await history.readAsString(), 'placeholder');
    expect(host.provisions, 1);
    expect(foreign.provisions, 0);
  });
  test('首次系统封装与解封不一致时停止，不写错误的设备密钥', () async {
    await expectLater(
      LocalVault.open(
        root,
        wrap: host.protect,
        unwrap: (_) async => Uint8List(32),
      ),
      throwsA(isA<VaultUnavailable>()),
    );
    expect(await File(p.join(root.path, LocalVault.keyName)).exists(), isFalse);
  });
}
