part of 'app.dart';

extension _MessageActions on _Home {
  Widget quoted(Entry source, {bool composing = false}) {
    final title = c.authorOf(source);
    final preview = source.ephemeral ? '阅后即焚消息' : source.preview;
    return Container(
      key: composing ? const ValueKey('reply-draft') : null,
      margin: const EdgeInsets.only(bottom: 7),
      decoration: BoxDecoration(
        color: context.ink.withValues(alpha: .065),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: composing ? MainAxisSize.max : MainAxisSize.min,
        children: [
          Container(
            width: 2.5,
            height: 29,
            margin: const EdgeInsets.fromLTRB(9, 7, 9, 7),
            color: context.ink.withValues(alpha: .66),
          ),
          Flexible(
            fit: composing ? FlexFit.tight : FlexFit.loose,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: context.muted),
                ),
              ],
            ),
          ),
          if (composing)
            IconButton(
              tooltip: '取消回复',
              onPressed: () => c.chooseReply(null),
              icon: const Icon(Icons.close, size: 18),
            )
          else
            const SizedBox(width: 10),
        ],
      ),
    );
  }

  Future<void> _deleteMenu(Entry e) async {
    await _deleteItems([e]);
  }

  Future<bool> _deleteItems(List<Entry> rows) async {
    if (rows.isEmpty || !mounted) return false;
    final single = rows.length == 1;
    final key = c.chatKey;
    final both = rows.every(
      (e) =>
          c.belongsToPeer(e) &&
          (!c.link.online ||
              c.link.supportsActions ||
              e.ephemeral && c.link.supportsBurn),
    );
    // Only an explicit press on Delete can confirm. The scope is private
    // to this particular dialog and resets to local-only on each invocation.
    var everyone = false;
    ModalRoute<dynamic>? confirmation;
    final choice = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        confirmation = ModalRoute.of(ctx);
        if (single) _viewRoutes[rows.first] = confirmation!;
        final danger = ctx.dark
            ? const Color(0xffff7777)
            : const Color(0xffc6323a);
        final textStyle = TextStyle(color: ctx.ink, fontSize: 15, height: 1.45);
        return StatefulBuilder(
          builder: (ctx, change) => AlertDialog(
            key: const ValueKey('delete-message-dialog'),
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 22,
              vertical: 18,
            ),
            titlePadding: const EdgeInsets.fromLTRB(22, 20, 22, 0),
            contentPadding: const EdgeInsets.fromLTRB(22, 12, 22, 2),
            actionsPadding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            title: const Text(
              '删除消息',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 19),
            ),
            content: SizedBox(
              width: 300,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      single ? '确定要删除这条消息吗？' : '确定要删除选中的 ${rows.length} 条消息吗？',
                      style: textStyle,
                    ),
                    if (both) ...[
                      const SizedBox(height: 7),
                      MergeSemantics(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(7),
                          onTap: () => change(() => everyone = !everyone),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 44),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 23,
                                  child: Checkbox(
                                    key: const ValueKey('delete-for-both'),
                                    value: everyone,
                                    onChanged: (v) =>
                                        change(() => everyone = v ?? false),
                                    activeColor: ctx.ink,
                                    checkColor: ctx.contrasting,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ),
                                const SizedBox(width: 11),
                                Expanded(
                                  child: Text('同时为对方删除', style: textStyle),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (rows.any((e) => !e.ephemeral && e.fileName != null))
                      Text(
                        '已保存的文件会保留。',
                        style: TextStyle(fontSize: 12.5, color: ctx.muted),
                      ),
                    if (everyone && !c.link.online)
                      Text(
                        '重连后同步删除。',
                        style: TextStyle(fontSize: 12.5, color: ctx.muted),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                autofocus: c.desktop,
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              TextButton(
                key: const ValueKey('confirm-delete'),
                onPressed: () => Navigator.pop(ctx, everyone && both),
                style: TextButton.styleFrom(foregroundColor: danger),
                child: const Text(
                  '删除',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        );
      },
    );
    if (single) _viewRoutes.remove(rows.first);
    if (choice != null) await confirmation?.completed;
    if (choice == null || !mounted || c.chatKey != key) return false;
    final client = c;
    if (single) {
      if (!client.messages.contains(rows.first)) return false;
      await client.delete(rows.first, forBoth: choice);
    } else {
      await client.deleteBatch(rows, forBoth: choice);
    }
    if (choice && !client.link.online) notice('另一台设备重连后将同步删除');
    return true;
  }

  Rect _anchorFor(Entry e, Offset? position) {
    final ctx = (page == 0 && !searching ? _bubbles : _collectionKeys)[e.id];
    final box = ctx?.mounted == true ? ctx!.findRenderObject() : null;
    if (box is RenderBox && box.attached && box.hasSize) {
      return MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      );
    }
    return Rect.fromCenter(
      center: position ?? MediaQuery.sizeOf(context).center(Offset.zero),
      width: 16,
      height: 16,
    );
  }

  List<BubbleAction> messageActions(Entry e, {String? selection}) {
    final desktop = _windows && !e.ephemeral;
    final attachment = desktop && e.fileName != null && e.path != null;
    final selectedText = selection != null && selection.isNotEmpty;
    final partial = selectedText && selection != e.text;
    return <BubbleAction>[
      if (!e.ephemeral) ...[
        if (e.text != null || attachment)
          const BubbleAction('copy', '复制', Icons.copy_rounded)
        else if (!e.active)
          const BubbleAction('save', '另存为', Icons.download_outlined),
        if (attachment && e.picture)
          const BubbleAction('edit', '编辑', Icons.edit_outlined),
        if (partial)
          const BubbleAction('allText', '全选', Icons.select_all_rounded),
        if (selectedText && desktop)
          const BubbleAction('find', '在聊天中搜索', Icons.search_rounded),
        if (attachment &&
            (c.link.pairedDevices.isNotEmpty || c.groups.isNotEmpty))
          const BubbleAction(
            'forward',
            '转发…',
            Icons.reply_rounded,
            separate: true,
          ),
        if (!desktop || !selectedText)
          BubbleAction(
            'favorite',
            e.star ? '取消收藏' : '收藏',
            e.star ? Icons.star_rounded : Icons.star_border_rounded,
          ),
        if ((!desktop || !selectedText) && c.canSeal(e))
          const BubbleAction(
            'seal',
            '阅后即焚',
            Icons.local_fire_department_outlined,
          ),
      ],
      if (!selectedText && e.mine && e.group != null)
        const BubbleAction('delivery', '发送详情', Icons.done_all_rounded),
      if (page == 0 && !searching)
        BubbleAction(
          'select',
          '多选',
          Icons.check_circle_outline_rounded,
          separate: desktop && selectedText,
        ),
      if (c.hasChat)
        BubbleAction(
          'reply',
          desktop ? '引用' : '回复',
          Icons.format_quote_rounded,
        ),
      if (attachment) ...[
        if (e.picture || e.video)
          const BubbleAction(
            'view',
            '用窗口打开',
            Icons.open_in_new_rounded,
            separate: true,
          ),
        BubbleAction(
          'save',
          '另存为…',
          Icons.file_download_outlined,
          separate: !e.picture && !e.video,
        ),
        if (e.picture || e.video || _safeToOpen(e))
          const BubbleAction('openWith', '打开方式…', Icons.apps_rounded),
        const BubbleAction('revealFile', '在文件夹中显示', Icons.folder_open_outlined),
      ],
      if (e.active) const BubbleAction('cancel', '取消发送', Icons.cancel_outlined),
      if (e.delivery == Delivery.failed || e.delivery == Delivery.cancelled)
        const BubbleAction('retry', '重试', Icons.refresh_rounded),
      if (!desktop || !selectedText)
        const BubbleAction(
          'delete',
          '删除',
          Icons.delete_outline_rounded,
          danger: true,
        ),
    ];
  }

  Future<void> actions(Entry e, [Offset? position]) async {
    if (!c.messages.contains(e)) return;
    final anchor = _anchorFor(e, position);
    final selected = await showBubbleMenu(
      context,
      anchor: anchor,
      mine: e.mine,
      items: messageActions(e),
      desktopPosition: _windows && !e.ephemeral
          ? position ?? anchor.center
          : null,
      register: (route) => _viewRoutes[e] = route,
    );
    _viewRoutes.remove(e);
    await performAction(e, selected);
  }

  Future<void> performAction(
    Entry e,
    String? selected, {
    String? selection,
  }) async {
    if (!mounted || !c.messages.contains(e)) return;
    try {
      switch (selected) {
        case 'delivery':
          await deliveryInfo(e);
        case 'copy':
          if (e.ephemeral) return;
          if (e.text != null) {
            await copy(selection?.isNotEmpty == true ? selection! : e.text!);
          } else {
            await fileAction(e, 'copyAttachment');
          }
        case 'find':
          if (selection != null && !e.ephemeral) {
            if (!searching) toggleSearch();
            query.text = selection;
          }
        case 'view':
          await view(e);
        case 'edit':
          if (e.picture) await view(e, edit: true);
        case 'openWith' || 'revealFile':
          await fileAction(e, selected!);
        case 'forward':
          await forwardAttachment(e);
        case 'favorite':
          await c.favorite(e);
        case 'save':
          await save(e);
        case 'cancel':
          if (e.active) await c.cancel(e);
        case 'retry':
          await c.retry(e);
        case 'delete':
          await _deleteMenu(e);
        case 'select':
          selectOne(e);
        case 'reply':
          if (page != 0 || searching) navigate(0);
          c.chooseReply(e);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && c.messages.contains(e)) inputFocus.requestFocus();
          });
        case 'seal':
          final seconds = await _chooseSeconds(seal: true);
          if (seconds != null && mounted && c.messages.contains(e)) {
            await c.seal(e, seconds);
            if (!c.link.online) notice('对方重连后将同步隐藏消息');
          }
      }
    } catch (err) {
      notice(
        err is LanException
            ? err.message
            : err is FormatException
            ? err.message
            : '操作失败，请检查文件和存储空间',
      );
    }
  }

  Widget messageBody(Entry e, double reserve, double width) {
    return Builder(
      builder: (ctx) {
        _bubbles.removeWhere((_, value) => !value.mounted);
        _bubbles[e.id] = ctx;
        final parent = c.referenced(e.replyTo);
        return GestureDetector(
          key: ValueKey('bubble-${e.id}'),
          behavior: HitTestBehavior.opaque,
          onSecondaryTapUp: (d) => actions(e, d.globalPosition),
          onLongPressStart: c.desktop
              ? null
              : (d) => actions(e, d.globalPosition),
          child: _visibleMessageHost(
            e,
            reserve,
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: width),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: e.mine
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.start,
                children: [
                  if (parent != null &&
                      !e.ephemeral &&
                      !_leaving.containsKey(e.id))
                    quoted(parent),
                  if (e.text != null)
                    _content(e)
                  else
                    dragSource(
                      e,
                      AnimatedSize(
                        alignment: e.mine
                            ? Alignment.topRight
                            : Alignment.topLeft,
                        duration: _duration(context, 185),
                        curve: Curves.easeOutCubic,
                        child: _content(e),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
