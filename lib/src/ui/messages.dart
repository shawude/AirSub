part of 'app.dart';

extension _Messages on _Home {
  String _date(DateTime t) {
    final now = DateTime.now();
    if (DateUtils.isSameDay(t, now)) return '今天';
    if (DateUtils.isSameDay(t, DateTime(now.year, now.month, now.day - 1))) {
      return '昨天';
    }
    return '${t.year}/${t.month}/${t.day}';
  }

  Future<void> copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      notice('已复制到剪贴板');
    } on PlatformException {
      notice('复制失败，请重试');
    }
  }

  Widget pendingFiles() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: ListTile(
      title: Text('待发送  ${sharedFiles.length} 个文件'),
      leading: IconButton(
        tooltip: '移除',
        onPressed: () {
          sharedFiles.clear();
          refresh();
        },
        icon: const Icon(Icons.close),
      ),
      trailing: FilledButton(
        onPressed: c.link.paired
            ? () {
                final files = List.of(sharedFiles);
                sharedFiles.clear();
                refresh();
                unawaited(receiveFiles(files));
              }
            : null,
        child: const Text('确认发送'),
      ),
    ),
  );
  Widget incomingBar() {
    final job = c.incoming.entries.first;
    final (received, total) = job.value;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 7),
      child: Row(
        children: [
          const Icon(Icons.file_download_outlined),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '正在接收   ${formatSize(received)} / ${formatSize(total)}',
                  style: const TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 5),
                _Meter(key: ValueKey(job.key), bytes: received, total: total),
              ],
            ),
          ),
          IconButton(
            tooltip: '取消接收',
            onPressed: () => c.link.cancel(job.key),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }

  Widget conversation({double reserve = 0}) {
    final entries = _leaving.isEmpty ? c.messages : List<Entry>.of(c.messages);
    for (final exit in _leaving.values) {
      entries.insert(exit.index.clamp(0, entries.length), exit.entry);
    }
    if (entries.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: reserve),
        child: Center(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(26),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!c.desktop &&
                      c.art &&
                      MediaQuery.viewInsetsOf(context).bottom == 0)
                    SizedBox(height: 152, child: listener())
                  else
                    _pairSymbol(),
                  const SizedBox(height: 19),
                  Text(
                    c.link.online ? '已连接到${c.peer}' : '等待${c.peer}上线',
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w600,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    c.link.online
                        ? (c.desktop
                              ? '在下方输入文字，或把文件拖进窗口。'
                              : '输入消息，或通过系统分享发送照片和文件。')
                        : '可以先写下消息，连接恢复后会自动发送。',
                    style: TextStyle(color: context.muted),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 18),
                  OutlinedButton.icon(
                    onPressed: () => pick(false),
                    icon: const Icon(Icons.folder_open),
                    label: const Text('选择文件'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Stack(
      children: [
        ListView.builder(
          key: const PageStorageKey('conversation'),
          controller: scroll,
          reverse: true,
          padding: EdgeInsets.fromLTRB(
            context.compact ? 14 : 32,
            18,
            context.compact ? 14 : 32,
            18 + reserve,
          ),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          itemCount: entries.length,
          findChildIndexCallback: (key) {
            if (key is! ValueKey<String>) return null;
            final idx = entries.lastIndexWhere((e) => e.id == key.value);
            return idx == -1 ? null : entries.length - idx - 1;
          },
          itemBuilder: (ctx, i) {
            final index = entries.length - i - 1;
            final m = entries[index];
            final day =
                index == 0 ||
                !DateUtils.isSameDay(m.date, entries[index - 1].date);
            final row = Column(
              children: [
                if (day)
                  Padding(
                    padding: const EdgeInsets.only(top: 2, bottom: 21),
                    child: Text(
                      _date(m.date),
                      style: TextStyle(color: ctx.muted, fontSize: 12),
                    ),
                  ),
                _message(m, reserve),
                const SizedBox(height: 21),
              ],
            );
            if (_leaving.containsKey(m.id)) return closingRow(m, row);
            return _Arrival(
              key: ValueKey(m.id),
              phase: m.id,
              enter: _freshIds.remove(m.id),
              offset: Offset(m.mine ? 14 : -8, m.mine ? 21 : 9),
              grow: true,
              millis: m.mine ? 270 : 210,
              child: row,
            );
          },
        ),
        ListenableBuilder(
          listenable: scroll,
          builder: (ctx, _) {
            final visible = scroll.hasClients && scroll.offset >= 300;
            return Positioned(
              bottom: 12 + reserve,
              right: 20,
              child: IgnorePointer(
                ignoring: !visible,
                child: ExcludeFocus(
                  excluding: !visible,
                  child: AnimatedScale(
                    scale: visible ? 1 : 0,
                    duration: _duration(ctx, 160),
                    curve: Curves.easeOutCubic,
                    child: IconButton.filled(
                      onPressed: toLatest,
                      tooltip: '回到底部',
                      icon: const Icon(Icons.arrow_downward_rounded),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _message(Entry m, double reserve) {
    final narrow = context.compact;
    final historical =
        !m.mine && m.peerKey != null && m.peerKey != c.link.peerKey;
    final dir = m.mine ? TextDirection.rtl : TextDirection.ltr;
    final width = math.max(
      110.0,
      math.min(
        565.0,
        MediaQuery.sizeOf(context).width * (narrow ? 0.66 : 0.49),
      ),
    );
    final caption = TextStyle(fontSize: 12, color: context.muted);
    return Row(
      textDirection: dir,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          onTap: m.mine
              ? settings
              : historical
              ? null
              : devices,
          child: ProfileAvatar(
            bytes: m.mine
                ? c.avatar
                : historical
                ? null
                : c.peerAvatar,
            diameter: narrow ? 34 : 40,
          ),
        ),
        SizedBox(width: narrow ? 9 : 13),
        Flexible(
          child: Column(
            crossAxisAlignment: m.mine
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                textDirection: dir,
                spacing: 6,
                runSpacing: 2,
                children: [
                  if (!narrow)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 154),
                      child: Text(
                        m.mine
                            ? c.name
                            : historical
                            ? '历史设备'
                            : c.peer,
                        style: caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  Text(fullTimestamp(m.date), style: caption),
                  if (m.mine)
                    _Arrival(
                      phase: (m.delivery, m.readAt != null),
                      offset: const Offset(0, 3),
                      child: Tooltip(
                        message: m.readAt == null
                            ? m.status
                            : '已读  ${fullTimestamp(m.readAt!)}',
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (m.delivery == Delivery.sent) ...[
                              Icon(
                                m.readAt == null
                                    ? Icons.check_rounded
                                    : Icons.done_all_rounded,
                                size: 15,
                                color: context.muted,
                              ),
                              const SizedBox(width: 2),
                            ],
                            Flexible(
                              child: Text(
                                m.status,
                                style: caption,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  AnimatedSwitcher(
                    duration: _duration(context, 150),
                    transitionBuilder: (child, a) =>
                        ScaleTransition(scale: a, child: child),
                    child: m.star
                        ? Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Icon(
                              Icons.star_rounded,
                              size: 15,
                              color: context.muted,
                            ),
                          )
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisSize: MainAxisSize.min,
                textDirection: dir,
                children: [
                  Flexible(
                    child: GestureDetector(
                      onSecondaryTapUp: (d) => actions(m, d.globalPosition),
                      onLongPressStart: (d) => actions(m, d.globalPosition),
                      child: _visibleMessageHost(
                        m,
                        reserve,
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: width),
                          child: m.text != null
                              ? _content(m)
                              : AnimatedSize(
                                  alignment: m.mine
                                      ? Alignment.topRight
                                      : Alignment.topLeft,
                                  duration: _duration(context, 180),
                                  curve: Curves.easeOutCubic,
                                  child: _content(m),
                                ),
                        ),
                      ),
                    ),
                  ),
                  if (narrow && m.text != null)
                    IconButton(
                      tooltip: '复制',
                      onPressed: () => copy(m.text!),
                      icon: Icon(
                        Icons.copy_outlined,
                        size: 17,
                        color: context.muted,
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                  if (!narrow || m.text == null)
                    IconButton(
                      tooltip: '消息选项',
                      onPressed: () => actions(m),
                      icon: Icon(
                        Icons.more_horiz,
                        color: context.muted,
                        size: 18,
                      ),
                    ),
                ],
              ),
              if (m.delivery != Delivery.sent)
                Wrap(
                  spacing: 6,
                  children: [
                    if (m.active)
                      TextButton(
                        onPressed: () => c.cancel(m),
                        child: const Text('取消发送'),
                      ),
                    if (m.delivery == Delivery.failed ||
                        m.delivery == Delivery.cancelled)
                      TextButton(
                        onPressed: () => c.retry(m),
                        child: const Text('重试'),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _visibleMessageHost(Entry m, double reserve, Widget child) {
    if (_leaving.containsKey(m.id)) {
      return RemovalEffect(
        burn: m.ephemeral,
        mine: m.mine,
        onFinished: () => finishRemoval(m.id),
        child: child,
      );
    }
    return m.unread && m.peerKey != null && m.peerKey == c.link.peerKey
        ? _VisibleMessage(home: this, entry: m, reserve: reserve, child: child)
        : child;
  }

  Widget _content(Entry m) {
    if (m.ephemeral) return burnCover(m);
    if (m.text != null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
        decoration: BoxDecoration(
          color: m.mine ? context.ink : context.surface,
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(m.mine ? 14 : 4),
            topRight: Radius.circular(m.mine ? 4 : 14),
            bottomLeft: const Radius.circular(14),
            bottomRight: const Radius.circular(14),
          ),
        ),
        child: GestureDetector(
          onLongPress: () => actions(m),
          onSecondaryTapUp: (d) => actions(m, d.globalPosition),
          child: Text(
            m.text!,
            style: TextStyle(
              color: m.mine ? context.contrasting : context.ink,
              fontSize: 15,
              height: 1.55,
            ),
          ),
        ),
      );
    }
    if (m.picture && m.delivery == Delivery.sent) {
      return GestureDetector(
        onTap: () => view(m),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: context.compact ? 260 : 352,
              maxHeight: 300,
            ),
            child: Image.file(
              File(m.path!),
              cacheWidth: 800,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => _file(m),
            ),
          ),
        ),
      );
    }
    return _file(m);
  }

  Widget _file(Entry m) {
    final suffix = p.extension(m.fileName!).replaceFirst('.', '').toUpperCase();
    return Container(
      width: 310,
      decoration: BoxDecoration(
        color: gray(context.dark ? 36 : 255),
        border: Border.all(color: gray(context.dark ? 61 : 222)),
        borderRadius: BorderRadius.circular(13),
      ),
      padding: EdgeInsets.symmetric(
        vertical: 13,
        horizontal: context.compact ? 9 : 15,
      ),
      child: Row(
        children: [
          Container(
            width: 37,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.ink,
              borderRadius: BorderRadius.circular(5),
            ),
            padding: const EdgeInsets.all(3),
            child: FittedBox(
              child: Text(
                suffix.isEmpty || suffix.length > 5 ? 'FILE' : suffix,
                style: TextStyle(
                  color: context.contrasting,
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: InkWell(
              onTap: () => view(m),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    m.fileName!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    '${formatSize(m.size)} · ${m.status}',
                    style: TextStyle(fontSize: 12, color: context.muted),
                  ),
                  _Band(
                    child: m.delivery == Delivery.sending
                        ? _Meter(bytes: m.transferred, total: m.size)
                        : null,
                  ),
                ],
              ),
            ),
          ),
          if (!m.active)
            IconButton(
              tooltip: '另存为',
              onPressed: () => save(m),
              icon: const Icon(Icons.download_rounded, size: 20),
              visualDensity: VisualDensity.compact,
            ),
        ],
      ),
    );
  }

  Future<void> save(Entry m) async {
    if (m.ephemeral) return;
    try {
      if (await PlatformBridge.accepted('saveAs', {
        'path': m.path!,
        'name': m.fileName!,
      })) {
        notice('文件已保存');
      }
    } on PlatformException catch (e) {
      notice(e.message ?? '保存失败，请检查文件是否存在');
    }
  }

  Future<void> view(Entry m) async {
    if (m.ephemeral) {
      await reveal(m);
      return;
    }
    if (m.unread && c.foreground) await c.markVisible(m);
    if (!mounted) return;
    if (m.text != null) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('查看文字'),
          content: SingleChildScrollView(child: SelectableText(m.text!)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                copy(m.text!);
              },
              child: const Text('复制'),
            ),
          ],
        ),
      );
      return;
    }
    if (!await File(m.path!).exists()) {
      notice('文件已被移走或删除');
      return;
    }
    if (!mounted) return;
    if (m.picture) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => Dialog.fullscreen(
          child: SafeArea(
            child: Column(
              children: [
                Row(
                  children: [
                    const CloseButton(),
                    Expanded(
                      child: Text(m.fileName!, overflow: TextOverflow.ellipsis),
                    ),
                    IconButton(
                      tooltip: '另存为',
                      onPressed: () => save(m),
                      icon: const Icon(Icons.download_rounded),
                    ),
                  ],
                ),
                Expanded(
                  child: InteractiveViewer(
                    minScale: .5,
                    maxScale: 5,
                    child: Center(
                      child: Image.file(
                        File(m.path!),
                        cacheWidth: 3000,
                        errorBuilder: (_, _, _) => const Text('无法预览这张图片'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return;
    }
    final extension = p.extension(m.fileName!).toLowerCase();
    const allowed = {
      '.txt',
      '.csv',
      '.pdf',
      '.jpg',
      '.jpeg',
      '.png',
      '.mp3',
      '.mp4',
      '.mov',
      '.webp',
      '.wav',
      '.docx',
      '.pptx',
      '.xlsx',
      '.heic',
      '.m4a',
    };
    if (!allowed.contains(extension)) {
      if (await confirm('另存文件？', '该文件类型不支持直接打开。请确认文件来源后另存。', '另存为')) {
        await save(m);
      }
      return;
    }
    try {
      if (!await PlatformBridge.accepted('openFile', {'path': m.path!})) {
        notice('没有可用的打开方式，请另存为');
      }
    } on PlatformException {
      notice('无法打开文件，请尝试另存为');
    }
  }

  Future<void> actions(Entry m, [Offset? position]) async {
    final items = m.ephemeral
        ? <String, String>{
            if (!m.mine && m.readAt == null) 'view': '查看一次',
            if (m.delivery == Delivery.failed) 'retry': '重试',
            'destroy': '立即销毁',
          }
        : <String, String>{
            'view': m.text != null ? '查看文字' : '打开文件',
            if (m.text != null) 'copy': '复制文字' else 'save': '另存为',
            'favorite': m.star ? '取消收藏' : '收藏',
            if (m.active) 'cancel': '取消发送',
            if (m.delivery == Delivery.failed ||
                m.delivery == Delivery.cancelled)
              'retry': '重试',
            'delete': '删除记录',
          };
    String? result;
    if (position != null && !context.compact) {
      final size = MediaQuery.sizeOf(context);
      result = await showMenu<String>(
        context: context,
        position: RelativeRect.fromLTRB(
          position.dx,
          position.dy,
          size.width - position.dx,
          size.height - position.dy,
        ),
        items: items.entries
            .map(
              (item) => PopupMenuItem(value: item.key, child: Text(item.value)),
            )
            .toList(),
      );
    } else if (context.compact) {
      result = await showModalBottomSheet<String>(
        context: context,
        useSafeArea: true,
        builder: (ctx) => SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final item in items.entries)
                  ListTile(
                    title: Text(item.value),
                    onTap: () => Navigator.pop(ctx, item.key),
                  ),
              ],
            ),
          ),
        ),
      );
    } else {
      result = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('消息选项'),
          children: [
            for (final item in items.entries)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, item.key),
                child: Text(item.value),
              ),
          ],
        ),
      );
    }
    if (!mounted) return;
    switch (result) {
      case 'view':
        await view(m);
      case 'save':
        await save(m);
      case 'copy':
        await copy(m.text!);
      case 'favorite':
        await c.favorite(m);
      case 'cancel':
        if (m.active) await c.cancel(m);
      case 'retry':
        await c.retry(m);
      case 'destroy':
        if (await confirm('立即销毁？', '两端都将移除这条消息。离线时会在重连后同步。', '销毁')) {
          await c.destroy(m);
        }
      case 'delete':
        if (await confirm(
          '删除本机记录？',
          !c.desktop && m.mine && m.path != null
              ? '这条记录和用于发送的应用内副本将被删除，原文件不受影响。'
              : '只移除本机的这条记录，已接收的文件会保留。',
          '删除',
        )) {
          await c.delete(m);
        }
    }
  }

  Widget collection() {
    final text = query.text.trim().toLowerCase();
    final available = c.messages.reversed.where((m) {
      if (m.ephemeral) return false;
      if (page == 1 && m.text != null ||
          page == 2 && m.text == null ||
          page == 3 && !m.star) {
        return false;
      }
      if (!m.preview.toLowerCase().contains(text)) return false;
      return switch (filter) {
        1 => m.picture,
        2 => m.fileName != null && !m.picture,
        _ => true,
      };
    }).toList();
    return Column(
      children: [
        if (page == 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 16, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 8,
                children: [
                  for (int i = 0; i < 3; i++)
                    ChoiceChip(
                      showCheckmark: false,
                      selectedColor: context.ink,
                      selected: filter == i,
                      label: Text(
                        ['全部', '图片', '文件'][i],
                        style: TextStyle(
                          color: filter == i
                              ? context.contrasting
                              : context.ink,
                        ),
                      ),
                      onSelected: (_) {
                        filter = i;
                        refresh();
                      },
                    ),
                ],
              ),
            ),
          ),
        Expanded(
          child: available.isEmpty
              ? Center(
                  child: Text(
                    searching
                        ? '没有匹配的内容'
                        : [
                            '没有匹配的内容',
                            '还没有传输文件',
                            '互传过的文字会保留在这里',
                            '还没有收藏消息',
                          ][page],
                    style: TextStyle(color: context.muted),
                  ),
                )
              : ListView.separated(
                  key: PageStorageKey((page, filter, searching)),
                  padding: EdgeInsets.fromLTRB(
                    context.compact ? 5 : 20,
                    8,
                    context.compact ? 5 : 20,
                    !c.desktop && context.compact && c.floating
                        ? 86 + GlassBar.floor(context)
                        : 8,
                  ),
                  itemCount: available.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: context.line),
                  itemBuilder: (ctx, i) {
                    final m = available[i];
                    _collectionKeys.removeWhere(
                      (_, element) => !element.mounted,
                    );
                    _collectionKeys[m.id] = ctx;
                    return GestureDetector(
                      onSecondaryTapUp: (d) => actions(m, d.globalPosition),
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 6,
                        ),
                        leading: m.picture
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Image.file(
                                  File(m.path!),
                                  width: 43,
                                  height: 44,
                                  cacheWidth: 120,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) =>
                                      const Icon(Icons.broken_image_outlined),
                                ),
                              )
                            : Icon(
                                m.text == null
                                    ? Icons.insert_drive_file_outlined
                                    : Icons.content_paste,
                                size: 26,
                              ),
                        title: Text(
                          m.preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${fullTimestamp(m.date)} · ${m.status}${m.fileName == null ? '' : ' · ${formatSize(m.size)}'}',
                          maxLines: ctx.compact ? 3 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: ctx.muted, fontSize: 12),
                        ),
                        onTap: () => view(m),
                        onLongPress: () => actions(m),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!context.compact || m.star)
                              IconButton(
                                tooltip: m.star ? '取消收藏' : '收藏',
                                onPressed: () => c.favorite(m),
                                icon: AnimatedSwitcher(
                                  duration: _duration(context, 140),
                                  transitionBuilder: (child, a) =>
                                      ScaleTransition(scale: a, child: child),
                                  child: Icon(
                                    m.star ? Icons.star : Icons.star_outline,
                                    key: ValueKey(m.star),
                                  ),
                                ),
                              ),
                            IconButton(
                              tooltip: m.text == null ? '另存为' : '复制',
                              onPressed: () =>
                                  m.text == null ? save(m) : copy(m.text!),
                              icon: Icon(
                                m.text == null
                                    ? Icons.download_outlined
                                    : Icons.copy_outlined,
                              ),
                            ),
                            IconButton(
                              tooltip: '更多',
                              onPressed: () => actions(m),
                              icon: const Icon(Icons.more_horiz),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget composer() {
    final narrow = context.compact;
    final small = MediaQuery.sizeOf(context).height < 540;
    final field = Focus(
      onKeyEvent: (node, event) {
        if (!c.desktop ||
            event.logicalKey != LogicalKeyboardKey.enter ||
            HardwareKeyboard.instance.isShiftPressed ||
            (c.ctrlEnter && !HardwareKeyboard.instance.isControlPressed) ||
            editor.value.composing.isValid) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent) unawaited(submit());
        return KeyEventResult.handled;
      },
      child: TextField(
        controller: editor,
        focusNode: inputFocus,
        minLines: small
            ? 1
            : narrow
            ? 1
            : 2,
        maxLines: small
            ? 2
            : narrow
            ? 4
            : 5,
        textInputAction: TextInputAction.newline,
        keyboardType: TextInputType.multiline,
        style: const TextStyle(fontSize: 15, height: 1.5),
        decoration: InputDecoration(
          isCollapsed: true,
          contentPadding: EdgeInsets.zero,
          border: InputBorder.none,
          focusedBorder: InputBorder.none,
          enabledBorder: InputBorder.none,
          hintText: narrow ? '输入消息' : '输入消息，或将文件拖到这里',
          hintStyle: TextStyle(color: context.muted),
        ),
      ),
    );
    final bar = Row(
      children: [
        IconButton(
          tooltip: '发送图片',
          onPressed: () => pick(true),
          icon: const Icon(Icons.image_outlined),
        ),
        IconButton(
          tooltip: '发送文件',
          onPressed: () => pick(false),
          icon: const Icon(Icons.folder_outlined),
        ),
        IconButton(
          tooltip: '粘贴文字',
          onPressed: () async {
            final text = await Clipboard.getData(Clipboard.kTextPlain);
            if (text?.text?.isNotEmpty != true) {
              notice('剪贴板中没有文字');
              return;
            }
            final content = text!.text!, selection = editor.selection;
            final start = selection.isValid
                ? selection.start
                : editor.text.length;
            editor.value = TextEditingValue(
              text: editor.text.replaceRange(
                start,
                selection.isValid ? selection.end : start,
                content,
              ),
              selection: TextSelection.collapsed(
                offset: start + content.length,
              ),
            );
            inputFocus.requestFocus();
          },
          icon: const Icon(Icons.content_paste_rounded),
        ),
        if (narrow)
          IconButton(
            key: const ValueKey('compose-burn'),
            onPressed: composeBurn,
            tooltip: '阅后即焚',
            icon: const Icon(Icons.local_fire_department_outlined),
          )
        else
          TextButton.icon(
            key: const ValueKey('compose-burn'),
            onPressed: composeBurn,
            icon: const Icon(Icons.local_fire_department_outlined, size: 20),
            label: const Text('阅后即焚'),
          ),
        const Spacer(),
        if (narrow && MediaQuery.sizeOf(context).width < 365)
          IconButton.filled(
            tooltip: '发送',
            onPressed: submit,
            icon: const Icon(Icons.send_outlined, size: 18),
          )
        else
          FilledButton.icon(
            onPressed: submit,
            icon: const Icon(Icons.send_outlined, size: 17),
            label: const Text('发送'),
          ),
      ],
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 13, 10, 7),
      margin: EdgeInsets.fromLTRB(
        narrow ? 12 : 26,
        6,
        narrow ? 12 : 26,
        narrow ? 8 : 19,
      ),
      decoration: BoxDecoration(
        color: gray(context.dark ? 31 : 255),
        border: Border.all(color: gray(context.dark ? 68 : 219)),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: field,
          ),
          SizedBox(
            height: small
                ? 0
                : narrow
                ? 4
                : 16,
          ),
          bar,
        ],
      ),
    );
  }
}
