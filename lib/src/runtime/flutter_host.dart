import 'package:flutter/foundation.dart' show ChangeNotifier;

export 'package:flutter/foundation.dart' show VoidCallback;
export 'package:flutter/services.dart'
    show PlatformException, MissingPluginException;

export '../data/platform_bridge.dart' show PlatformBridge;
export '../data/window_frame.dart' show WindowFrame;

typedef SessionEvents = ChangeNotifier;
