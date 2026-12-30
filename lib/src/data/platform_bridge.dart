import 'dart:io';

import 'package:flutter/services.dart';

import '../network/lan_link.dart' show LanInterface;
import 'local_vault.dart';
import 'system_log.dart';

/// System integrations are kept behind one channel on each client.
class PlatformBridge {
  static const channel = MethodChannel('airsub/platform');
  static bool get desktop => Platform.isWindows || Platform.isLinux;

  static Future<LocalVault> unlock(Directory home) {
    Future<Uint8List> keyCall(String method, Uint8List input) async {
      final bytes = await channel.invokeMethod<Uint8List>(method, input);
      if (bytes == null) throw const VaultUnavailable();
      return bytes;
    }

    return LocalVault.open(
      home,
      wrap: (input) => keyCall('protectDataKey', input),
      unwrap: (input) => keyCall('unprotectDataKey', input),
    );
  }

  static Future<Map<String, bool>> permissionStatus() async {
    final status = await channel.invokeMapMethod<String, bool>(
      'permissionStatus',
    );
    if (status == null) throw const FormatException();
    return status;
  }

  /// A rule hint for the running EXE, not a connectivity test. The native
  /// bridge never supplies paths, rule names or other applications' data.
  static Future<void> logFirewallStatus(SystemLog log) async {
    if (!Platform.isWindows || log.memoryOnly) return;
    LogCode code;
    try {
      final value = await channel
          .invokeMethod<String>('firewallStatus')
          .timeout(const Duration(seconds: 3));
      code = switch (value) {
        'inboundLocked' => LogCode.inboundLocked,
        'blockRule' => LogCode.blockRule,
        'allowRule' => LogCode.allowRule,
        'noAppRule' => LogCode.noAppRule,
        'firewallOff' => LogCode.firewallOff,
        _ => LogCode.unavailable,
      };
    } catch (_) {
      code = LogCode.unavailable;
    }
    log.record(
      LogEvent.firewall,
      code: code,
      level: code == LogCode.allowRule ? LogLevel.info : LogLevel.warning,
      throttle: true,
    );
  }

  static Future<List<LanInterface>?> lanInterfaces() async {
    try {
      final rows = await channel.invokeListMethod<Object?>('lanInterfaces');
      if (rows == null) return null;
      final adapters = <LanInterface>[];
      for (final row in rows) {
        if (row case {
          'ip': String ip,
          'prefix': int prefix,
          'preferred': bool preferred,
        }) {
          adapters.add(LanInterface(ip, prefix, preferred: preferred));
        }
      }
      // A Windows host may have only disconnected or VM adapters. An empty
      // native result must not reintroduce those addresses via the fallback.
      return adapters.isEmpty && Platform.isAndroid ? null : adapters;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<String?> scanPairingCode() =>
      channel.invokeMethod<String>('scanPairingCode');

  static Future<List<String>?> nearbyServices(int port) =>
      channel.invokeListMethod<String>('nearbyServices', {'port': port});

  static Future<String> deviceName({
    required bool desktop,
    required bool localOnly,
  }) async {
    String? value;
    if (!localOnly) {
      try {
        value = await channel.invokeMethod<String>('deviceName');
      } on PlatformException {
        /* Use OS fallback. */
      } on MissingPluginException {
        /* Host test. */
      }
    }
    if ((value ?? '').trim().isEmpty && desktop) {
      try {
        value = Platform.localHostname;
      } catch (_) {
        /* Host unavailable. */
      }
    }
    final resolved = (value ?? '')
        .replaceAll(RegExp(r'[\x00-\x1F\x7f]'), '')
        .trim();
    return resolved.isEmpty
        ? (desktop ? '我的电脑' : '我的手机')
        : String.fromCharCodes(resolved.runes.take(48));
  }

  static Future<void> call(String method, [Map<String, Object>? data]) async {
    await channel.invokeMethod<Object?>(method, data);
  }

  static Future<bool> accepted(
    String method, [
    Map<String, Object>? data,
  ]) async => await channel.invokeMethod<bool>(method, data) ?? false;
  static Future<List<String>> paths(
    String method, [
    Map<String, Object>? data,
  ]) async => await channel.invokeListMethod<String>(method, data) ?? const [];
  // File dialogs are modal, so share a guard across the composer, profile,
  // save-as and diagnostics. A second tap must never start a second picker.
  static bool _dialogActive = false;
  static bool get dialogActive => _dialogActive;

  static Future<T> _fileDialog<T>(
    SystemLog log,
    LogEvent event,
    Future<T> Function() run,
  ) async {
    if (_dialogActive) {
      throw PlatformException(code: 'busy', message: '请先完成当前文件操作');
    }
    _dialogActive = true;
    final watch = Stopwatch()..start();
    log.record(event, code: LogCode.begin);
    try {
      final value = await run();
      final cancelled = value == false || (value is List && value.isEmpty);
      log.record(
        event,
        code: cancelled ? LogCode.cancelled : LogCode.ok,
        count: value is List ? value.length : null,
        elapsedMs: watch.elapsedMilliseconds,
      );
      return value;
    } catch (error) {
      final native = error is PlatformException ? error.details : null;
      final busy = error is PlatformException && error.code == 'busy';
      log.failure(
        event,
        error,
        code: busy ? LogCode.busy : null,
        native: native is int ? native : null,
        warning: busy,
        elapsedMs: watch.elapsedMilliseconds,
      );
      rethrow;
    } finally {
      _dialogActive = false;
    }
  }

  static Future<List<String>> chooseFiles(
    SystemLog log, {
    bool media = false,
    bool avatar = false,
  }) => _fileDialog(
    log,
    avatar
        ? LogEvent.pickAvatar
        : media
        ? LogEvent.pickMedia
        : LogEvent.pickFiles,
    () => paths('pickFiles', avatar ? {'images': true} : {'media': media}),
  );

  static Future<bool> saveFile(
    SystemLog log,
    String path,
    String name, {
    bool report = false,
  }) => _fileDialog(
    log,
    report ? LogEvent.export : LogEvent.save,
    () => accepted('saveAs', {'path': path, 'name': name}),
  );

  static Future<Directory> directory(String method) async {
    final path = await channel.invokeMethod<String>(method);
    if (path == null || path.isEmpty) {
      throw const FileSystemException('未找到本机文件夹');
    }
    return Directory(path).create(recursive: true);
  }

  static Future<void> setTitleBar(bool dark) async {
    if (Platform.isWindows) {
      try {
        await call('setTheme', {'dark': dark});
      } on PlatformException {
        /* Supported on newer Windows versions. */
      }
    }
  }
}
