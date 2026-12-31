import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/update_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('旧配置和格式不正确的更新字段不允许自动联网', () {
    for (final data in [
      null,
      {},
      'enabled',
      {'enabled': 'true'},
      {'enabled': 1},
    ]) {
      expect(UpdatePreferences.read(data).enabled, isFalse);
    }
    final date = DateTime(2026, 12, 31, 23, 59);
    final prefs = const UpdatePreferences(enabled: true)
        .checked(date, ignore: '1.2.3');
    expect(prefs.isDue(date), isFalse);
    expect(prefs.isDue(date.add(const Duration(minutes: 2))), isTrue);
    expect(UpdatePreferences.read(prefs.toMap()).ignoredVersion, '1.2.3');
  });

  test('检查日期、开关和忽略的版本在重启及定期清空后仍然有效', () async {
    final home = await Directory.systemTemp.createTemp('airsub-updates-');
    Future<TransferController> start() async {
      final app = TransferController(
        desktop: true,
        home: home,
        inbox: home,
        loopback: true,
        library: await Library.open(home),
      );
      await app.init();
      return app;
    }

    var app = await start();
    final time = DateTime(2026, 12, 31, 12, 30);
    try {
      expect(app.updatePreferences.enabled, isFalse);
      await app.setUpdatePreferences(
        app.updatePreferences.toggle(true).checked(time, ignore: '0.1.4'),
      );
      await app.setClearInterval(1, now: time);
      expect(
        await app.checkRetention(now: time.add(const Duration(hours: 25))),
        isTrue,
      );
      await app.shutdown();
      app = await start();
      expect(app.updatePreferences.enabled, isTrue);
      expect(app.updatePreferences.checkedDay, 20261231);
      expect(app.updatePreferences.ignoredVersion, '0.1.4');
      await app.setUpdatePreferences(app.updatePreferences.toggle(false));
      await app.shutdown();
      app = await start();
      expect(app.updatePreferences.enabled, isFalse);
      expect(app.updatePreferences.ignoredVersion, '0.1.4');
    } finally {
      await app.shutdown();
      await home.delete(recursive: true);
    }
  });
}
