part of 'app.dart';

extension _DeviceList on _Home {
  // Keep a non-editable focus target in the chat route. Otherwise closing a
  // drawer restores the previous TextField and can reopen the Android IME.
  void dismissKeyboard() {
    inputFocus.unfocus();
    searchFocus.unfocus();
    if (!c.desktop && _dismissFocus.context != null) {
      _dismissFocus.requestFocus();
    }
  }

  void openSide() {
    dismissKeyboard();
    resetReadTimers();
    scaffold.currentState?.openDrawer();
  }

  void drawerChanged(bool open) {
    _drawerBusy = open;
    resetReadTimers();
    if (open) {
      dismissDisclosures();
      inputFocus.canRequestFocus = false;
      searchFocus.canRequestFocus = false;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _drawerBusy) return;
        if (!c.desktop && ModalRoute.isCurrentOf(context) == true) {
          dismissKeyboard();
        }
        inputFocus.canRequestFocus = true;
        searchFocus.canRequestFocus = true;
      });
    }
  }

  Future<void> _switchDevice(String? id) async {
    if (c.switching || _submitting) return;
    final adding = id == null;
    dismissKeyboard();
    dismissDisclosures();
    if (c.burnMode &&
        (editor.text.isNotEmpty || sharedFiles.isNotEmpty) &&
        id != c.chatKey) {
      if (!await confirm('切换设备？', '未发出的阅后即焚草稿不会保留。', '切换')) return;
    }
    if (!mounted) return;
    final previous = c.chatKey;
    if (c.burnMode && previous != id) discardAttachments(previous);
    navigate(0);
    try {
      await c.selectChat(id);
      if (adding && !c.link.running && !c.starting) await c.start();
      if (!mounted) return;
      if (previous != id) toLatest();
    } on LanException catch (e) {
      notice(e.message);
    } catch (_) {
      notice('无法切换设备，请稍后重试');
    }
  }

  Widget _deviceMenu(PairedDevice device) {
    final link = c.link;
    final local = link.localIps.firstOrNull;
    final remote = link.peerIp;
    final running = link.running;
    final online = link.online;
    PopupMenuItem<String> action(
      String id,
      IconData icon,
      String text, {
      String? detail,
    }) => PopupMenuItem<String>(
      value: id,
      key: ValueKey('device-action-$id'),
      height: detail == null ? 44 : 60,
      child: Row(
        children: [
          Icon(icon, size: 18, color: context.muted),
          const SizedBox(width: 11),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(text, style: const TextStyle(fontSize: 14)),
                if (detail != null)
                  Text(
                    detail,
                    style: TextStyle(color: context.muted, fontSize: 12),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    return PopupMenuButton<String>(
      key: const ValueKey('device-actions'),
      enabled: !c.switching && !c.starting,
      tooltip: '设备选项',
      position: PopupMenuPosition.under,
      icon: Icon(Icons.more_horiz_rounded, size: 20, color: context.ink),
      constraints: const BoxConstraints(minWidth: 185, maxWidth: 264),
      padding: EdgeInsets.zero,
      onSelected: (value) async {
        if (!mounted || device.key != c.link.peerKey) return;
        switch (value) {
          case 'local':
            if (local != null) await copy(local);
          case 'remote':
            if (remote != null) await copy(remote);
          case 'toggle':
            await toggleNetwork();
          case 'retry':
            await reconnect();
          case 'manual':
            await _manualAddress();
          case 'permissions':
            await _openPairingSettings();
          case 'unlink':
            await unlinkSelected();
        }
      },
      itemBuilder: (_) => [
        if (!online && running) action('retry', Icons.refresh_rounded, '重新连接'),
        if (!online && running)
          action('manual', Icons.keyboard_rounded, '手动输入地址'),
        if (!online && c.ios && running)
          action('permissions', Icons.settings_outlined, '检查本地网络权限'),
        action(
          'toggle',
          running
              ? Icons.pause_circle_outline_rounded
              : Icons.play_circle_outline_rounded,
          running ? '暂停连接' : '启用连接',
        ),
        if (local != null)
          action('local', Icons.copy_rounded, '复制本机地址', detail: local),
        if (remote != null)
          action('remote', Icons.devices_rounded, '复制对方地址', detail: remote),
        const PopupMenuDivider(),
        action('unlink', Icons.link_off_rounded, '解除配对'),
      ],
    );
  }

  Widget _deviceRow(PairedDevice device) {
    final current = device.key == c.chatKey;
    final count = c.unreadCount(device.key);
    final status = current
        ? c.link.online
              ? '已连接'
              : c.paused
              ? '连接已暂停'
              : '等待连接'
        : '已配对';
    return Material(
      color: current ? context.ink.withValues(alpha: .065) : Colors.transparent,
      borderRadius: BorderRadius.circular(11),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('select-device-${device.key}'),
        onTap: c.switching
            ? null
            : () {
                unawaited(_switchDevice(device.key));
              },
        child: Padding(
          padding: EdgeInsets.fromLTRB(10, 8, current ? 3 : 10, 8),
          child: Row(
            children: [
              ProfileAvatar(bytes: device.avatar, diameter: 32),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      device.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: current ? FontWeight.w600 : FontWeight.w500,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      status,
                      style: TextStyle(fontSize: 12, color: context.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (count > 0) _unreadBadge(count),
              if (current)
                SizedBox.square(dimension: 38, child: _deviceMenu(device))
              else if (count == 0)
                Icon(
                  Icons.chevron_right_rounded,
                  color: context.muted,
                  size: 17,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _unreadBadge(int count) => Semantics(
    label: '$count 条未读消息',
    child: Container(
      alignment: Alignment.center,
      constraints: const BoxConstraints(minWidth: 21, minHeight: 21),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: context.ink,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: context.contrasting,
        ),
      ),
    ),
  );

  Widget _deviceRows() {
    final devices = c.link.pairedDevices;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (c.groups.isNotEmpty) ...[
          for (final group in c.groups) _groupRow(group),
          const Divider(height: 16, indent: 10, endIndent: 10),
        ],
        for (final d in devices)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: _deviceRow(d),
          ),
        Wrap(
          children: [
            TextButton.icon(
              key: const ValueKey('add-device'),
              onPressed: c.switching
                  ? null
                  : () {
                      unawaited(_switchDevice(null));
                    },
              icon: const Icon(Icons.add_rounded, size: 19),
              label: Text(
                c.link.paired
                    ? '添加设备'
                    : c.link.pendingApproval
                    ? '查看配对请求'
                    : '配对新设备',
              ),
            ),
            if (devices.isNotEmpty)
              TextButton.icon(
                key: const ValueKey('new-group'),
                onPressed: c.switching ? null : () => editGroup(),
                icon: const Icon(Icons.group_add_outlined, size: 19),
                label: const Text('发起群聊'),
              ),
          ],
        ),
      ],
    );
  }

  Widget deviceAccordion(bool dense) {
    final selected = page == 0 && !searching;
    final unread = _devicesOpen
        ? 0
        : [
                ...c.groups.map((g) => g.key),
                ...c.link.pairedDevices.map((p) => p.key),
              ]
              .where((key) => key != c.chatKey)
              .fold<int>(0, (total, key) => total + c.unreadCount(key));
    final fg = selected ? context.contrasting : context.ink;
    return Padding(
      key: _deviceListKey,
      padding: const EdgeInsets.fromLTRB(15, 3, 15, 3),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            animationDuration: _duration(context, 155),
            color: selected ? context.ink : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const ValueKey('device-list-toggle'),
              onTap: () {
                if (!c.desktop) dismissKeyboard();
                _devicesOpen = !_devicesOpen;
                refresh();
              },
              child: Container(
                height: dense ? 42 : 47,
                padding: const EdgeInsets.symmetric(horizontal: 17),
                child: Row(
                  children: [
                    Icon(
                      c.groups.isEmpty
                          ? Icons.devices_outlined
                          : Icons.forum_outlined,
                      size: 21,
                      color: fg,
                    ),
                    const SizedBox(width: 15),
                    Expanded(
                      child: Text(
                        c.groups.isEmpty ? '设备列表' : '会话列表',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: fg,
                          fontSize: 15,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                    if (unread > 0)
                      Padding(
                        padding: const EdgeInsets.only(right: 5),
                        child: Text(
                          unread > 99 ? '99+' : '$unread',
                          style: TextStyle(
                            color: fg,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    AnimatedRotation(
                      turns: _devicesOpen ? .5 : 0,
                      duration: _duration(context, 190),
                      curve: Curves.easeOutCubic,
                      child: Icon(
                        Icons.expand_more_rounded,
                        size: 19,
                        color: fg,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedSize(
            alignment: Alignment.topCenter,
            duration: _duration(context, 210),
            curve: Curves.easeOutCubic,
            child: !_devicesOpen
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.fromLTRB(4, 8, 0, 0),
                    child: _deviceRows(),
                  ),
          ),
        ],
      ),
    );
  }
}
