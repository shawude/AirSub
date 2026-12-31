import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform_bridge.dart';

/// A separate notifier keeps non-client mouse moves out of the chat tree.
class WindowFrame extends ChangeNotifier {
  WindowFrame({required bool desktop, this.captionHeight = height})
    : available = desktop && Platform.isWindows;

  static const height = 36;
  static const buttonWidth = 46;
  final int captionHeight;
  final bool available;
  bool _custom = true, _attached = false, _collapsed = false;
  bool get custom => available && _custom;
  bool get collapsed => _collapsed;
  bool maximized = false, hovered = false, pressed = false;

  void restorePreference(bool custom) {
    _custom = custom;
  }

  void setCollapsed(bool value) {
    if (value == _collapsed) return;
    _collapsed = value;
    notifyListeners();
  }

  Future<void> attach() async {
    if (!available) return;
    _attached = true;
    if (!await change(_custom)) _custom = false;
  }

  Future<bool> change(bool enabled) async {
    if (!available) return false;
    if (_attached) {
      try {
        maximized = await PlatformBridge.accepted('customFrame', {
          'enabled': enabled,
          'height': captionHeight,
          'buttonWidth': buttonWidth,
        });
      } on PlatformException {
        return false;
      } on MissingPluginException {
        return false;
      }
    }
    _custom = enabled;
    hovered = pressed = false;
    notifyListeners();
    return true;
  }

  void update(Object? state) {
    if (!custom || state is! Map) return;
    maximized = state['maximized'] == true;
    hovered = state['hovered'] == true;
    pressed = state['pressed'] == true;
    notifyListeners();
  }

  Future<void> action(String name) =>
      PlatformBridge.call('windowAction', {'action': name});
}
