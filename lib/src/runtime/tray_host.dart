import 'dart:io';

import '../network/lan_link.dart' show LanInterface;

/// The stand-alone Windows AOT entry point uses the same session controller
/// without importing the Flutter engine, rasterizer, textures or widgets.
typedef VoidCallback = void Function();

class SessionEvents {
  final _callbacks = <VoidCallback>{};
  void addListener(VoidCallback callback) => _callbacks.add(callback);
  void removeListener(VoidCallback callback) => _callbacks.remove(callback);
  void notifyListeners() {
    for (final callback in _callbacks.toList(growable: false)) {
      callback();
    }
  }
}

/// Retain the user's preference across tray saves without a native frame.
class WindowFrame {
  WindowFrame({required bool desktop}) : available = desktop;
  final bool available;
  bool custom = true;
  void restorePreference(bool value) => custom = value;
  Future<bool> change(bool value) async => custom = value;
}

typedef PlatformException = OSError;
typedef MissingPluginException = UnsupportedError;

class PlatformBridge {
  static late String name;
  static late Future<List<LanInterface>?> Function() lanInterfaces;
  static late void Function(String method, Map<String, Object> data) dispatch;

  static Future<String> deviceName({
    required bool desktop,
    required bool localOnly,
  }) async => name;

  static Future<void> call(String method, Map<String, Object> data) async =>
      dispatch(method, data);

  // Android permission and foreground-service methods are never requested.
  static Future<Map<String, bool>> permissionStatus() async => const {};

  static Future<List<String>?> nearbyServices(int port) async {
    dispatch('nearbyServices', {'port': port});
    return const [];
  }

  static Future<bool> accepted(
    String method, [
    Map<String, Object>? data,
  ]) async => false;
}
