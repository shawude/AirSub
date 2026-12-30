part of 'app.dart';

extension _Pairing on _Home {
  Future<void> _openPairingSettings() async {
    try {
      if (await PlatformBridge.accepted('appPermissions')) return;
    } on PlatformException {
      // Fall through to the manual path.
    } on MissingPluginException {
      // The host may not implement a settings shortcut.
    }
    if (mounted) notice('请打开系统设置，在「同频」中检查相机和本地网络权限。');
  }

  Future<void> _scan() async {
    if (_scanning || c.link.paired || c.link.connecting) return;
    _scanning = true;
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final result = await PlatformBridge.scanPairingCode();
      if (!mounted || result == null || !c.link.running) return;
      await c.link.connectQr(result);
      if (!mounted ||
          c.link.connecting ||
          c.link.paired ||
          c.link.error == null) {
        return;
      }
      final again = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('扫码配对未完成', style: TextStyle(fontSize: 19)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(c.link.error ?? '请扫描另一台设备上最新的二维码'),
                LogExportButton(log: c.systemLog),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('返回'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('重新扫码'),
            ),
          ],
        ),
      );
      if (again == true && mounted) {
        _scanning = false;
        await _scan();
      }
    } on PlatformException catch (e) {
      if (mounted && c.ios && e.code == 'camera-denied') {
        final settings = await showCupertinoDialog<bool>(
          context: context,
          builder: (ctx) => CupertinoAlertDialog(
            title: const Text('相机访问已关闭'),
            content: const Text('允许同频使用相机后即可扫码。也可以从附近设备中选择，或手动输入地址。'),
            actions: [
              CupertinoDialogAction(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              CupertinoDialogAction(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('打开设置'),
              ),
            ],
          ),
        );
        if (settings == true && mounted) await _openPairingSettings();
      } else if (mounted) {
        notice(e.message ?? '无法使用相机，可手动输入设备地址');
      }
    } on MissingPluginException {
      notice('此设备无法扫码，请从附近设备中选择或手动输入地址');
    } finally {
      _scanning = false;
    }
  }

  String? get _localIp => c.link.running ? c.link.localIps.firstOrNull : null;

  Widget _localIpButton(String ip) => Tooltip(
    message: '复制本机地址',
    child: TextButton.icon(
      key: const ValueKey('pair-local-ip'),
      onPressed: () => copy(ip),
      iconAlignment: IconAlignment.end,
      icon: Icon(Icons.copy_rounded, size: 15, color: context.muted),
      label: Text('本机 IP  $ip', style: const TextStyle(fontSize: 14)),
    ),
  );

  Future<void> _manualAddress() async {
    final field = GlobalKey<FormFieldState<String>>();
    void submit(BuildContext ctx) {
      if (field.currentState?.validate() == true &&
          ModalRoute.isCurrentOf(ctx) == true) {
        Navigator.pop(ctx, address.text.trim());
      }
    }

    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('输入设备地址', style: TextStyle(fontSize: 19)),
        scrollable: true,
        content: SizedBox(
          width: 310,
          child: ListenableBuilder(
            listenable: c,
            builder: (ctx, _) {
              final ip = _localIp;
              return TextFormField(
                key: field,
                autofocus: true,
                controller: address,
                validator: (value) => c.link.parseAddress(value ?? '') == null
                    ? '请输入另一台设备的 IPv4 地址'
                    : null,
                decoration: InputDecoration(
                  hintText: '另一台设备的 IPv4 地址',
                  helperText: ip == null ? null : '本机 IP  $ip',
                  helperMaxLines: 2,
                  errorMaxLines: 2,
                ),
                textInputAction: TextInputAction.go,
                // iOS decimal pads localize the separator and may allow only one dot.
                keyboardType: c.ios
                    ? TextInputType.url
                    : const TextInputType.numberWithOptions(decimal: true),
                autocorrect: false,
                enableSuggestions: false,
                onFieldSubmitted: (_) => submit(ctx),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(onPressed: () => submit(ctx), child: const Text('连接')),
        ],
      ),
    );
    if (!mounted || result == null || c.link.online || c.link.pendingApproval) {
      return;
    }
    address.clear();
    // A new manual address has priority over a retry to the last Wi-Fi.
    if (c.link.paired && c.link.connecting) await c.link.reject();
    if (mounted) await c.link.connect(result);
  }

  Widget _pairHeading(String text) => Text(
    text,
    textAlign: TextAlign.center,
    style: TextStyle(
      fontWeight: FontWeight.w600,
      fontSize: context.compact ? 22 : 26,
    ),
  );

  Widget _pairHint(String text) => Text(
    text,
    textAlign: TextAlign.center,
    style: TextStyle(fontSize: 14, height: 1.65, color: context.muted),
  );

  Widget _approval() {
    final scanned = c.link.qrRequest;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _pairSymbol(),
        const SizedBox(height: 24),
        _pairHeading(scanned ? '允许设备配对？' : '核对配对码'),
        const SizedBox(height: 9),
        Text(
          c.peer,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 17),
        ),
        if (scanned) ...[
          const SizedBox(height: 10),
          _pairHint('对方刚刚扫描了本机二维码。请确认是你的设备。'),
        ] else ...[
          const SizedBox(height: 15),
          PairingComparison(code: c.link.code!),
        ],
        SizedBox(height: scanned ? 22 : 8),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            OutlinedButton(onPressed: c.link.reject, child: const Text('拒绝')),
            FilledButton(
              onPressed: c.link.confirm,
              child: Text(scanned ? '允许配对' : '相同，确认配对'),
            ),
          ],
        ),
      ],
    );
  }

  Widget connectPanel() {
    final link = c.link;
    final waiting = link.connecting && !link.pendingApproval;
    final error = c.issue.isNotEmpty ? c.issue : link.error;
    final idle = !link.running || waiting || c.starting;
    const title = '连接设备';
    return LayoutBuilder(
      builder: (ctx, bounds) {
        final wide = c.desktop && bounds.maxWidth >= 620;
        final tall = bounds.maxHeight >= 500;
        final ready = !idle && !link.pendingApproval;
        final portrait = !c.desktop && c.art && tall && !link.pendingApproval;
        final qrText = link.pairingQr;
        final content = <Widget>[
          if (portrait)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SizedBox(
                width: math.min(148.0, bounds.maxHeight * .21) * .96,
                height: math.min(148.0, bounds.maxHeight * .21),
                child: listener(),
              ),
            ),
          if (link.pendingApproval) ...[
            _approval(),
            if (_localIp case final ip?) _localIpButton(ip),
          ] else if (c.networkDenied) ...[
            _pairHeading('允许访问局域网'),
            const SizedBox(height: 10),
            _pairHint('在「附近的设备」中允许同频访问局域网，才能发现和连接其他设备。无需开启蓝牙。'),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: () => c.start(requestNetwork: true),
              child: const Text('重新授权'),
            ),
            TextButton(
              onPressed: () async {
                if (!await PlatformBridge.accepted('appPermissions')) {
                  notice('请在系统设置的应用权限中允许访问附近的设备');
                }
              },
              child: const Text('打开系统设置'),
            ),
          ] else if (idle) ...[
            if (!portrait && tall) ...[
              _pairSymbol(),
              const SizedBox(height: 22),
            ],
            _pairHeading(
              c.paused
                  ? '已暂停连接'
                  : waiting
                  ? '正在连接'
                  : title,
            ),
            const SizedBox(height: 10),
            _pairHint(
              c.paused
                  ? '重新启用后可连接附近设备'
                  : c.starting
                  ? '正在准备局域网连接'
                  : waiting && link.peerName == null
                  ? '正在连接，请保持另一台设备上的同频开启'
                  : waiting
                  ? '请在另一台设备上确认配对'
                  : '请将两台设备连接到同一局域网',
            ),
            if (_localIp case final ip?) _localIpButton(ip),
            if (!c.starting) ...[
              const SizedBox(height: 18),
              if (waiting)
                TextButton(onPressed: link.reject, child: const Text('取消连接'))
              else
                FilledButton(
                  onPressed: c.start,
                  child: Text(c.paused ? '启用连接' : '重新启动'),
                ),
            ],
          ] else if (c.desktop) ...[
            if (qrText != null)
              _desktopPair(qrText, wide)
            else ...[
              _pairSymbol(),
              const SizedBox(height: 20),
              _pairHeading(title),
              const SizedBox(height: 10),
              _pairHint('正在等待可用的网络连接'),
              if (_localIp case final ip?) _localIpButton(ip),
              _manualButton(),
              _nearby(),
            ],
          ] else ...[
            _pairHeading(title),
            const SizedBox(height: 7),
            _pairHint('将两台设备连到同一局域网，并在两端打开同频'),
            if (_localIp case final ip?) ...[
              _localIpButton(ip),
              const SizedBox(height: 8),
            ] else
              const SizedBox(height: 22),
            SizedBox(
              width: double.infinity,
              height: 49,
              child: FilledButton.icon(
                key: ValueKey(
                  c.canScanPairingCode ? 'scan-pair' : 'manual-pair',
                ),
                onPressed: c.canScanPairingCode ? _scan : _manualAddress,
                icon: Icon(
                  c.canScanPairingCode
                      ? Icons.qr_code_scanner_rounded
                      : Icons.keyboard_rounded,
                  size: 21,
                ),
                label: Text(
                  c.canScanPairingCode ? '扫码配对' : '手动输入地址',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              children: [
                if (qrText != null)
                  TextButton.icon(
                    key: const ValueKey('show-my-code'),
                    onPressed: _myCode,
                    icon: const Icon(Icons.qr_code_rounded, size: 19),
                    label: const Text('我的二维码'),
                  ),
                if (c.canScanPairingCode) _manualButton(),
              ],
            ),
            if (_localIp == null) _pairHint('连上局域网后即可显示本机二维码和地址'),
            _nearby(),
            if (c.ios &&
                ((error != null && error.isNotEmpty) ||
                    (link.nearbyEnabled && !link.discoveryReady)))
              TextButton(
                onPressed: _openPairingSettings,
                child: const Text('检查本地网络权限'),
              ),
          ],
          if (error != null && error.isNotEmpty && !c.paused && !waiting)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _pairHint(error),
                  LogExportButton(log: c.systemLog),
                ],
              ),
            ),
        ];
        return SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(0, bounds.maxHeight - 36),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: wide && ready ? 640 : 380,
                ),
                child: _Arrival(
                  phase: (link.pendingApproval, waiting, ready, c.paused),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: content,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _manualButton() => TextButton.icon(
    onPressed: _manualAddress,
    icon: const Icon(Icons.keyboard_rounded, size: 19),
    label: const Text('手动输入地址'),
  );

  Future<void> _myCode() => showDialog<void>(
    context: context,
    builder: (ctx) => ListenableBuilder(
      listenable: c,
      builder: (ctx, _) {
        final data = c.link.pairingQr;
        if (data == null) {
          final route = ModalRoute.of(ctx);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (ctx.mounted && route?.isCurrent == true) Navigator.pop(ctx);
          });
          return const SizedBox.shrink();
        }
        return AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 16,
          ),
          title: const Text('我的二维码', textAlign: TextAlign.center),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _codeWithRefresh(data),
                Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: SelectableText(c.localIp)),
                    IconButton(
                      tooltip: '复制地址',
                      onPressed: () => copy(c.localIp),
                      icon: const Icon(Icons.copy_rounded, size: 16),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );

  Widget _codeWithRefresh(String value) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      _PairingCode(data: value),
      const SizedBox(height: 5),
      TextButton.icon(
        onPressed: c.link.refreshPairingQr,
        icon: const Icon(Icons.refresh_rounded, size: 16),
        label: const Text('刷新二维码', style: TextStyle(fontSize: 13)),
        style: TextButton.styleFrom(foregroundColor: context.muted),
      ),
    ],
  );
  Widget _desktopPair(String value, bool wide) {
    final code = _codeWithRefresh(value);
    final info = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: wide
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        if (wide) _pairHeading('连接设备'),
        if (wide) const SizedBox(height: 12),
        Text(
          '让另一台设备扫码，或直接选择附近的设备',
          textAlign: wide ? TextAlign.left : TextAlign.center,
          style: TextStyle(fontSize: 14, height: 1.65, color: context.muted),
        ),
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: wide
              ? MainAxisAlignment.start
              : MainAxisAlignment.center,
          children: [
            Icon(Icons.laptop_windows_rounded, size: 22, color: context.ink),
            const SizedBox(width: 12),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    c.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                  ),
                  SelectableText(
                    '本机 IP  ${c.localIp}',
                    style: TextStyle(color: context.muted, fontSize: 13),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: '复制地址',
              onPressed: () => copy(c.localIp),
              icon: Icon(Icons.copy_rounded, size: 16, color: context.muted),
            ),
          ],
        ),
        _manualButton(),
        const SizedBox(height: 8),
        const Divider(height: 1),
        _nearby(),
      ],
    );
    if (!wide) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _pairHeading('连接设备'),
          const SizedBox(height: 16),
          code,
          info,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        code,
        const SizedBox(width: 44),
        Expanded(child: info),
      ],
    );
  }

  Widget _nearby() {
    final devices = c.link.devices;
    final enabled = c.link.nearbyEnabled;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '附近设备',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
            if (enabled)
              IconButton(
                tooltip: '重新查找',
                onPressed: () {
                  c.findNearby();
                  notice('正在查找附近设备');
                },
                icon: const Icon(Icons.refresh_rounded, size: 20),
              )
            else
              TextButton(onPressed: c.findNearby, child: const Text('查找')),
          ],
        ),
        AnimatedSize(
          duration: _duration(context, 185),
          alignment: Alignment.topCenter,
          curve: Curves.easeOutCubic,
          child: Column(
            children: [
              if (devices.isEmpty)
                SizedBox(
                  width: double.infinity,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Row(
                      children: [
                        Icon(
                          Icons.wifi_find_rounded,
                          size: 19,
                          color: context.muted,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            !enabled
                                ? '点「查找」搜索同一局域网内的设备。'
                                : c.link.running && !c.link.discoveryReady
                                ? '自动发现暂不可用，可扫码或手动输入地址。'
                                : '正在搜索同一局域网内的设备…',
                            style: TextStyle(
                              fontSize: 13,
                              color: context.muted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                for (final d in devices)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Material(
                      color: context.surface,
                      borderRadius: BorderRadius.circular(13),
                      clipBehavior: Clip.antiAlias,
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                        ),
                        leading: Icon(
                          d.desktop
                              ? Icons.laptop_windows_rounded
                              : Icons.phone_android_rounded,
                        ),
                        title: Text(
                          d.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(d.invited ? '邀请你配对' : d.ip),
                        trailing: d.inviteOnly
                            ? const Text('邀请配对')
                            : const Icon(Icons.chevron_right_rounded),
                        onTap: () {
                          if (d.inviteOnly) {
                            notice(
                              c.link.invite(d.ip)
                                  ? '已发送邀请，请在另一台设备上选择本机'
                                  : '对方暂时不可用，请重新搜索',
                            );
                          } else {
                            FocusManager.instance.primaryFocus?.unfocus();
                            unawaited(c.link.connect(d.ip));
                          }
                        },
                      ),
                    ),
                  ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PairingCode extends StatefulWidget {
  const _PairingCode({required this.data});
  final String data;
  @override
  State<_PairingCode> createState() => _PairingCodeState();
}

class _PairingCodeState extends State<_PairingCode> {
  qr.QrImage _encode() => qr.QrImage(
    qr.QrCode.fromData(
      data: widget.data,
      errorCorrectLevel: qr.QrErrorCorrectLevel.H,
    ),
  );
  late qr.QrImage _matrix = _encode();
  @override
  void didUpdateWidget(_PairingCode oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.data != oldWidget.data) _matrix = _encode();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '配对二维码，用另一台设备上的同频扫码',
      image: true,
      child: RepaintBoundary(
        key: const ValueKey('pair-qr'),
        child: Container(
          width: 228,
          height: 228,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(26),
            border: Border.all(color: const Color(0xffe6e8ee)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x14000000),
                blurRadius: 18,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: CustomPaint(painter: _CodePainter(_matrix)),
              ),
              Container(
                width: 46,
                height: 46,
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: const Color(0xffe8ebf2), width: 1),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.asset(
                    'assets/cat.png',
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CodePainter extends CustomPainter {
  const _CodePainter(this.image);
  final qr.QrImage image;

  static const _ink = Color(0xff111318);
  static const _eyeAccent = Color(0xff0a84ff);

  static bool _inFinder(int r, int c, int n) {
    return (r < 7 && c < 7) || (r < 7 && c >= n - 7) || (r >= n - 7 && c < 7);
  }

  static bool _inLogoHole(int r, int c, int n) {
    final half = n / 2;
    final radius = n * .135;
    return (r + .5 - half).abs() < radius && (c + .5 - half).abs() < radius;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount;
    const quiet = 2.0;
    final unit = math.min(size.width, size.height) / (n + quiet * 2);
    final ox = (size.width - n * unit) / 2;
    final oy = (size.height - n * unit) / 2;

    final dotPaint = Paint()
      ..color = _ink
      ..isAntiAlias = true;

    bool active(int r, int c) {
      if (r < 0 || c < 0 || r >= n || c >= n) return false;
      if (_inFinder(r, c, n)) return false;
      if (_inLogoHole(r, c, n)) return false;
      return image.isDark(r, c);
    }

    final dotR = unit * .46;
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        if (!active(r, c)) continue;
        final cx = ox + (c + .5) * unit;
        final cy = oy + (r + .5) * unit;
        canvas.drawCircle(Offset(cx, cy), dotR, dotPaint);
        if (active(r, c + 1)) {
          canvas.drawRect(
            Rect.fromLTRB(cx, cy - dotR, cx + unit, cy + dotR),
            dotPaint,
          );
        }
        if (active(r + 1, c)) {
          canvas.drawRect(
            Rect.fromLTRB(cx - dotR, cy, cx + dotR, cy + unit),
            dotPaint,
          );
        }
      }
    }

    _drawFinder(canvas, ox, oy, unit);
    _drawFinder(canvas, ox + (n - 7) * unit, oy, unit);
    _drawFinder(canvas, ox, oy + (n - 7) * unit, unit);
  }

  void _drawFinder(Canvas canvas, double x, double y, double u) {
    final outer = RRect.fromRectAndRadius(
      Rect.fromLTWH(x, y, 7 * u, 7 * u),
      Radius.circular(2.1 * u),
    );
    final innerHole = RRect.fromRectAndRadius(
      Rect.fromLTWH(x + u, y + u, 5 * u, 5 * u),
      Radius.circular(1.35 * u),
    );
    final core = RRect.fromRectAndRadius(
      Rect.fromLTWH(x + 2 * u, y + 2 * u, 3 * u, 3 * u),
      Radius.circular(.95 * u),
    );
    canvas.drawRRect(outer, Paint()..color = _ink);
    canvas.drawRRect(innerHole, Paint()..color = Colors.white);
    canvas.drawRRect(core, Paint()..color = _eyeAccent);
  }

  @override
  bool shouldRepaint(_CodePainter oldDelegate) => oldDelegate.image != image;
}
