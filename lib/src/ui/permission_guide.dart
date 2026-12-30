part of 'app.dart';

/// First-run setup is shown before the chat starts its listener. System grants
/// are always re-read. The stored preferences only describe app behavior.
class AndroidPermissionGuide extends StatefulWidget {
  const AndroidPermissionGuide({
    super.key,
    required this.notifications,
    required this.keepConnected,
    required this.onFinish,
    this.review = false,
  });

  final bool notifications, keepConnected, review;
  final Future<void> Function(bool notify, bool keep) onFinish;

  @override
  State<AndroidPermissionGuide> createState() => _AndroidPermissionGuideState();
}

class _AndroidPermissionGuideState extends State<AndroidPermissionGuide>
    with WidgetsBindingObserver {
  final _scroll = ScrollController();
  int _page = 0;
  int _request = 0;
  bool _busy = false;
  bool _resumeResident = false;
  late bool _notify = widget.notifications;
  late bool _keep = widget.keepConnected;
  final _declined = <String>{};
  Map<String, bool>? _status;
  String? _issue;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final attempt = ++_request;
    try {
      final data = await PlatformBridge.channel.invokeMapMethod<String, bool>(
        'permissionStatus',
      );
      if (data == null) throw const FormatException();
      if (!mounted || attempt != _request) return;
      setState(() {
        _status = data;
        _declined.removeWhere((key) => data[key] == true);
        if (_resumeResident || data['notifications'] != true) {
          _keep = data['notifications'] == true;
        }
        _resumeResident = false;
        _issue = null;
      });
    } catch (_) {
      if (mounted && attempt == _request) {
        setState(() => _issue = '未能读取权限状态，请重试或稍后在设置中查看。');
      }
    }
  }

  bool _has(String permission) => _status?[permission] == true;

  bool _needsSettings(String permission) =>
      _declined.contains(permission) ||
      (permission == 'notifications' && !_has('notificationRuntime'));

  Future<void> _openSettings(String method) async {
    try {
      if (await PlatformBridge.accepted(method)) return;
    } on PlatformException {
      // Some Android builds omit individual settings destinations.
    } on MissingPluginException {
      // Leave the manual route available to the user.
    }
    _resumeResident = false;
    if (mounted) setState(() => _issue = '请在系统设置的应用列表中找到「同频」。');
  }

  Future<void> _allow(String permission, {bool forResident = false}) async {
    if (_busy) return;
    if (permission == 'notifications' && !forResident) _notify = true;
    if (_needsSettings(permission)) {
      // Only complete an explicit background switch after the user returns.
      _resumeResident = forResident;
      await _openSettings(
        permission == 'notifications'
            ? 'notificationSettings'
            : 'appPermissions',
      );
      return;
    }
    setState(() => _busy = true);
    try {
      final method = switch (permission) {
        'network' => 'requestNetworkPermission',
        'camera' => 'requestCameraPermission',
        _ => 'requestPermission',
      };
      await PlatformBridge.accepted(method);
      if (!mounted) return;
      await _refresh();
      if (!mounted) return;
      if (!_has(permission)) _declined.add(permission);
      if (forResident) _keep = _has('notifications');
    } on PlatformException {
      if (mounted) setState(() => _issue = '暂时无法申请权限，请稍后重试。');
    } on MissingPluginException {
      if (mounted) setState(() => _issue = '请在系统设置中管理权限。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _finish() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      // A delayed system reply should never overwrite an existing preference.
      if (widget.review && _status == null) {
        await widget.onFinish(widget.notifications, widget.keepConnected);
      } else {
        final granted = _has('notifications');
        await widget.onFinish(_notify && granted, _keep && granted);
      }
    } catch (_) {
      if (mounted) setState(() => _issue = '设置未保存，请检查可用空间后重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _changePage(int page) {
    if (_busy || _page == page) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _page = page);
  }

  Widget _action(String name, String label, VoidCallback onTap) =>
      OutlinedButton(
        key: ValueKey('guide-$name'),
        onPressed: _busy ? null : onTap,
        style: OutlinedButton.styleFrom(
          foregroundColor: context.ink,
          minimumSize: const Size(68, 38),
          padding: const EdgeInsets.symmetric(horizontal: 13),
          side: BorderSide(color: context.line),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
      );

  Widget _statusText(String value, {bool check = false}) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (check) ...[
        Icon(Icons.check_rounded, size: 18, color: context.ink),
        const SizedBox(width: 3),
      ],
      Text(
        value,
        style: TextStyle(
          fontSize: 13,
          color: check ? context.ink : context.muted,
        ),
      ),
    ],
  );

  Widget _permission(String key) {
    if (_has(key)) return _statusText('已允许', check: true);
    return _action(key, _needsSettings(key) ? '去设置' : '允许', () => _allow(key));
  }

  Widget _row(IconData icon, String title, String detail, Widget control) {
    final large =
        MediaQuery.textScalerOf(context).scale(14) > 18 ||
        MediaQuery.sizeOf(context).width < 340;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Semantics(
        container: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(icon, size: 23),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    detail,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.55,
                      color: context.muted,
                    ),
                  ),
                  if (large) ...[const SizedBox(height: 8), control],
                ],
              ),
            ),
            if (!large) ...[const SizedBox(width: 12), control],
          ],
        ),
      ),
    );
  }

  Widget _connection() => Column(
    children: [
      _row(
        Icons.wifi_rounded,
        '局域网',
        !_has('networkRuntime')
            ? '当前系统允许直接连接，无需额外授权。'
            : _has('network')
            ? '发现附近的电脑，收发消息和文件。'
            : '配对和互传需要「附近的设备」权限。',
        _permission('network'),
      ),
      const Divider(height: 1),
      _row(
        Icons.qr_code_scanner_rounded,
        '相机',
        _has('cameraAvailable') ? '扫码时使用，也可手动输入地址。' : '未检测到相机，可手动输入电脑地址。',
        _has('cameraAvailable') ? _permission('camera') : _statusText('不可用'),
      ),
      const Divider(height: 1),
      _row(
        Icons.folder_outlined,
        '照片与文件',
        '使用系统选择器，仅读取你选中的内容。',
        _statusText('按需选择'),
      ),
    ],
  );

  Widget _alerts() => Column(
    children: [
      _row(
        Icons.notifications_none_rounded,
        '消息通知',
        '接收消息提醒，默认隐藏正文。',
        _has('notifications')
            ? Switch.adaptive(
                key: const ValueKey('guide-notification-switch'),
                value: _notify,
                onChanged: _busy ? null : (v) => setState(() => _notify = v),
              )
            : _permission('notifications'),
      ),
      const Divider(height: 1),
      _row(
        Icons.sync_rounded,
        '后台保持连接',
        _has('notifications')
            ? '配对后保留一条静音通知，可随时关闭，可能增加耗电。'
            : '开启时需要通知权限，用于显示后台连接状态。',
        Switch.adaptive(
          key: const ValueKey('guide-resident'),
          value: _keep && _has('notifications'),
          onChanged: _busy
              ? null
              : (v) {
                  if (v && !_has('notifications')) {
                    unawaited(_allow('notifications', forResident: true));
                  } else {
                    setState(() => _keep = v);
                  }
                },
        ),
      ),
      const Divider(height: 1),
      _row(
        Icons.battery_charging_full_rounded,
        '后台用电',
        _has('backgroundRestricted')
            ? '系统正在限制后台活动，可在应用信息中调整。'
            : _has('batteryExempt')
            ? '系统已允许同频不受电池优化限制。'
            : '若锁屏后收不到消息，可检查后台活动和自启动设置。',
        _action('power', '查看', () => _openSettings('appPermissions')),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final first = _page == 0;
    final duration = _duration(context, 240);
    final compact = MediaQuery.sizeOf(context).height < 610;
    final image =
        'assets/listener_${first ? 'offline' : 'online'}${context.dark ? '_dark' : ''}.png';
    return PopScope(
      canPop: first && !_busy,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_busy && !first) _changePage(0);
      },
      child: Scaffold(
        key: const ValueKey('android-permission-guide'),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        if (!first)
                          IconButton(
                            tooltip: '上一步',
                            onPressed: _busy ? null : () => _changePage(0),
                            icon: const Icon(Icons.arrow_back_rounded),
                          ),
                        Semantics(
                          label: '第 ${_page + 1} 步，共 2 步',
                          child: Row(
                            children: [
                              for (var i = 0; i < 2; ++i)
                                AnimatedContainer(
                                  duration: duration,
                                  curve: Curves.easeOutCubic,
                                  width: _page == i ? 30 : 12,
                                  height: 4,
                                  margin: const EdgeInsets.only(right: 5),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(6),
                                    color: _page == i
                                        ? context.ink
                                        : context.line,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          key: const ValueKey('guide-skip'),
                          onPressed: _busy
                              ? null
                              : widget.review
                              ? () => Navigator.pop(context)
                              : _finish,
                          child: Text(
                            widget.review ? '取消' : '跳过',
                            style: TextStyle(color: context.muted),
                          ),
                        ),
                      ],
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        controller: _scroll,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(height: compact ? 4 : 24),
                            Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        first ? '连接电脑' : '接收消息',
                                        style: const TextStyle(
                                          fontSize: 28,
                                          height: 1.25,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        first
                                            ? '将手机和电脑连到同一个局域网。'
                                            : '设置提醒和后台连接。',
                                        style: TextStyle(
                                          color: context.muted,
                                          fontSize: 14,
                                          height: 1.6,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (!compact &&
                                    MediaQuery.textScalerOf(context)
                                            .scale(14) <=
                                        18 &&
                                    MediaQuery.sizeOf(context).width >=
                                        350) ...[
                                  const SizedBox(width: 12),
                                  ExcludeSemantics(
                                    child: AnimatedSwitcher(
                                      duration: duration,
                                      child: Image.asset(
                                        image,
                                        key: ValueKey(image),
                                        width: 112,
                                        height: 132,
                                        fit: BoxFit.contain,
                                        cacheWidth: 360,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            SizedBox(height: compact ? 16 : 30),
                            Divider(height: 1, color: context.line),
                            if (_status == null && _issue == null)
                              const Padding(
                                padding: EdgeInsets.all(44),
                                child: Center(
                                  child: CircularProgressIndicator(),
                                ),
                              )
                            else if (_status != null)
                              AnimatedSwitcher(
                                duration: duration,
                                switchInCurve: Curves.easeOutCubic,
                                switchOutCurve: Curves.easeInCubic,
                                child: KeyedSubtree(
                                  key: ValueKey(_page),
                                  child: first ? _connection() : _alerts(),
                                ),
                              ),
                            if (_issue != null) ...[
                              Text(
                                _issue!,
                                style: TextStyle(color: context.muted),
                              ),
                              TextButton(
                                onPressed: _busy ? null : _refresh,
                                child: const Text('重新检查'),
                              ),
                            ],
                            const SizedBox(height: 16),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    FilledButton(
                      key: const ValueKey('guide-next'),
                      onPressed: _busy
                          ? null
                          : first
                          ? () => _changePage(1)
                          : _finish,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      child: Text(
                        first
                            ? '下一步'
                            : widget.review
                            ? '完成'
                            : '进入同频',
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      widget.review
                          ? '系统授权即时生效，偏好在设置中保存。'
                          : '稍后可在「设置」中重新打开权限引导。',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.muted, fontSize: 12),
                    ),
                    SizedBox(height: compact ? 8 : 20),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
