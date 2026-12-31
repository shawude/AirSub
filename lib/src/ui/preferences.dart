part of 'app.dart';

/// Each dialog owns its draft. The existing theme button applies immediately.
class _PreferenceForm {
  _PreferenceForm(TransferController controller, this.openFolder, this.updates)
    : c = controller,
      nickname = controller.nickname,
      avatar = controller.avatar,
      showArt = controller.art,
      ctrlEnter = controller.ctrlEnter,
      notifications = controller.notifications,
      autoUpdate = controller.updatePreferences.enabled,
      notificationPreview = controller.notificationPreview,
      keepConnected = controller.keepConnected,
      floating = controller.floating,
      blur = controller.blur,
      glass = controller.liquid,
      tilt = controller.tilt,
      customBar = controller.frame.custom,
      clearDays = controller.clearEveryDays,
      seconds = controller.burnDuration;

  final TransferController c;
  final _UpdateCoordinator updates;
  final Future<void> Function() openFolder;
  final editor = GlobalKey();
  String nickname;
  Uint8List? avatar;
  bool showArt,
      autoUpdate,
      ctrlEnter,
      notifications,
      notificationPreview,
      keepConnected,
      floating,
      blur,
      glass,
      tilt,
      customBar;
  bool picking = false;
  int seconds, clearDays;

  Future<void> save() async {
    await c.configure(
      deviceName: nickname.trim(),
      avatarBytes: avatar,
      picture: showArt,
      useCtrl: ctrlEnter,
      notify: notifications,
      previewNotifications: notificationPreview,
      useFloating: floating,
      useBlur: blur,
      useGlass: glass,
      useTilt: tilt,
      customTitleBar: customBar,
    );
    if (c.supportsResident && c.keepConnected != keepConnected) {
      await c.chooseBackground(keepConnected);
    }
    if (c.burnDuration != seconds) await c.setDuration(seconds);
    if (c.clearEveryDays != clearDays) await c.setClearInterval(clearDays);
    if (c.updatePreferences.enabled != autoUpdate) {
      await c.setUpdatePreferences(c.updatePreferences.toggle(autoUpdate));
    }
  }

  Widget build(BuildContext context) => StatefulBuilder(builder: _dialog);

  Widget _dialog(BuildContext context, StateSetter update) {
    final wide =
        MediaQuery.sizeOf(context).width >= 770 &&
        MediaQuery.textScalerOf(context).scale(14) <= 19;
    final inset = wide ? 24.0 : 18.0;

    Widget toggle(
      String label,
      bool value,
      ValueChanged<bool> change, {
      String? detail,
      bool enabled = true,
      Key? key,
    }) => SwitchListTile.adaptive(
      key: key,
      contentPadding: EdgeInsets.zero,
      minVerticalPadding: 6,
      minTileHeight: 48,
      title: Text(label, style: const TextStyle(fontSize: 14.5)),
      subtitle: detail == null
          ? null
          : Text(detail, style: const TextStyle(fontSize: 12.5, height: 1.45)),
      value: value,
      onChanged: enabled ? (v) => update(() => change(v)) : null,
    );

    Widget group(String label, List<Widget> rows) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Semantics(
              header: true,
              child: Text(
                label,
                style: TextStyle(
                  color: context.muted,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 12),
            const Expanded(child: Divider(height: 1)),
          ],
        ),
        const SizedBox(height: 8),
        ...rows,
      ],
    );

    final personal = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        group('个人资料', [
          const SizedBox(height: 6),
          KeyedSubtree(
            key: editor,
            child: _ProfileEditor(
              controller: c,
              onNickname: (value) => nickname = value,
              onAvatar: (value) => avatar = value,
              onPicking: (busy) => update(() => picking = busy),
            ),
          ),
        ]),
        const SizedBox(height: 22),
        group('版本更新', [
          toggle(
            '自动更新',
            autoUpdate,
            (v) => autoUpdate = v,
            key: const ValueKey('auto-update'),
            detail: '通过 GitHub 检查新版本，每天最多提醒一次。确认后才下载。',
          ),
          _CheckForUpdates(updates: updates),
        ]),
        const SizedBox(height: 18),
        group('外观', [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              children: [
                const Expanded(child: Text('明暗')),
                ListenableBuilder(
                  listenable: c,
                  builder: (_, _) => ThemeToggle(c.appearance),
                ),
              ],
            ),
          ),
          toggle('显示插画', showArt, (v) => showArt = v),
          if (c.frame.available)
            toggle(
              '自定义标题栏',
              customBar,
              (v) => customBar = v,
              key: const ValueKey('custom-title-bar'),
              detail: '关闭后使用 Windows 系统标题栏',
            ),
          if (!c.desktop) ...[
            toggle('悬浮底栏', floating, (v) => floating = v),
            toggle('背景模糊', blur, (v) => blur = v, enabled: floating),
            toggle('液态玻璃', glass, (v) => glass = v, enabled: floating && blur),
            toggle(
              '动态高光',
              tilt,
              (v) => tilt = v,
              enabled: floating && blur && glass,
              detail: '随手机倾斜调整玻璃反光',
            ),
          ],
        ]),
      ],
    );

    final chat = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        group('通知', [
          toggle(
            '系统通知',
            notifications,
            (v) => notifications = v,
            detail: c.desktop
                ? '查看当前聊天时静音，关闭窗口后保留托盘提醒'
                : c.ios
                ? '仅在应用运行并收到消息时提醒，回到前台会自动重连'
                : '当前聊天静音，连续消息合并提醒',
          ),
          toggle(
            '通知预览',
            notificationPreview,
            (v) => notificationPreview = v,
            enabled: notifications,
            detail: '显示文字或文件名，阅后消息始终隐藏内容',
          ),
          if (c.supportsResident)
            toggle(
              '后台保持连接',
              keepConnected,
              (v) => keepConnected = v,
              key: const ValueKey('keep-connected'),
              detail: keepConnected && c.residentActive
                  ? '常驻中，可从通知栏关闭'
                  : '配对后保留静音通知，可能增加耗电',
            ),
          if (Platform.isAndroid || c.ios)
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                children: [
                  TextButton.icon(
                    key: const ValueKey('permission-guide-settings'),
                    icon: const Icon(Icons.tune_rounded, size: 18),
                    label: const Text('权限引导'),
                    onPressed: () async {
                      FocusManager.instance.primaryFocus?.unfocus();
                      final selection = await Navigator.of(context)
                          .push<(bool, bool)>(
                            MaterialPageRoute(
                              fullscreenDialog: true,
                              builder: (page) => MobilePermissionGuide(
                                ios: c.ios,
                                onLocalNetworkRequested: c.findNearby,
                                review: true,
                                notifications: notifications,
                                keepConnected: keepConnected,
                                onFinish: (notify, keep) async {
                                  Navigator.pop(page, (notify, keep));
                                },
                              ),
                            ),
                          );
                      if (context.mounted && selection != null) {
                        update(() {
                          notifications = selection.$1;
                          keepConnected = selection.$2;
                        });
                      }
                    },
                  ),
                  TextButton(
                    onPressed: () =>
                        PlatformBridge.call('notificationSettings'),
                    child: const Text('系统通知设置'),
                  ),
                ],
              ),
            ),
        ]),
        const SizedBox(height: 16),
        group('聊天', [
          if (c.desktop)
            toggle(
              'Ctrl + Enter 发送',
              ctrlEnter,
              (v) => ctrlEnter = v,
              detail: ctrlEnter ? 'Enter 换行' : 'Enter 发送，Shift + Enter 换行',
            ),
          const SizedBox(height: 12),
          const Text('阅后时长'),
          const SizedBox(height: 6),
          DurationSelector(
            seconds: seconds,
            onChanged: (v) => update(() => seconds = v),
          ),
        ]),
        const SizedBox(height: 16),
        group('存储', [
          ListTile(
            key: const ValueKey('periodic-cleanup'),
            contentPadding: EdgeInsets.zero,
            title: const Text('定期清空本机数据', style: TextStyle(fontSize: 14.5)),
            subtitle: clearDays > 0
                ? Text(
                    clearDays == c.clearEveryDays && c.nextClearAt != null
                        ? '下次  ${fullTimestamp(c.nextClearAt!).substring(0, 16)}'
                        : '保存后开始计时',
                    style: TextStyle(fontSize: 12, color: context.muted),
                  )
                : null,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  clearDays == 0 ? '关闭' : '每 $clearDays 天',
                  style: TextStyle(color: context.muted, fontSize: 13),
                ),
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right_rounded, size: 18),
              ],
            ),
            onTap: () async {
              final days = await showDialog<int>(
                context: context,
                builder: (_) => _CleanupPicker(
                  clearDays,
                  clearDays == c.clearEveryDays ? c.nextClearAt : null,
                  c.desktop,
                ),
              );
              if (days != null && context.mounted) {
                update(() => clearDays = days);
              }
            },
          ),
          ListenableBuilder(listenable: c, builder: (ctx, _) => _storage(ctx)),
        ]),
        const SizedBox(height: 16),
        group('帮助与反馈', [
          LogExportButton.settings(log: c.systemLog, enabled: !picking),
        ]),
      ],
    );

    return AlertDialog(
      constraints: BoxConstraints(maxWidth: wide ? 720 : 444),
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      titlePadding: EdgeInsets.fromLTRB(inset, 14, inset, 0),
      title: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 4,
        children: [
          const Text(
            '设置',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          ),
          Text(
            '当前版本  v$appVersion',
            key: const ValueKey('settings-version'),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w400,
              color: context.muted,
            ),
          ),
        ],
      ),
      contentPadding: EdgeInsets.fromLTRB(inset, 12, inset, 4),
      content: SingleChildScrollView(
        primary: false,
        child: SizedBox(
          width: wide ? 672 : 408,
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: personal),
                    const SizedBox(width: 36),
                    Expanded(child: chat),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [personal, const SizedBox(height: 18), chat],
                ),
        ),
      ),
      actionsPadding: EdgeInsets.fromLTRB(inset, 6, inset, 14),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: picking ? null : () => Navigator.pop(context, true),
          child: const Text('保存'),
        ),
      ],
    );
  }

  Widget _storage(BuildContext context) {
    var images = 0, videos = 0, files = 0, bytes = 0;
    for (final message in c.messages) {
      if (message.ephemeral || message.fileName == null) continue;
      if (message.picture) {
        images++;
      } else if (message.video) {
        videos++;
      } else {
        files++;
      }
      bytes += message.size;
    }
    final hint = TextStyle(fontSize: 12.5, height: 1.5, color: context.muted);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 4),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 8,
          children: [
            const Text('当前会话附件'),
            Text(
              formatSize(bytes),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text('图片 $images 张 · 视频 $videos 个 · 其他 $files 个', style: hint),
        if (c.desktop) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: openFolder,
              icon: const Icon(Icons.folder_open_rounded, size: 19),
              label: const Text('打开接收目录'),
            ),
          ),
          SelectableText(c.inbox.path, style: hint),
        ] else ...[
          const SizedBox(height: 8),
          Text('文件保存在应用内，点「另存为」可保存到其他位置。', style: hint),
        ],
        const SizedBox(height: 8),
      ],
    );
  }
}
