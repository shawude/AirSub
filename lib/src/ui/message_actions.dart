part of 'app.dart';

extension _MessageActions on _Home {
  Widget quoted(Entry source, {bool composing = false}) {
    final title = source.mine ? '我' : c.peer;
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
    final both =
        c.belongsToPeer(e) &&
        (!c.link.online ||
            c.link.supportsActions ||
            e.ephemeral && c.link.supportsBurn);
    final choice = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          '删除消息？',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
        ),
        content: SizedBox(
          width: 330,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.person_outline_rounded),
                  title: const Text('仅为自己删除'),
                  subtitle: const Text('另一台设备保留这条消息'),
                  onTap: () => Navigator.pop(ctx, false),
                ),
                if (both)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.delete_outline_rounded),
                    title: const Text('为双方删除'),
                    subtitle: Text(
                      c.link.online ? '从两台设备的聊天记录中移除' : '设备重连后同步删除',
                    ),
                    onTap: () => Navigator.pop(ctx, true),
                  ),
                if (!e.ephemeral && e.fileName != null)
                  Text(
                    '不会删除原文件或已下载的文件。',
                    style: TextStyle(color: ctx.muted, fontSize: 12),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (choice == null || !mounted || !c.messages.contains(e)) return;
    await c.delete(e, forBoth: choice);
    if (choice && !c.link.online) notice('另一台设备重连后将同步删除');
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

  Future<void> actions(Entry e, [Offset? position]) async {
    if (!c.messages.contains(e)) return;
    final items = <BubbleAction>[
      if (!e.ephemeral) ...[
        if (e.text != null)
          const BubbleAction('copy', '复制', Icons.copy_rounded)
        else if (!e.active)
          const BubbleAction('save', '另存为', Icons.download_outlined),
        BubbleAction(
          'favorite',
          e.star ? '取消收藏' : '收藏',
          e.star ? Icons.star_rounded : Icons.star_border_rounded,
        ),
        if (c.canSeal(e))
          const BubbleAction(
            'seal',
            '阅后即焚',
            Icons.local_fire_department_outlined,
          ),
      ],
      if (c.link.paired) const BubbleAction('reply', '回复', Icons.reply_rounded),
      if (e.active) const BubbleAction('cancel', '取消发送', Icons.cancel_outlined),
      if (e.delivery == Delivery.failed || e.delivery == Delivery.cancelled)
        const BubbleAction('retry', '重试', Icons.refresh_rounded),
      const BubbleAction(
        'delete',
        '删除',
        Icons.delete_outline_rounded,
        danger: true,
      ),
    ];
    final selected = await showBubbleMenu(
      context,
      anchor: _anchorFor(e, position),
      mine: e.mine,
      items: items,
      register: (route) => _viewRoutes[e] = route,
    );
    _viewRoutes.remove(e);
    if (!mounted || !c.messages.contains(e)) return;
    try {
      switch (selected) {
        case 'copy':
          if (!e.ephemeral && e.text != null) await copy(e.text!);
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
          onLongPressStart: (d) => actions(e, d.globalPosition),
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
                    AnimatedSize(
                      alignment: e.mine
                          ? Alignment.topRight
                          : Alignment.topLeft,
                      duration: _duration(context, 185),
                      curve: Curves.easeOutCubic,
                      child: _content(e),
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
