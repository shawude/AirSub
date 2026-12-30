part of '../controller.dart';

extension BackgroundConnection on TransferController {
  bool get canKeepSession =>
      supportsResident &&
      keepConnected &&
      !paused &&
      (link.paired || groups.isNotEmpty) &&
      link.running;

  /// A yes/no decision is remembered even on first launch without a pairing.
  /// Service startup is deferred until the local network actually runs.
  Future<void> chooseBackground(
    bool value, {
    bool requestPermission = true,
  }) async {
    if (!supportsResident || _closed) return;
    if (value && requestPermission && Platform.isAndroid && !loopback) {
      try {
        value = await PlatformBridge.accepted('requestPermission');
      } on PlatformException {
        value = false;
      }
      if (!value) onNotice?.call('系统通知未获允许，暂未开启常驻');
    }
    askedForBackground = true;
    keepConnected = value;
    await savePrefs();
    await syncBackground(force: true);
    _refresh();
  }

  Future<void> syncBackground({bool force = false}) {
    if (desktop || loopback || !Platform.isAndroid) return Future.value();
    final desired = (!_closed && canKeepSession)
        ? chatKey ?? link.peerKey ?? groups.firstOrNull?.key
        : null;
    final online = desired != null && chatOnline;
    final state = (desired, online);
    if (!force && state == _requestedBackground) return _residentUpdates;
    if (desired != null && !foreground && !residentActive) {
      return _residentUpdates;
    }
    _requestedBackground = state;
    return _residentUpdates = _residentUpdates.then((_) async {
      if (state != _requestedBackground) return;
      bool applied = false;
      try {
        applied = await PlatformBridge.accepted('setResident', {
          'peer': ?desired,
          'online': online,
        });
      } on PlatformException {
        // Notification permission or service admission can change on resume.
      } on MissingPluginException {
        // Embedders without this host capability never advertise it as active.
      }
      if (state != _requestedBackground) return;
      final active = desired != null && applied;
      final changed = active != residentActive;
      residentActive = active;
      if (!applied && desired != null && foreground) {
        onNotice?.call('常驻未启动，请检查系统中的后台连接通知');
      }
      if (changed) _refresh();
    });
  }
}
