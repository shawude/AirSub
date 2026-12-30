// AOT companion built with the same Flutter SDK as the desktop application.
import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'src/controller.dart';
import 'src/data/library.dart';
import 'src/data/system_log.dart';
import 'src/runtime/windows_tray.dart';

Future<void> main(List<String> args) async {
  if (!Platform.isWindows || args.length != 1 || args.single != '--standby') {
    return;
  }
  final folder = p.dirname(Platform.resolvedExecutable);
  final tray = NativeTray(folder);
  final action = Completer<int>();
  TransferController? session;
  SystemLog? log;
  var showWindow = false;
  var quitting = false;
  var failed = false;
  try {
    if (!tray.start((command) {
      if (command == 2) quitting = true;
      if (!action.isCompleted) action.complete(command);
    })) {
      exitCode = 2;
      return;
    }
    final home = tray.home;
    log = SystemLog(home, tray: true);
    await log.start();
    final vault = await tray.unlock(home);
    final c = session = TransferController(
      desktop: true,
      systemLog: log,
      home: home,
      inbox: tray.inbox,
      library: await Library.open(home, vault: vault),
      vault: vault,
    )..foreground = false;
    await c.init();
    await c.start();
    if (!c.link.running) throw StateError('Cannot start local listener');
    // A new pairing requires an interactive confirmation. The visible client
    // normally keeps that workflow, including an unpaired waiting screen.
    final choice = await action.future;
    showWindow = choice == 1;
    if (showWindow) {
      if (!c.canHandOver && c.notifications) {
        tray.dispatch('notify', {
          'title': '同频',
          'body': '正在完成传输，完成后会打开窗口',
          'quiet': true,
        });
      }
      while (!quitting && !c.canHandOver) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  } catch (error) {
    log?.failure(LogEvent.runtime, error);
    failed = true;
  } finally {
    try {
      await session?.shutdown();
    } catch (_) {
      failed = true;
    }
    await log?.close();
    tray.stop();
  }
  if (!quitting && (showWindow || failed)) {
    await Process.start(
      p.join(folder, 'airsub.exe'),
      failed ? ['--restore-safe'] : const [],
      mode: ProcessStartMode.detached,
      workingDirectory: folder,
    );
  }
}
