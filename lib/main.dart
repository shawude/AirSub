import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'src/controller.dart';
import 'src/data/library.dart';
import 'src/data/local_vault.dart';
import 'src/data/platform_bridge.dart';
import 'src/data/system_log.dart';
import 'src/ui/app.dart';

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  SystemLog? log;
  try {
    final ephemeral = const bool.fromEnvironment('AIRSUB_LOOPBACK');
    final home = ephemeral
        ? await Directory.systemTemp.createTemp('AirSub-run-')
        : await PlatformBridge.directory('dataDir');
    final diagnostics = log = SystemLog(home, memoryOnly: ephemeral);
    final previousFlutter = FlutterError.onError;
    FlutterError.onError = (details) {
      diagnostics.failure(
        LogEvent.runtime,
        details.exception,
        prompt: true,
        throttle: true,
      );
      previousFlutter?.call(details);
    };
    final previousRuntime = binding.platformDispatcher.onError;
    binding.platformDispatcher.onError = (error, stack) {
      diagnostics.failure(
        LogEvent.runtime,
        error,
        prompt: true,
        throttle: true,
      );
      return previousRuntime?.call(error, stack) ?? false;
    };
    // Retain startup diagnostics even if opening the vault or inbox fails.
    await diagnostics.start();
    final inbox = ephemeral
        ? await Directory('${home.path}/received').create()
        : await PlatformBridge.directory('downloads');
    final vault = ephemeral ? null : await PlatformBridge.unlock(home);
    const trialCutoff = int.fromEnvironment('AIRSUB_TRIAL_RESET_BEFORE_MS');
    final controller = TransferController(
      desktop: PlatformBridge.desktop,
      systemLog: diagnostics,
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
    final diagnostics = log;
    diagnostics?.failure(LogEvent.storage, e);
    // Startup failures can contain local paths or private record fragments.
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: makeTheme(false),
        darkTheme: makeTheme(true),
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      e is VaultUnavailable
                          ? '无法解锁本机数据，已保留原文件。请使用原来的系统账户和应用安装，勿清除应用数据。'
                          : '无法打开同频的本机数据。请关闭其他同频窗口，检查存储空间与权限后重新打开。',
                    ),
                    if (diagnostics != null)
                      Builder(
                        builder: (context) => TextButton(
                          onPressed: () => showSystemLog(
                            context,
                            diagnostics,
                            exportNow: true,
                          ),
                          child: const Text('导出日志（ZIP）'),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
