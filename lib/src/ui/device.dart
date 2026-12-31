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
    if (key == null || c.switching || _submitting) return;
    final shared = c.groups.where((g) => g.includesDevice(key));
    final details = [
      '取消这台设备的待发消息，清除阅后副本。普通记录和其他设备的配对会保留。',
      if (shared.any((g) => g.isOwner)) '这台设备会被移出你创建的群聊。',
      if (shared.any((g) => !g.isOwner)) '你会退出这台设备创建的群聊。',
      if (shared.isNotEmpty) '离线时对方可能收不到成员变更。',
    ];
    if (!await confirm('解除与${c.peer}的配对？', details.join('\n'), '解除配对')) {
      return;
    }
    if (!mounted || c.link.peerKey != key) return;
    discardAttachments(key);
    await c.forget();
    if (mounted) navigate(0);
  }

  Future<void> settings() async {
    if (!c.desktop) dismissKeyboard();
    if (scaffold.currentState?.isDrawerOpen ?? false) {
      scaffold.currentState?.closeDrawer();
    }
    final form = _PreferenceForm(c, folder, _updates);
    final saved = await showDialog<bool>(context: context, builder: form.build);
    if (!mounted) return;
    if (saved == true) {
      try {
        await form.save();
      } catch (_) {
        if (mounted) notice('设置未完全保存，请重试');
      }
    }
    if (mounted) _updates.schedule();
  }
}
