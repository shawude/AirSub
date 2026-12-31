part of 'app.dart';

UpdatePlatform _platformFor(TransferController c) {
  if (c.ios) return UpdatePlatform.ios;
  final abi = Abi.current();
  if (c.desktop) {
    return abi == Abi.windowsArm64
        ? UpdatePlatform.windowsArm64
        : UpdatePlatform.windowsX64;
  }
  return switch (abi) {
    Abi.androidArm64 => UpdatePlatform.androidArm64,
    Abi.androidArm => UpdatePlatform.androidArm,
    _ => UpdatePlatform.androidOther,
  };
}

/// Lives with the visible client. The standalone tray only preserves the
/// preferences, never polls GitHub or tries to present a dialog.
class _UpdateCoordinator {
  _UpdateCoordinator(this.home);
  final _Home home;
  TransferController get c => home.c;
  DateTime get now => home.widget.updateClock().toLocal();
  late final ReleaseClient client =
      home.widget.releaseClient ??
      ReleaseClient(
        platform: _platformFor(c),
        cacheRoot: Platform.isAndroid ? _androidCache : null,
      );

  static Future<Directory> _androidCache() async {
    final path = await PlatformBridge.channel.invokeMethod<String>(
      'updateCacheDir',
    );
    if (path == null || path.isEmpty) {
      throw const ReleaseException(ReleaseFailure.storage);
    }
    return Directory(path);
  }

  Timer? _timer;
  bool _disposed = false,
      _hidden = false,
      _manual = false,
      _offering = false,
      _automatic = false;
  int? _seenDay;
  DateTime? _retryAt;
  AppRelease? _pending;
  Future<AppRelease?>? _request;
  bool get busy => _offering || _manual || _automatic;
  bool get _visible =>
      !_disposed &&
      home.mounted &&
      c.foreground &&
      !_hidden &&
      !home._windowIdle;
  bool get _canOffer =>
      _visible &&
      ModalRoute.of(home.context)?.isCurrent == true &&
      !home._drawerBusy &&
      !home._scanning &&
      !home.choosing &&
      !home.receivingShare &&
      !home._submitting &&
      !home._secure &&
      !home.selecting &&
      !home.searching &&
      home._disclosed.isEmpty &&
      home._viewRoutes.isEmpty &&
      !PlatformBridge.dialogActive &&
      !c.clearing &&
      !c.switching &&
      !c.starting &&
      !c.link.pendingApproval;

  String? get installBlock {
    if (!_visible) return '请回到同频后重试。';
    if (home._attachments.values.any((files) => files.isNotEmpty) ||
        (c.burnMode && home.editor.text.isNotEmpty)) {
      return '请先处理暂存附件或阅后草稿，以免更新时丢失。';
    }
    if (!c.canHandOver ||
        home._submitting ||
        home.choosing ||
        home.receivingShare ||
        PlatformBridge.dialogActive ||
        c.systemLog.exporting ||
        c.privateVisible?.call() == true) {
      return '正在传输或处理其他操作，请完成后再更新。';
    }
    return null;
  }

  void start() {
    if (_disposed) return;
    if (!c.loopback && !c.ios) {
      unawaited(client.cleanup().catchError((Object _) {}));
    }
    schedule();
  }

  void windowHidden(bool hidden) {
    _hidden = hidden;
    schedule();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    if (busy) client.cancel();
  }

  void schedule() {
    _timer?.cancel();
    if (_disposed || !home.mounted) return;
    if (!c.updatePreferences.enabled) {
      _pending = null;
      if (_automatic && !_manual && !_offering) client.cancel();
      return;
    }
    if (!_visible || busy) return;
    final time = now;
    final next = DateTime(time.year, time.month, time.day + 1);
    final retry = _retryAt;
    final delay = !_due(time)
        ? next.difference(time) + const Duration(seconds: 1)
        : retry != null && retry.isAfter(time)
        ? retry.difference(time)
        : const Duration(milliseconds: 900);
    _timer = Timer(delay, _checkAutomatic);
  }

  bool _due(DateTime time) =>
      c.updatePreferences.isDue(time) &&
      _seenDay != UpdatePreferences.day(time);

  Future<AppRelease?> _latest() => _request ??= client
      .latest(appVersion)
      .whenComplete(() => _request = null);

  Future<void> _checked({String? ignore}) async {
    final time = now;
    _seenDay = UpdatePreferences.day(time);
    _retryAt = null;
    await c.setUpdatePreferences(
      c.updatePreferences.checked(time, ignore: ignore),
    );
  }

  Future<void> _checkAutomatic() async {
    if (busy || !_visible) return;
    if (!_due(now)) {
      schedule();
      return;
    }
    if (!_canOffer) {
      _timer = Timer(const Duration(seconds: 15), _checkAutomatic);
      return;
    }
    _automatic = true;
    try {
      final release = _pending ?? await _latest();
      if (_disposed || !home.mounted || _manual || !_due(now)) return;
      if (release == null ||
          release.version == c.updatePreferences.ignoredVersion) {
        await _checked();
      } else if (_canOffer) {
        await _show(home.context, release);
      } else {
        // The app was hidden or the user opened another route during the
        // request. Defer the prompt without consuming today's reminder.
        _pending = release;
      }
    } catch (_) {
      // Offline LAN use must stay quiet. Avoid polling on each focus event.
      if (!_disposed && c.updatePreferences.enabled) {
        _retryAt = now.add(const Duration(hours: 1));
      }
    } finally {
      _automatic = false;
      schedule();
    }
  }

  Future<String?> manual(BuildContext context) async {
    if (_manual || _offering || _disposed) return null;
    _manual = true;
    try {
      final release = await _latest();
      if (!context.mounted ||
          !_visible ||
          ModalRoute.of(context)?.isCurrent != true) {
        return null;
      }
      _pending = null;
      if (release == null) {
        await _checked();
        return '暂未发现新版本';
      }
      await _show(context, release);
      return null;
    } on ReleaseException catch (e) {
      return e.message;
    } catch (_) {
      return '检查更新失败，请稍后重试';
    } finally {
      _manual = false;
      schedule();
    }
  }

  Future<void> _show(BuildContext ctx, AppRelease release) async {
    if (_offering || _disposed) return;
    _offering = true;
    _pending = null;
    try {
      final shown = showDialog<void>(
        context: ctx,
        barrierDismissible: false,
        builder: (_) => _UpdateDialog(updates: this, release: release),
      );
      try {
        await _checked();
      } catch (_) {
        if (home.mounted) home.notice('未能保存检查日期，重启后可能再次提醒');
      }
      await shown;
      // A user can leave the dialog open overnight. "Next time" must not
      // cause an immediate second prompt on the day it was dismissed.
      if (!_disposed &&
          home.mounted &&
          _seenDay != UpdatePreferences.day(now)) {
        await _checked();
      }
    } finally {
      _offering = false;
    }
  }
}

class _CheckForUpdates extends StatefulWidget {
  const _CheckForUpdates({required this.updates});
  final _UpdateCoordinator updates;
  @override
  State<_CheckForUpdates> createState() => _CheckForUpdatesState();
}

class _CheckForUpdatesState extends State<_CheckForUpdates> {
  bool checking = false;
  String? status;
  Future<void> _check() async {
    if (checking) return;
    setState(() {
      checking = true;
      status = null;
    });
    final text = await widget.updates.manual(context);
    if (mounted) {
      setState(() {
        checking = false;
        status = text;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton.icon(
          key: const ValueKey('check-updates'),
          onPressed: checking ? null : _check,
          icon: checking
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh_rounded, size: 18),
          label: Text(checking ? '正在检查…' : '检查更新'),
        ),
        if (status != null)
          Semantics(
            liveRegion: true,
            child: Text(
              status!,
              style: TextStyle(color: context.muted, fontSize: 12.5),
            ),
          ),
      ],
    ),
  );
}
