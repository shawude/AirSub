part of 'app.dart';

typedef _GroupDraft = ({String name, Set<String> devices, bool pair});

extension _GroupUi on _Home {
  Widget _groupRow(LanGroup room) {
    final selected = room.key == c.chatKey;
    final unread = c.unreadCount(room.key);
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Material(
        color: selected
            ? context.ink.withValues(alpha: .065)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(11),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('select-group-${room.key}'),
          onTap: c.switching ? null : () => _switchDevice(room.key),
          child: Padding(
            padding: EdgeInsets.fromLTRB(10, 8, selected ? 3 : 10, 8),
            child: Row(
              children: [
                _GroupIcon(room: room, controller: c),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        room.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        c.groupStatus(room),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: context.muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                if (unread > 0) _unreadBadge(unread),
                if (selected)
                  SizedBox.square(
                    dimension: 38,
                    child: IconButton(
                      tooltip: '管理群聊',
                      icon: const Icon(Icons.more_horiz_rounded, size: 20),
                      onPressed: () => groupInfo(room.key),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _emptyGroup(LanGroup room, double reserve) {
    final alone = room.members.length == 1;
    return Padding(
      padding: EdgeInsets.only(bottom: reserve),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (final member in room.members.take(4))
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: ProfileAvatar(
                        bytes: c.link.groups.avatarOf(member),
                        fallbackName: c.link.groups.nameOf(member),
                        diameter: 42,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 17),
              Text(
                alone ? '邀请设备加入群聊' : '和群成员打个招呼',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                alone ? '从已配对的设备中选择成员。' : '消息和文件直接发送给每位成员。离线成员重连后会补收。',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: context.muted,
                  fontSize: 13,
                  height: 1.6,
                ),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: () => alone ? editGroup(room) : groupInfo(room.key),
                icon: Icon(
                  alone
                      ? Icons.group_add_outlined
                      : Icons.people_outline_rounded,
                  size: 18,
                ),
                label: Text(alone ? '邀请成员' : '查看群成员'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<T?> _groupPanel<T>(Widget child) {
    dismissKeyboard();
    resetReadTimers();
    scaffold.currentState?.closeDrawer();
    if (!c.desktop && context.compact) {
      return showModalBottomSheet<T>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: false,
        builder: (ctx) => Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
          child: SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * .88,
              ),
              child: child,
            ),
          ),
        ),
      );
    }
    return showDialog<T>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 430, maxHeight: 620),
          child: child,
        ),
      ),
    );
  }

  Future<void> _changeGroup(Future<void> Function() change) async {
    try {
      await change();
    } on LanException catch (error) {
      if (mounted) notice(error.message);
    } catch (error) {
      c.systemLog.failure(LogEvent.storage, error, throttle: true);
      if (mounted) problem('没有保存群聊更改，请检查本机存储');
    }
  }

  Future<void> editGroup([LanGroup? room]) async {
    if (c.switching || _submitting || choosing || c.clearing) return;
    final result = await _groupPanel<_GroupDraft>(
      _GroupEditor(controller: c, room: room),
    );
    if (!mounted || result == null) return;
    if (result.pair) return _switchDevice(null);
    if (room != null) {
      await _changeGroup(
        () => c.editGroup(room.key, name: result.name, invite: result.devices),
      );
      return;
    }
    final previous = c.chatKey;
    final burn = c.burnMode;
    if (burn &&
        (editor.text.isNotEmpty || sharedFiles.isNotEmpty) &&
        !await confirm('切换到新群聊？', '未发出的阅后即焚草稿不会保留。', '切换')) {
      return;
    }
    if (!mounted || previous != c.chatKey) return;
    await _changeGroup(() async {
      await c.createGroup(result.name, result.devices);
      if (!mounted) return;
      if (burn) discardAttachments(previous);
      _devicesOpen = true;
      navigate(0);
      toLatest();
    });
  }

  Future<void> deliveryInfo(Entry entry) async {
    if (!entry.mine || entry.group == null) return;
    await _groupPanel<void>(
      ListenableBuilder(
        listenable: c,
        builder: (ctx, _) {
          final group = c.link.groups.find(entry.peerKey);
          return _GroupPanel(
            title: '发送详情',
            body: [
              for (final target in entry.group!.recipients.entries)
                Builder(
                  builder: (context) {
                    final member = group?.member(target.key);
                    final name = member == null
                        ? '已退出的成员'
                        : c.link.groups.nameOf(member);
                    final status = switch (target.value) {
                      MemberDelivery.read => '已读',
                      MemberDelivery.delivered => '已送达',
                      MemberDelivery.queued =>
                        c.link.groups.online(entry.peerKey!, target.key)
                            ? '发送中'
                            : '等待上线',
                      MemberDelivery.failed => '发送失败',
                      MemberDelivery.cancelled => '已取消',
                      MemberDelivery.left => '停止发送',
                    };
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: ProfileAvatar(
                        bytes: member == null
                            ? null
                            : c.link.groups.avatarOf(member),
                        diameter: 36,
                        fallbackName: member == null ? '—' : name,
                      ),
                      title: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15),
                      ),
                      trailing: Text(
                        status,
                        style: TextStyle(color: ctx.muted, fontSize: 13),
                      ),
                    );
                  },
                ),
            ],
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('完成'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> groupInfo(String key) async {
    final action = await _groupPanel<String>(
      _GroupInfo(controller: c, groupKey: key),
    );
    if (!mounted || action == null) return;
    final room = c.link.groups.find(key);
    if (room == null) return;
    if (action == 'edit') return editGroup(room);
    if (action == 'leave') {
      final label = room.isOwner ? '解散群聊' : '退出群聊';
      if (!await confirm(
        '${room.isOwner ? '解散' : '退出'}「${room.name}」？',
        room.isOwner
            ? '成员收到通知后将停止互发。已保存的聊天记录和文件会保留。'
            : '你将不再收发群消息。已保存的记录、文件和设备配对会保留。',
        label,
      )) {
        return;
      }
      if (!mounted) return;
      await _changeGroup(() => c.leaveGroup(key));
      return;
    }
    final member = room.member(action);
    if (member == null || !room.isOwner) return;
    final name = c.link.groups.nameOf(member);
    if (!await confirm(
      '移除「$name」？',
      '其他成员同步名单后将停止向这台设备发送群消息。已有的私聊配对会保留。',
      '移除',
    )) {
      return;
    }
    if (mounted) await _changeGroup(() => c.editGroup(key, remove: member.id));
  }
}

class _GroupIcon extends StatelessWidget {
  const _GroupIcon({required this.room, required this.controller});
  final LanGroup room;
  final TransferController controller;
  @override
  Widget build(BuildContext context) {
    final members = room.members.take(4);
    final custom = members.any(
      (m) => controller.link.groups.avatarOf(m) != null,
    );
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        border: Border.all(color: context.line, width: .6),
        borderRadius: _avatarRadius(32),
        color: context.paper,
      ),
      alignment: Alignment.center,
      child: custom && members.length > 1
          ? Wrap(
              alignment: WrapAlignment.center,
              spacing: 1,
              runSpacing: 1,
              children: [
                for (final m in members)
                  ProfileAvatar(
                    bytes: controller.link.groups.avatarOf(m),
                    fallbackName: controller.link.groups.nameOf(m),
                    diameter: 13,
                  ),
              ],
            )
          : Icon(Icons.groups_rounded, size: 22, color: context.ink),
    );
  }
}

class _GroupPanel extends StatelessWidget {
  const _GroupPanel({
    required this.title,
    required this.body,
    required this.actions,
  });
  final String title;
  final List<Widget> body, actions;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (ctx, bounds) {
      // With a landscape keyboard, the header and actions can be taller than
      // the entire usable sheet. Let the whole form scroll in that case.
      final compact = bounds.maxHeight < 250;
      final header = Padding(
        padding: const EdgeInsets.fromLTRB(22, 12, 10, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 19,
                ),
              ),
            ),
            IconButton(
              onPressed: () => Navigator.pop(context),
              tooltip: '关闭',
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      );
      final content = Padding(
        padding: const EdgeInsets.fromLTRB(22, 4, 22, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: body,
        ),
      );
      final footer = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: actions,
        ),
      );
      final panel = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          compact
              ? content
              : Flexible(child: SingleChildScrollView(child: content)),
          const Divider(height: 1),
          footer,
        ],
      );
      return compact ? SingleChildScrollView(child: panel) : panel;
    },
  );
}

class _GroupEditor extends StatefulWidget {
  const _GroupEditor({required this.controller, this.room});
  final TransferController controller;
  final LanGroup? room;
  @override
  State<_GroupEditor> createState() => _GroupEditorState();
}

class _GroupEditorState extends State<_GroupEditor> {
  late final _name = TextEditingController(text: widget.room?.name);
  final _selected = <String>{};
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final group = widget.room;
    final create = group == null;
    final choices = widget.controller.link.pairedDevices
        .where((d) => group?.includesDevice(d.key) != true)
        .toList();
    final count = _selected.length;
    final full = (group?.members.length ?? 1) + count >= GroupLinks.maxMembers;
    final tooFew = create && choices.where((d) => d.supportsGroups).length < 2;
    final title = _name.text.trim();
    final valid =
        title.isNotEmpty &&
        title.runes.length <= 40 &&
        (create ? count >= 2 : count > 0 || group.name != title);
    void submit() {
      if (valid) {
        Navigator.pop(context, (name: title, devices: _selected, pair: false));
      }
    }

    return _GroupPanel(
      title: create ? '发起群聊' : '编辑群聊',
      body: [
        TextField(
          key: const ValueKey('group-name'),
          controller: _name,
          maxLength: 40,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => submit(),
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            labelText: '群名称',
            hintText: '输入群名称',
            counterText: '',
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: Text(
                create ? '选择成员' : '邀请成员',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              '已选 $count',
              style: TextStyle(color: context.muted, fontSize: 13),
            ),
          ],
        ),
        const SizedBox(height: 5),
        Text(
          full
              ? '群成员已达 ${GroupLinks.maxMembers} 人上限。'
              : create
              ? '至少选择两台已配对设备。对方上线后自动入群。'
              : choices.isEmpty
              ? '所有已配对设备都在群内。'
              : '新成员上线后自动入群，只会收到加入后发送的消息。',
          style: TextStyle(color: context.muted, fontSize: 13, height: 1.5),
        ),
        const SizedBox(height: 8),
        for (final device in choices)
          Builder(
            builder: (ctx) {
              final checked = _selected.contains(device.key);
              final enabled = device.supportsGroups && (checked || !full);
              void toggle() => setState(() {
                if (checked) {
                  _selected.remove(device.key);
                } else {
                  _selected.add(device.key);
                }
              });
              return CheckboxListTile(
                key: ValueKey('invite-${device.key}'),
                value: checked,
                contentPadding: EdgeInsets.zero,
                secondary: ProfileAvatar(
                  bytes: device.avatar,
                  diameter: 36,
                  fallbackName: device.name,
                ),
                title: Text(
                  device.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15),
                ),
                subtitle: Text(
                  device.supportsGroups ? device.ip : '请先用新版同频与这台设备连接一次',
                  style: TextStyle(fontSize: 12, color: ctx.muted),
                ),
                onChanged: enabled ? (_) => toggle() : null,
              );
            },
          ),
      ],
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        if (tooFew)
          FilledButton(
            onPressed: () => Navigator.pop(context, (
              name: '',
              devices: <String>{},
              pair: true,
            )),
            child: const Text('添加设备'),
          )
        else
          FilledButton(
            key: const ValueKey('submit-group'),
            onPressed: valid ? submit : null,
            child: Text(create ? '创建群聊' : '保存'),
          ),
      ],
    );
  }
}

class _GroupInfo extends StatelessWidget {
  const _GroupInfo({required this.controller, required this.groupKey});
  final TransferController controller;
  final String groupKey;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final service = controller.link.groups;
      final room = service.find(groupKey);
      if (room == null) {
        return _GroupPanel(
          title: '群聊已结束',
          body: const [],
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        );
      }
      return _GroupPanel(
        title: '群聊信息',
        body: [
          Text(
            room.name,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 5),
          Text(
            controller.groupStatus(room),
            style: TextStyle(color: context.muted, fontSize: 13),
          ),
          const Divider(height: 26),
          for (final member in room.members)
            Builder(
              builder: (ctx) {
                final me = member.id == room.me;
                final name = service.nameOf(member);
                final online = me
                    ? controller.link.running
                    : service.online(groupKey, member.id);
                final status = online
                    ? '在线'
                    : service.pending(room, member)
                    ? '等待同步'
                    : '离线';
                return ListTile(
                  key: ValueKey('group-member-${member.id}'),
                  contentPadding: EdgeInsets.zero,
                  leading: ProfileAvatar(
                    bytes: service.avatarOf(member),
                    fallbackName: name,
                    diameter: 36,
                  ),
                  title: Text(
                    me ? '$name（我）' : name,
                    style: const TextStyle(fontSize: 15),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    member.id == room.creator.id ? '群主 · $status' : status,
                    style: TextStyle(color: context.muted, fontSize: 12),
                  ),
                  trailing: !me && room.isOwner
                      ? IconButton(
                          tooltip: '移除 $name',
                          icon: const Icon(
                            Icons.person_remove_outlined,
                            size: 20,
                          ),
                          onPressed: () => Navigator.pop(ctx, member.id),
                        )
                      : null,
                );
              },
            ),
        ],
        actions: [
          TextButton(
            key: const ValueKey('leave-group'),
            onPressed: () => Navigator.pop(context, 'leave'),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: Text(room.isOwner ? '解散群聊' : '退出群聊'),
          ),
          if (room.isOwner)
            FilledButton.icon(
              onPressed: () => Navigator.pop(context, 'edit'),
              icon: const Icon(Icons.edit_outlined, size: 17),
              label: const Text('编辑群聊'),
            ),
        ],
      );
    },
  );
}
