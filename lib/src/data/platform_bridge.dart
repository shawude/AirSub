import 'dart:io';

import 'package:flutter/services.dart';

/// System integrations are kept behind one channel on each client.
class PlatformBridge {
  static const channel = MethodChannel('airsub/platform');
  static bool get desktop => Platform.isWindows || Platform.isLinux;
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
