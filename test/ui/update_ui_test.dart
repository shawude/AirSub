import 'dart:async';
import 'dart:io';

import 'package:airsub/src/controller.dart';
import 'package:airsub/src/data/app_version.dart';
import 'package:airsub/src/data/library.dart';
import 'package:airsub/src/data/platform_bridge.dart';
import 'package:airsub/src/data/release_client.dart';
import 'package:airsub/src/data/update_preferences.dart';
import 'package:airsub/src/ui/app.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Settings extends Fake implements Library {
  Map<String, Object?> values = {};
  bool fail = false;
  @override
  Future<Map<String, Object?>> prefs() async => Map.of(values);
  @override
  Future<void> writePrefs(Map<String, Object?> settings) async {
    if (fail) throw const FileSystemException();
    values = Map.of(settings);
  }

  @override
  Future<List<Entry>> read() async => [];
  @override
  Future<List<Receipt>> pendingReceipts() async => [];
  @override
  Future<void> close() async {}
}

const _notes = '支持在设置中检查更新。\n修复切换设备时的连接问题。\n优化大文件传输体验。';

AppRelease _next({
  String version = '0.1.7',
  String notes = _notes,
  bool asset = true,
}) => AppRelease(
  version: version,
  notes: notes,
  page: Uri.parse('https://github.com/shawude/AirSub/releases/tag/v$version'),
  asset: asset
      ? ReleaseAsset(
          name: 'AirSub-v$version-android-all-test.apk',
          size: 14578012,
        )
      : null,
);

class _GitHub extends Fake implements ReleaseClient {
  int checks = 0, downloads = 0, cancels = 0;
  AppRelease? next = _next();
  ReleaseException? failure;
  Completer<AppRelease?>? pending;
  Completer<({String path, String sha256})>? downloading;
  @override
  Future<AppRelease?> latest(String currentVersion) async {
    expect(currentVersion, appVersion);
    checks++;
    if (failure != null) throw failure!;
    return pending == null ? next : await pending!.future;
  }

  @override
  Future<({String path, String sha256})> download(
    AppRelease release, {
    required void Function(int, int) onProgress,
  }) async {
    downloads++;
    onProgress(1000, release.asset!.size);
    if (failure != null) throw failure!;
    if (downloading != null) return downloading!.future;
    return (path: 'test-cache/${release.asset!.name}', sha256: 'a' * 64);
  }

  @override
  void cancel() {
    cancels++;
    if (downloading != null && !downloading!.isCompleted) {
      downloading!.completeError(
        const ReleaseException(ReleaseFailure.cancelled),
      );
    }
  }
}

class _App {
  _App(this.t, {this.desktop = false, this.ios = false}) {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = desktop
        ? const Size(1260, 850)
        : const Size(360, 760);
    addTearDown(t.view.reset);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(PlatformBridge.channel, (call) async {
      calls.add(call);
      if (call.method == 'canInstallUpdate') return portable;
      if (call.method == 'installUpdate' && nativeError != null) {
        throw PlatformException(code: nativeError!);
      }
      if (call.method == 'installUpdate' || call.method == 'openUpdateUrl') {
        return true;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(PlatformBridge.channel, null),
    );
  }
  final WidgetTester t;
  final bool desktop, ios;
  final store = _Settings();
  final remote = _GitHub();
  final calls = <MethodCall>[];
  String? nativeError;
  bool portable = true;
  var time = DateTime(2026, 12, 31, 14);
  late TransferController c;
  Future<void> launch({bool? enabled, bool foreground = true}) async {
    if (enabled != null) {
      store.values['updates'] = UpdatePreferences(enabled: enabled).toMap();
    }
    c = TransferController(
      desktop: desktop,
      ios: ios,
      home: Directory.systemTemp,
      inbox: Directory.systemTemp,
      library: store,
      loopback: true,
    );
    await t.runAsync(c.init);
    c.foreground = foreground;
    await t.pumpWidget(
      MaterialApp(
        theme: makeTheme(!desktop),
        home: AirSubHome(
          controller: c,
          autoStart: false,
          releaseClient: remote,
          updateClock: () => time,
        ),
      ),
    );
    await advance();
  }

  Future<void> advance([int millis = 1450]) async {
    await t.pump(Duration(milliseconds: millis));
    await t.pump(const Duration(milliseconds: 32));
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(Finder f) async {
    await t.ensureVisible(f);
    await t.pump(const Duration(milliseconds: 50));
    await t.tap(f);
    await advance(450);
  }

  Future<void> settings() async {
    await tap(find.byTooltip('更多'));
    await tap(find.text('设置').last);
  }

  Future<void> shutdown() async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
    await c.shutdown();
    c.dispose();
    expect(t.takeException(), isNull);
  }
}

void main() {
  final toggle = find.byKey(const ValueKey('auto-update'));
  final check = find.byKey(const ValueKey('check-updates'));
  final dialog = find.byKey(const ValueKey('update-dialog'));

  for (final desktop in [true, false]) {
    testWidgets('自动更新默认关闭，设置取消不会联网，保存后展示版本与三项操作 desktop=$desktop', (t) async {
      final app = _App(t, desktop: desktop);
      await app.launch();
      expect(app.remote.checks, 0);
      await app.settings();
      expect(t.widget<SwitchListTile>(toggle).value, isFalse);
      await app.tap(toggle);
      await app.tap(find.text('取消'));
      await app.advance();
      expect(app.c.updatePreferences.enabled, isFalse);
      expect(app.remote.checks, 0);
      await app.settings();
      await app.tap(toggle);
      await app.tap(find.text('保存'));
      await app.advance();
      expect(app.c.updatePreferences.enabled, isTrue);
      expect(app.remote.checks, 1);
      expect(app.remote.downloads, 0);
      expect(dialog, findsOneWidget);
      expect(find.text('v0.1.7'), findsOneWidget);
      expect(find.text(_notes), findsOneWidget);
      for (final text in ['立即更新', '下次更新', '忽略此版本更新']) {
        expect(find.text(text).hitTestable(), findsOneWidget);
      }
      await app.tap(find.text('下次更新'));
      await app.shutdown();
      await app.launch();
      expect(app.remote.checks, 1);
      expect(dialog, findsNothing);
      await app.shutdown();
    });
  }

  testWidgets('前台跨年到次日再次提醒，忽略版本跨重启有效，新版本会提醒', (t) async {
    final app = _App(t);
    await app.launch(enabled: true);
    await app.tap(find.text('下次更新'));
    app.time = DateTime(2027, 1, 1, 0, 1);
    await app.advance(const Duration(hours: 11).inMilliseconds);
    expect(app.remote.checks, 2);
    expect(dialog, findsOneWidget);
    await app.tap(find.text('忽略此版本更新'));
    expect(app.c.updatePreferences.ignoredVersion, '0.1.7');
    await app.shutdown();
    app.time = DateTime(2027, 1, 2);
    await app.launch();
    expect(app.remote.checks, 3);
    expect(dialog, findsNothing);
    await app.settings();
    await app.tap(check);
    expect(dialog, findsOneWidget);
    await app.tap(find.text('下次更新'));
    await app.tap(find.text('取消'));
    await app.shutdown();
    app.time = DateTime(2027, 1, 3);
    app.remote.next = _next(version: '0.1.8');
    await app.launch();
    expect(find.text('v0.1.8'), findsOneWidget);
    await app.tap(find.text('下次更新'));
    await app.shutdown();
  });

  testWidgets('网络错误保持静默，手动检查可重试，无发布时不弹窗', (t) async {
    final app = _App(t, desktop: true);
    app.remote.failure = const ReleaseException(ReleaseFailure.network);
    await app.launch(enabled: true);
    expect(app.remote.checks, 1);
    expect(find.textContaining('无法连接 GitHub'), findsNothing);
    await app.settings();
    await app.tap(check);
    expect(find.textContaining('无法连接 GitHub'), findsOneWidget);
    app.remote.failure = null;
    app.remote.next = null;
    await app.tap(check);
    expect(find.text('暂未发现新版本'), findsOneWidget);
    await app.tap(find.text('取消'));
    expect(app.remote.checks, 3);
    expect(dialog, findsNothing);
    await app.shutdown();
  });

  testWidgets('离开前台时暂缓提示，返回后只弹一次，关闭开关后不再请求', (t) async {
    final app = _App(t);
    app.remote.pending = Completer<AppRelease?>();
    await app.launch(enabled: true);
    expect(app.remote.checks, 1);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    app.remote.pending!.complete(_next());
    await app.advance();
    expect(dialog, findsNothing);
    expect(app.c.updatePreferences.checkedDay, isNull);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await app.advance();
    expect(dialog, findsOneWidget);
    expect(app.remote.checks, 1);
    await app.tap(find.text('下次更新'));
    await app.settings();
    await app.tap(toggle);
    await app.tap(find.text('保存'));
    await app.shutdown();
    app.time = DateTime(2027, 1, 1);
    await app.launch();
    expect(app.c.updatePreferences.enabled, isFalse);
    expect(app.remote.checks, 1);
    await app.shutdown();
  });

  testWidgets('手动检查可在自动更新关闭时使用，保存失败不永久忽略', (t) async {
    final app = _App(t);
    await app.launch();
    await app.settings();
    await app.tap(check);
    expect(dialog, findsOneWidget);
    app.store.fail = true;
    await app.tap(find.text('忽略此版本更新'));
    expect(find.textContaining('未能保存忽略设置'), findsOneWidget);
    expect(app.c.updatePreferences.ignoredVersion, isNull);
    app.store.fail = false;
    await app.tap(find.text('忽略此版本更新'));
    expect(app.c.updatePreferences.ignoredVersion, '0.1.7');
    expect(app.c.updatePreferences.enabled, isFalse);
    await app.tap(find.text('取消'));
    await app.shutdown();
  });

  testWidgets('取消正在下载的更新和校验失败都不启动安装器，可重试', (t) async {
    final app = _App(t);
    await app.launch(enabled: true);
    app.remote.downloading = Completer<({String path, String sha256})>();
    await app.tap(find.text('立即更新'));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await app.tap(find.text('取消下载'));
    expect(app.remote.cancels, 1);
    expect(app.calls.where((e) => e.method == 'installUpdate'), isEmpty);
    app.remote.downloading = null;
    app.remote.failure = const ReleaseException(ReleaseFailure.checksum);
    await app.tap(find.text('立即更新'));
    expect(find.textContaining('校验失败'), findsOneWidget);
    expect(app.calls.where((e) => e.method == 'installUpdate'), isEmpty);
    app.remote.failure = null;
    app.nativeError = 'update_signature';
    await app.tap(find.text('立即更新'));
    expect(find.textContaining('签名与当前应用不一致'), findsOneWidget);
    app.nativeError = null;
    await app.tap(find.text('立即更新'));
    expect(dialog, findsNothing);
    final call = app.calls.lastWhere((e) => e.method == 'installUpdate');
    expect(call.arguments['sha256'], 'a' * 64);
    expect(call.arguments['path'], endsWith('android-all-test.apk'));
    await app.shutdown();
  });

  testWidgets('Windows 传输中不启动安装，完成后交给单文件更新器', (t) async {
    final app = _App(t, desktop: true);
    await app.launch(enabled: true);
    app.c.incoming['test'] = (12, 60);
    await app.tap(find.text('立即更新'));
    expect(find.textContaining('正在传输'), findsOneWidget);
    expect(app.remote.downloads, 0);
    app.c.incoming.clear();
    await app.tap(find.text('立即更新'));
    expect(app.calls.where((e) => e.method == 'installUpdate'), hasLength(1));
    expect(dialog, findsNothing);
    await app.shutdown();
  });

  testWidgets('弹窗跨午夜时选择下次更新，不会在关闭后立刻再提醒', (t) async {
    final app = _App(t);
    await app.launch(enabled: true);
    expect(dialog, findsOneWidget);
    app.time = DateTime(2027, 1, 1, 0, 1);
    await app.tap(find.text('下次更新'));
    await app.advance();
    expect(dialog, findsNothing);
    expect(app.remote.checks, 1);
    await app.shutdown();
    await app.launch();
    expect(dialog, findsNothing);
    expect(app.remote.checks, 1);
    await app.shutdown();
  });

  testWidgets('正在检查时关闭自动更新，不弹出已过时的结果', (t) async {
    final app = _App(t);
    app.remote.pending = Completer<AppRelease?>();
    await app.launch(enabled: true);
    await app.settings();
    await app.tap(toggle);
    await app.tap(find.text('保存'));
    app.remote.pending!.complete(_next());
    await app.advance();
    expect(app.c.updatePreferences.enabled, isFalse);
    expect(app.remote.checks, 1);
    expect(app.remote.cancels, 1);
    expect(dialog, findsNothing);
    await app.shutdown();
  });

  testWidgets('自动查询与手动检查并发只请求一次且只展示一个弹窗', (t) async {
    final app = _App(t);
    app.remote.pending = Completer<AppRelease?>();
    await app.launch(enabled: true);
    await app.settings();
    await app.tap(check);
    expect(app.remote.checks, 1);
    app.remote.pending!.complete(_next());
    await app.advance();
    expect(dialog, findsOneWidget);
    await app.tap(find.text('下次更新'));
    await app.tap(find.text('取消'));
    await app.advance();
    expect(dialog, findsNothing);
    expect(app.remote.checks, 1);
    await app.shutdown();
  });

  testWidgets('下载期间移入后台时不会突然打开安装器', (t) async {
    final app = _App(t);
    app.remote.downloading = Completer<({String path, String sha256})>();
    await app.launch(enabled: true);
    await app.tap(find.text('立即更新'));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    app.remote.downloading!.complete((
      path: 'test-cache/update.apk',
      sha256: 'a' * 64,
    ));
    await app.advance();
    expect(app.calls.where((e) => e.method == 'installUpdate'), isEmpty);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await app.advance();
    expect(dialog, findsOneWidget);
    expect(find.textContaining('回到同频'), findsOneWidget);
    await app.tap(find.text('下次更新'));
    await app.shutdown();
  });

  for (final mode in ['iOS', 'Windows 非单文件', '缺少匹配包']) {
    testWidgets('$mode 仅在用户确认后打开对应的 GitHub 页面', (t) async {
      final app = _App(
        t,
        desktop: mode.startsWith('Windows'),
        ios: mode == 'iOS',
      );
      app.portable = false;
      app.remote.next = _next(asset: mode != '缺少匹配包');
      await app.launch(enabled: true);
      expect(app.calls.where((e) => e.method == 'openUpdateUrl'), isEmpty);
      await app.tap(find.text('立即更新'));
      expect(app.remote.downloads, 0);
      expect(
        app.calls
            .singleWhere((e) => e.method == 'openUpdateUrl')
            .arguments['url'],
        'https://github.com/shawude/AirSub/releases/tag/v0.1.7',
      );
      await app.shutdown();
    });
  }

  testWidgets('长说明、窄屏、大字体及横屏均可操作且不溢出', (t) async {
    final app = _App(t);
    app.remote.next = _next(notes: List.filled(70, '优化大文件传输进度显示。').join('\n'));
    t.view.physicalSize = const Size(320, 650);
    await app.launch(enabled: true);
    expect(find.text('立即更新').hitTestable(), findsOneWidget);
    expect(find.text('忽略此版本更新').hitTestable(), findsOneWidget);
    t.view.physicalSize = const Size(760, 330);
    t.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await app.advance();
    await app.tap(find.text('下次更新'));
    expect(dialog, findsNothing);
    await app.shutdown();
  });
}
