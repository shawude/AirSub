part of 'app.dart';

extension _Devices on _Home {
  Widget _pairSymbol() => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      for (int i = 0; i < 2; i++) ...[
        if (i == 1)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Icon(Icons.sync_alt_rounded, size: 29, color: context.muted),
          ),
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            color: i == 0 ? context.ink : context.surface,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Icon(
            i == 0 ? Icons.laptop_windows_rounded : Icons.phone_android_rounded,
            size: 30,
            color: i == 0 ? context.contrasting : context.ink,
          ),
        ),
      ],
    ],
  );

  void showDeviceList() {
    dismissKeyboard();
    resetReadTimers();
    if (!c.link.paired && c.link.pendingApproval) {
      navigate(0);
      return;
    }
    _devicesOpen = true;
    if (context.compact) {
      openSide();
    } else {
      collapsed = false;
    }
    refresh();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final list = _deviceListKey.currentContext;
      if (list != null && list.mounted) {
        Scrollable.ensureVisible(
          list,
          alignment: 0,
          duration: _duration(context, 175),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<void> toggleNetwork() async {
    if (c.starting || c.switching) return;
    if (c.link.running) {
      await c.pause();
    } else {
      await c.start();
    }
  }

  Future<void> reconnect() async {
    if (c.starting || c.switching || c.link.online) return;
    if (c.link.running) await c.pause();
    await c.start();
  }

  Future<void> unlinkSelected() async {
    final key = c.link.peerKey;
    if (key == null || c.switching) return;
    if (!await confirm(
      '解除与${c.peer}的配对？',
      '取消这台设备的待发消息，清除阅后副本。普通记录和其他设备的配对会保留。',
      '解除配对',
    )) {
      return;
    }
    if (!mounted || c.link.peerKey != key) return;
    await c.forget();
    if (mounted) navigate(0);
  }

  Widget _deviceControls(BuildContext ctx) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final link = c.link;
        final connected = link.online;
        final muted = TextStyle(color: context.muted, fontSize: 12.5);
        final running = link.running;
        final busy = c.starting || c.switching;
        final ip = link.localIps.firstOrNull;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        link.paired ? c.peer : '局域网连接',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        connected
                            ? '已连接'
                            : c.paused
                            ? '连接已暂停'
                            : c.networkDenied
                            ? '需要局域网权限'
                            : c.starting
                            ? '正在启动'
                            : !link.paired
                            ? '等待配对'
                            : '等待重连',
                        style: muted,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: const ValueKey('network-switch'),
                  tooltip: running ? '暂停连接' : '启用连接',
                  icon: Icon(
                    running
                        ? Icons.pause_circle_outline_rounded
                        : Icons.play_circle_outline_rounded,
                    size: 24,
                  ),
                  onPressed: busy ? null : toggleNetwork,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '本机地址  ${ip ?? '未连接网络'}',
                    style: muted,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (ip != null)
                  IconButton(
                    key: const ValueKey('copy-lan-address'),
                    tooltip: '复制本机地址',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.copy_rounded,
                      size: 16,
                      color: context.muted,
                    ),
                    onPressed: () => copy(ip),
                  ),
              ],
            ),
            if (link.paired && link.peerIp != null)
              Text(
                '对方地址  ${link.peerIp}',
                style: muted,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            if (link.paired) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 7,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (!connected)
                    TextButton(
                      onPressed: busy ? null : reconnect,
                      child: const Text('重新连接'),
                    ),
                  if (!connected && !c.desktop && running)
                    TextButton(
                      onPressed: busy ? null : _manualAddress,
                      child: const Text('手动输入地址'),
                    ),
                  TextButton(
                    key: const ValueKey('unlink-device'),
                    style: TextButton.styleFrom(
                      foregroundColor: context.muted,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                    ),
                    onPressed: busy ? null : unlinkSelected,
                    child: const Text('解除配对'),
                  ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }

  Future<void> settings() async {
    if (!c.desktop) dismissKeyboard();
    if (scaffold.currentState?.isDrawerOpen ?? false) {
      scaffold.currentState?.closeDrawer();
    }
    final form = _PreferenceForm(c, folder, _deviceControls);
    final saved = await showDialog<bool>(context: context, builder: form.build);
    if (!mounted) return;
    if (saved == true) await form.save();
  }
}
