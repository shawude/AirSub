import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'src/controller.dart';
import 'src/data/library.dart';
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
    final controller = TransferController(
      desktop: PlatformBridge.desktop,
      home: home,
      inbox: inbox,
      library: await Library.open(home),
      loopback: ephemeral,
    );
    await controller.init();
    await controller.frame.attach();
    runApp(AirSubApp(controller: controller));
  } catch (e, st) {
    debugPrint('Startup: $e\n$st');
    runApp(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: Text('无法打开同频的本机数据。请关闭其他同频窗口，检查存储空间与权限后重新打开。'),
            ),
          ),
        ),
      ),
    );
  }
}
