part of 'app.dart';

/// A thumbnail never needs more than a small oversample of its display size.
int _imageEdge(double logical, double ratio, {int ceiling = 1024}) =>
    (logical * ratio * 1.18).ceil().clamp(64, ceiling);

class _ImageBudget {
  static const _mib = 1024 * 1024;

  static void apply({required bool parked}) {
    final cache = PaintingBinding.instance.imageCache;
    cache.maximumSize = parked ? 20 : 120;
    cache.maximumSizeBytes = (parked ? 4 : 22) * _mib;
    if (parked) cache.clear();
    unawaited(_rasterBudget((parked ? 8 : 32) * _mib));
  }

  static Future<void> _rasterBudget(int bytes) async {
    try {
      await SystemChannels.skia.invokeMethod<void>(
        'Skia.setResourceCacheMaxBytes',
        bytes,
      );
    } on MissingPluginException {
      // Non-Skia backends control their own resource budget.
    } on PlatformException {
      // The Dart image cache limit remains in effect.
    }
  }
}

extension _WindowResources on _Home {
  void windowHidden(bool hidden) {
    if (!mounted || !c.desktop) return;
    _parkDelay?.cancel();
    if (!hidden) {
      if (_windowIdle) {
        _ImageBudget.apply(parked: false);
        _windowIdle = false;
        _parked = false;
        refresh();
      }
      _updates.windowHidden(false);
      return;
    }
    _updates.windowHidden(true);
    if (_parked) return;
    // Skip brief changes during a restore or a switch of title-bar mode.
    _parkDelay = Timer(const Duration(milliseconds: 550), () {
      if (!mounted) return;
      resetReadTimers();
      dismissDisclosures(rebuild: false);
      _windowIdle = true;
      _ImageBudget.apply(parked: true);
      refresh();
      // Reopening a window immediately is common. Preserve live thumbnails
      // through brief tray visits; rebuilding them creates an allocation spike.
      _parkDelay = Timer(const Duration(seconds: 25), _releaseHiddenWindow);
    });
  }

  void _releaseHiddenWindow() {
    if (!mounted || !_windowIdle) return;
    _bubbles.clear();
    _selectionRows.clear();
    _collectionKeys.clear();
    _freshIds.clear();
    _photoRows = null;
    _parked = true;
    refresh();
    // Windows stops scheduling ordinary frames for a hidden surface.
    // Release texture-owning children now without touching the session,
    // text controllers, current page or the selected attachment paths.
    WidgetsBinding.instance.scheduleForcedFrame();
    if (Platform.isWindows && widget.autoStart && !c.loopback) {
      unawaited(_tryStandby());
    }
  }

  // Do not interrupt an authenticated session, a transfer, a dialog, or any
  // editor state that is deliberately never persisted (e.g. a burn draft).
  bool get _canStandby =>
      mounted &&
      _parked &&
      _windowIdle &&
      !c.foreground &&
      !c.loopback &&
      c.canHandOver &&
      !_updates.busy &&
      c.link.running &&
      !c.paused &&
      c.link.paired &&
      !c.link.online &&
      !c.link.groups.connected &&
      !c.burnMode &&
      c.replyTo == null &&
      !_changingChat &&
      !_drawerBusy &&
      !_submitting &&
      !choosing &&
      !PlatformBridge.dialogActive &&
      !c.systemLog.exporting &&
      !receivingShare &&
      !_scanning &&
      !_selectionBusy &&
      !selecting &&
      !searching &&
      page == 0 &&
      !_secure &&
      _viewRoutes.isEmpty &&
      _viewerItems.isEmpty &&
      _photoEditors.isEmpty &&
      _attachments.values.every((items) => items.isEmpty) &&
      !c.alerts.has(c.chatKey) &&
      ModalRoute.of(context)?.isCurrent == true;

  Future<void> _tryStandby() async {
    if (!mounted || !_parked || !_windowIdle) return;
    if (_canStandby) {
      try {
        if (await PlatformBridge.accepted('requestStandby')) return;
      } on MissingPluginException {
        return;
      } on PlatformException {
        // Keep the existing window alive if the host cannot switch.
        return;
      }
    }
    if (mounted && _parked && _windowIdle) {
      _parkDelay = Timer(const Duration(seconds: 15), _tryStandby);
    }
  }
}
