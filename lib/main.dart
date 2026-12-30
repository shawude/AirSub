import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'src/controller.dart';
import 'src/data/library.dart';
import 'src/data/local_vault.dart';
import 'src/data/platform_bridge.dart';
import 'src/ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final ephemeral = const bool.fromEnvironment('AIRSUB_LOOPBACK');
    final home = ephemeral
        ? await Directory.systemTemp.createTemp('AirSub-run-')
        : await PlatformBridge.directory('dataDir');
    final inbox = ephemeral
        ? await Directory('${home.path}/received').create()
        : await PlatformBridge.directory('downloads');
    final vault = ephemeral ? null : await PlatformBridge.unlock(home);
    const trialCutoff = int.fromEnvironment('AIRSUB_TRIAL_RESET_BEFORE_MS');
    final controller = TransferController(
      desktop: PlatformBridge.desktop,
      home: home,
      inbox: inbox,
      vault: vault,
      library: await Library.open(
        home,
        vault: vault,
        discardLegacyThrough: trialCutoff > 0
            ? DateTime.fromMillisecondsSinceEpoch(trialCutoff, isUtc: true)
            : null,
      ),
      loopback: ephemeral,
    );
    await controller.init();
    await controller.frame.attach();
    runApp(AirSubApp(controller: controller));
  } catch (e) {
    // Startup failures can contain local paths or private record fragments.
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                e is VaultUnavailable
                    ? '无法解锁本机数据，已保留原文件。请使用原来的系统账户和应用安装，勿清除应用数据。'
                    : '无法打开同频的本机数据。请关闭其他同频窗口，检查存储空间与权限后重新打开。',
              ),
            ),
          ),
        ),
      ),
    );
  }
}
