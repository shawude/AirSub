part of 'app.dart';

extension _Devices on _Home {
  Widget pairingBanner() => Material(
    borderRadius: BorderRadius.circular(18),
    color: context.surface,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 12),
      child: Column(
        children: [
          Text(
            '正在与「${c.peer}」配对',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          SelectableText(
            c.link.code ?? '',
            style: const TextStyle(
              fontSize: 31,
              fontWeight: FontWeight.w700,
              letterSpacing: 7,
            ),
          ),
          const Text('请确认两台设备显示的数字相同', style: TextStyle(fontSize: 13)),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              OutlinedButton(onPressed: c.link.reject, child: const Text('拒绝')),
              const SizedBox(width: 14),
              FilledButton(
                onPressed: c.link.confirm,
                child: const Text('相同，确认配对'),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget connectPanel() {
    final compact = context.compact;
    final waiting = c.link.connecting && c.link.code == null;
    final error = c.issue.isNotEmpty ? c.issue : c.link.error;
    final showInput = !c.desktop && c.link.running && !c.link.connecting;
    return LayoutBuilder(
      builder: (ctx, bounds) => SingleChildScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 22 : 48,
          vertical: 20,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0, bounds.maxHeight - 40),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 415),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (bounds.maxHeight > 305) ...[
                    if (!c.desktop && c.art && bounds.maxHeight > 495)
                      SizedBox(
                        height: math.min(168, bounds.maxHeight * .25),
                        child: listener(),
                      )
                    else
                      _pairSymbol(),
                    const SizedBox(height: 22),
                  ],
                  if (c.link.code != null) ...[
                    pairingBanner(),
                    const SizedBox(height: 16),
                  ] else ...[
                    Text(
                      c.paused
                          ? '已暂停连接'
                          : c.starting
                          ? '正在启动'
                          : waiting
                          ? '等待对方确认'
                          : c.desktop
                          ? '连接手机'
                          : '连接电脑',
                      style: TextStyle(
                        fontSize: compact ? 22 : 24,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      c.paused
                          ? '重新启用后可以发现同一网络下的设备。'
                          : c.starting
                          ? '正在准备本机身份与局域网服务。'
                          : waiting
                          ? '连接建立后，请在两端核对配对码。'
                          : c.desktop
                          ? '手机与电脑接入同一局域网后，\n在手机端打开同频，选择「${c.name}」。'
                          : '让手机与电脑连接同一局域网，在电脑上打开同频。',
                      style: TextStyle(height: 1.75, color: context.muted),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 22),
                  ],
                  if (error != null && error.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 15),
                      child: Text(error, textAlign: TextAlign.center),
                    ),
                  if (!c.link.running && !c.starting)
                    FilledButton(
                      onPressed: c.start,
                      child: Text(c.paused ? '启用连接' : '重新启动'),
                    ),
                  if (c.link.running && c.desktop && !c.link.connecting) ...[
                    if (c.link.localIps.isEmpty)
                      const Text('未找到本机地址，请检查网络连接。')
                    else
                      Material(
                        color: context.surface,
                        borderRadius: BorderRadius.circular(13),
                        child: Column(
                          children: [
                            for (final ip in c.link.localIps)
                              ListTile(
                                title: SelectableText(
                                  ip,
                                  style: const TextStyle(
                                    fontSize: 18,
                                    letterSpacing: .3,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  '本机地址',
                                  style: TextStyle(
                                    color: context.muted,
                                    fontSize: 12,
                                  ),
                                ),
                                leading: const Icon(Icons.lan_outlined),
                                trailing: IconButton(
                                  tooltip: '复制地址',
                                  onPressed: () => copy(ip),
                                  icon: const Icon(
                                    Icons.copy_outlined,
                                    size: 19,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 14),
                    Text(
                      '未发现电脑时，可在手机端输入本机地址。',
                      style: TextStyle(fontSize: 12, color: context.muted),
                    ),
                  ],
                  if (showInput) _nearby(),
                  if (c.link.code != null && c.link.peerIp != null)
                    Text(
                      '对方地址  ${c.link.peerIp}',
                      style: TextStyle(color: context.muted, fontSize: 13),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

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
  Widget _nearby() => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          const Expanded(
            child: Text('附近的电脑', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          IconButton(
            tooltip: '重新查找',
            onPressed: () {
              c.link.discover();
              notice('正在查找附近的电脑');
            },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      AnimatedSize(
        duration: _duration(context, 185),
        alignment: Alignment.topCenter,
        curve: Curves.easeOutCubic,
        child: Column(
          children: [
            if (c.link.devices.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(17),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  color: context.surface,
                ),
                child: Text(
                  '正在查找，也可以输入电脑地址。',
                  style: TextStyle(color: context.muted, fontSize: 13),
                ),
              )
            else
              for (final device in c.link.devices)
                ListTile(
                  leading: const Icon(Icons.laptop_windows_outlined),
                  contentPadding: EdgeInsets.zero,
                  title: Text(device.name),
                  subtitle: Text(device.ip),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    FocusManager.instance.primaryFocus?.unfocus();
                    unawaited(c.link.connect(device.ip));
                  },
                ),
          ],
        ),
      ),
      const SizedBox(height: 22),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: address,
              decoration: const InputDecoration(hintText: '电脑的 IPv4 地址'),
              textInputAction: TextInputAction.go,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onSubmitted: c.link.connect,
            ),
          ),
          const SizedBox(width: 10),
          FilledButton(
            onPressed: () {
              FocusManager.instance.primaryFocus?.unfocus();
              unawaited(c.link.connect(address.text.trim()));
            },
            child: const Text('连接'),
          ),
        ],
      ),
    ],
  );

  Future<void> devices() async {
    if (scaffold.currentState?.isDrawerOpen ?? false) {
      scaffold.currentState?.closeDrawer();
    }
    if (!c.link.paired && c.link.code != null) {
      navigate(0);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => ListenableBuilder(
        listenable: c,
        builder: (ctx, _) {
          final ips = c.link.localIps.join('   ');
          return AlertDialog(
            title: const Text(
              '设备连接',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
            ),
            content: SingleChildScrollView(
              child: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        c.desktop ? Icons.laptop_windows : Icons.phone_android,
                      ),
                      title: Text(c.name),
                      subtitle: SelectableText(ips.isEmpty ? '本机' : ips),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        !c.desktop ? Icons.laptop_windows : Icons.phone_android,
                      ),
                      title: Text(c.peer),
                      subtitle: Text(
                        [c.stateLabel, ?c.link.peerIp].join(' · '),
                      ),
                    ),
                    if (c.link.error != null)
                      Text(c.link.error!, style: TextStyle(color: ctx.muted)),
                    const Divider(),
                    if (c.link.paired &&
                        !c.desktop &&
                        !c.link.online &&
                        c.link.running &&
                        !c.link.connecting)
                      _nearby(),
                    if (!c.link.paired)
                      TextButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          navigate(0);
                        },
                        child: Text(c.link.code == null ? '返回配对页面' : '核对配对码'),
                      ),
                    if (!c.starting)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(c.link.running ? '暂停连接' : '启用连接'),
                        trailing: const Icon(Icons.power_settings_new_rounded),
                        onTap: () async {
                          Navigator.pop(ctx);
                          if (c.link.running) {
                            await c.pause();
                          } else {
                            await c.start();
                          }
                        },
                      ),
                    if (c.link.paired)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('解除配对'),
                        trailing: const Icon(Icons.link_off),
                        onTap: () async {
                          Navigator.pop(ctx);
                          if (await confirm(
                            '解除配对？',
                            '将取消待发项目并保留本机记录。重新配对时，请在另一台设备上也解除配对。',
                            '解除配对',
                          )) {
                            await c.forget();
                            if (mounted) navigate(0);
                          }
                        },
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  settings();
                },
                child: const Text('设置'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('完成'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> settings() async {
    if (scaffold.currentState?.isDrawerOpen ?? false) {
      scaffold.currentState?.closeDrawer();
    }
    var localName = c.name,
        art = c.art,
        ctrl = c.ctrlEnter,
        notify = c.notifications,
        useFloating = c.floating,
        useBlur = c.blur,
        useGlass = c.liquid,
        useTilt = c.tilt,
        titleBar = c.frame.custom;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (ctx, setLocal) {
          return AlertDialog(
            title: const Text(
              '设置',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
            ),
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 20,
            ),
            content: SingleChildScrollView(
              child: SizedBox(
                width: 365,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: 9),
                    TextFormField(
                      initialValue: localName,
                      onChanged: (v) => setLocal(() => localName = v),
                      maxLength: 24,
                      decoration: const InputDecoration(
                        labelText: '本机名称',
                        counterText: '',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('明暗'),
                        ListenableBuilder(
                          listenable: c,
                          builder: (_, _) => ThemeToggle(c.appearance),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Divider(),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('系统通知'),
                      value: notify,
                      onChanged: (v) => setLocal(() => notify = v),
                    ),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('显示插画'),
                      value: art,
                      onChanged: (v) => setLocal(() => art = v),
                    ),
                    if (!c.desktop) ...[
                      const Divider(),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('悬浮底栏'),
                        value: useFloating,
                        onChanged: (v) => setLocal(() => useFloating = v),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('背景模糊'),
                        value: useBlur,
                        onChanged: useFloating
                            ? (v) => setLocal(() => useBlur = v)
                            : null,
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('液态玻璃'),
                        value: useGlass,
                        onChanged: useFloating && useBlur
                            ? (v) => setLocal(() => useGlass = v)
                            : null,
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('动态高光'),
                        subtitle: const Text('随手机倾斜调整玻璃反光'),
                        value: useTilt,
                        onChanged: useFloating && useBlur && useGlass
                            ? (v) => setLocal(() => useTilt = v)
                            : null,
                      ),
                    ],
                    if (c.frame.available)
                      SwitchListTile.adaptive(
                        key: const ValueKey('custom-title-bar'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('自定义标题栏'),
                        subtitle: const Text('关闭后使用 Windows 系统标题栏'),
                        value: titleBar,
                        onChanged: (v) => setLocal(() => titleBar = v),
                      ),
                    if (c.desktop)
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Ctrl + Enter 发送'),
                        subtitle: Text(
                          ctrl ? 'Enter 换行' : 'Enter 发送，Shift + Enter 换行',
                        ),
                        value: ctrl,
                        onChanged: (v) => setLocal(() => ctrl = v),
                      ),
                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        c.desktop
                            ? '关闭窗口后同频会驻留系统托盘。收到的文件保存在 ${c.inbox.path}。'
                            : '离开应用后连接可能暂停。重新打开可补收待发消息。接收文件可通过「另存为」保存到公共目录。',
                        style: TextStyle(
                          height: 1.65,
                          color: ctx.muted,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: localName.trim().isEmpty
                    ? null
                    : () => Navigator.pop(ctx, true),
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );
    if (saved == true && mounted) {
      await c.configure(
        deviceName: localName,
        picture: art,
        useCtrl: ctrl,
        notify: notify,
        useFloating: useFloating,
        useBlur: useBlur,
        useGlass: useGlass,
        useTilt: useTilt,
        customTitleBar: titleBar,
      );
    }
  }
}
