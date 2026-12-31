part of 'app.dart';

extension _Messages on _Home {
  String _date(DateTime t) {
    final now = DateTime.now();
    if (DateUtils.isSameDay(t, now)) return '今天';
    if (DateUtils.isSameDay(t, DateTime(now.year, now.month, now.day - 1))) {
      return '昨天';
    }
    final date = '${t.month}月${t.day}日';
    if (t.year != now.year) return '${t.year}年$date';
    final weekday = '一二三四五六日'[t.weekday - 1];
    return '$date  周$weekday';
  }

  Widget _daySeparator(DateTime date) {
    final rule = SizedBox(
      width: context.compact ? 32 : 48,
      child: Divider(height: 1, color: context.line),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 12,
        children: [
          rule,
          Flexible(
            child: Semantics(
              header: true,
              child: Text(
                _date(date),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: context.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          rule,
        ],
      ),
    );
  }

  Future<void> copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      notice('已复制到剪贴板');
    } on PlatformException {
      notice('复制失败，请重试');
    }
  }

  String _rateSuffix(String id) {
    final bytes = c.transferRate(id);
    return bytes == 0 ? '' : ' · ${formatSize(bytes)}/s';
  }

  Widget incomingBar() {
    final job = c.incoming.entries.first;
    final (received, total) = job.value;
    final speed = c.transferRate(job.key);
    const metric = TextStyle(
      fontSize: 12,
      fontFeatures: [ui.FontFeature.tabularFigures()],
    );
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
                Row(
                  children: [
                    Expanded(
                      child: FittedBox(
                        alignment: Alignment.centerLeft,
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '接收中  ${formatSize(received)} / ${formatSize(total)}',
                          style: metric,
                        ),
                      ),
                    ),
                    if (speed > 0) ...[
                      const SizedBox(width: 8),
                      Text('${formatSize(speed)}/s', style: metric),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                _Meter(key: ValueKey(job.key), bytes: received, total: total),
              ],
            ),
          ),
          IconButton(
            tooltip: '取消接收',
            onPressed: () => c.cancelIncoming(job.key),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }

  Widget conversation({double reserve = 0}) {
    final source = _leaving.isEmpty ? c.messages : List<Entry>.of(c.messages);
    for (final exit
        in _leaving.values.toList()
          ..sort((a, b) => a.index.compareTo(b.index))) {
      source.insert(exit.index.clamp(0, source.length), exit.entry);
    }
    final cached = _photoRows;
    final layout = selecting
        ? null
        : cached != null &&
              identical(cached.source, source) &&
              cached.count == source.length
        ? cached
        : (_photoRows = _PhotoRows(source));
    final entries = layout?.entries ?? source;
    if (entries.isEmpty) {
      if (c.currentGroup case final group?) return _emptyGroup(group, reserve);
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
                    SizedBox(width: 146, height: 152, child: listener())
                  else
                    _pairSymbol(),
                  const SizedBox(height: 19),
                  Text(
                    c.link.online ? '设备已连接' : '等待设备上线',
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
                    onPressed: choosing || _submitting
                        ? null
                        : () => pick(false),
                    icon: const Icon(Icons.folder_open),
                    label: Text(c.burnMode ? '选择图片或视频' : '选择文件'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return selectionGesture(
      Stack(
        children: [
          ListView.builder(
            key: const PageStorageKey('conversation'),
            scrollCacheExtent: c.desktop
                ? const ScrollCacheExtent.pixels(132)
                : null,
            controller: scroll,
            reverse: true,
            padding: EdgeInsets.fromLTRB(
              context.compact ? 4 : 16,
              18,
              context.compact ? 4 : 16,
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
              // Early close releases the payload before the deletion receipt
              // reaches disk. Hide the whole row, including avatar and time.
              if (m.ephemeral &&
                  !m.mine &&
                  m.readAt != null &&
                  !_disclosed.containsKey(m) &&
                  !_loadingPrivate.contains(m)) {
                return SizedBox.shrink(key: ValueKey(m.id));
              }
              final date = m.date.toLocal();
              final day =
                  index == 0 ||
                  !DateUtils.isSameDay(date, entries[index - 1].date.toLocal());
              final row = Column(
                children: [
                  if (day) _daySeparator(date),
                  selectionRow(m, _message(m, reserve, layout?.piles[m.id])),
                  const SizedBox(height: 9),
                ],
              );
              if (_leaving.containsKey(m.id)) return closingRow(m, row);
              final enter = _freshIds.remove(m.id);
              if (m.mine) {
                return _Outgoing(key: ValueKey(m.id), enter: enter, child: row);
              }
              return _Arrival(
                key: ValueKey(m.id),
                phase: m.id,
                enter: enter,
                offset: const Offset(-8, 9),
                grow: true,
                millis: 210,
                child: row,
              );
            },
          ),
          ListenableBuilder(
            listenable: scroll,
            builder: (ctx, _) {
              final visible =
                  scroll.positions.length == 1 && scroll.offset >= 300;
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
                        style: IconButton.styleFrom(
                          foregroundColor: ctx.contrasting,
                          backgroundColor: ctx.ink,
                        ),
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
      ),
    );
  }

  Widget _message(Entry m, double reserve, List<Entry>? photos) {
    final delivered =
        photos?.every((e) => e.delivery == Delivery.sent) ??
        m.delivery == Delivery.sent;
    final read = photos?.every((e) => e.readAt != null) ?? m.readAt != null;
    final narrow = context.compact;
    final status =
        m.group == null && m.delivery == Delivery.queued && c.chatOnline
        ? '排队中'
        : '${m.status}${_rateSuffix(m.id)}';
    final historical = !m.mine && m.peerKey != null && m.peerKey != c.chatKey;
    final dir = m.mine ? TextDirection.rtl : TextDirection.ltr;
    final width = math.max(
      110.0,
      math.min(
        565.0,
        MediaQuery.sizeOf(context).width * (narrow ? 0.66 : 0.49),
      ),
    );
    final caption = TextStyle(fontSize: 12, height: 1.4, color: context.muted);
    final diameter = narrow ? 34.0 : 40.0;
    final gap = narrow ? 8.0 : 11.0;
    return Column(
      children: [
        Row(
          textDirection: dir,
          children: [
            SizedBox(width: diameter + gap),
            Flexible(
              child: _SendPart(
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  textDirection: dir,
                  spacing: 6,
                  runSpacing: 2,
                  children: [
                    if (!m.mine && m.group != null)
                      Text(
                        c.authorOf(m),
                        style: caption.copyWith(
                          color: context.ink,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    Text(fullTimestamp(m.date), style: caption),
                    if (m.mine)
                      _Arrival(
                        phase: (m.delivery, read),
                        offset: const Offset(0, 3),
                        child: Tooltip(
                          message: m.readAt == null || photos != null
                              ? ''
                              : '已读  ${fullTimestamp(m.readAt!)}',
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (delivered) ...[
                                Icon(
                                  !read
                                      ? Icons.check_rounded
                                      : Icons.done_all_rounded,
                                  size: 15,
                                  color: context.muted,
                                ),
                                const SizedBox(width: 2),
                              ],
                              Flexible(
                                child: GestureDetector(
                                  onTap:
                                      m.group != null &&
                                          photos == null &&
                                          !selecting
                                      ? () => deliveryInfo(m)
                                      : null,
                                  behavior: HitTestBehavior.opaque,
                                  child: Text(
                                    photos != null
                                        ? _albumStatus(photos)
                                        : m.group == null &&
                                              m.canReceipt &&
                                              !read &&
                                              delivered
                                        ? '未读'
                                        : status,
                                    style: caption,
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 1,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (m.mine &&
                        m.delivery != Delivery.sent &&
                        (m.text != null || m.ephemeral))
                      _TransferAction(entry: m, controller: c, small: true),
                    AnimatedSwitcher(
                      duration: _duration(context, 150),
                      transitionBuilder: (child, a) =>
                          ScaleTransition(scale: a, child: child),
                      child: m.star
                          ? Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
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
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          textDirection: dir,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SendPart(
              child: Semantics(
                button: !historical,
                label: m.mine
                    ? '我的头像，打开设置'
                    : historical
                    ? '历史设备'
                    : m.group != null
                    ? '${c.authorOf(m)}，查看群聊信息'
                    : '对方头像，查看设备列表',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: m.mine
                      ? settings
                      : historical
                      ? null
                      : m.group != null
                      ? () => groupInfo(m.peerKey!)
                      : showDeviceList,
                  child: ProfileAvatar(
                    key: ValueKey('avatar-${m.id}'),
                    fallbackName: !m.mine && m.group != null
                        ? c.authorOf(m)
                        : null,
                    bytes: m.mine
                        ? c.avatar
                        : historical
                        ? null
                        : c.avatarOf(m),
                    diameter: diameter,
                  ),
                ),
              ),
            ),
            SizedBox(width: gap),
            Flexible(
              child: _SendPart(
                bubble: true,
                child: photos == null
                    ? messageBody(m, reserve, width)
                    : _album(photos, reserve, width),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _visibleMessageHost(Entry m, double reserve, Widget child) {
    if (_leaving.containsKey(m.id)) {
      return RemovalEffect(
        mine: m.mine,
        onFinished: () => finishRemoval(m.id),
        child: child,
      );
    }
    return m.unread && m.peerKey != null && m.peerKey == c.chatKey
        ? _VisibleMessage(home: this, entry: m, reserve: reserve, child: child)
        : child;
  }

  Widget _textBubble(Entry m, String text) {
    final label = Text(
      text,
      style: TextStyle(
        color: m.mine ? context.contrasting : context.ink,
        fontSize: 15,
        height: 1.55,
      ),
    );
    return AnimatedContainer(
      duration: _duration(context, 160),
      curve: Curves.easeOutCubic,
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
      decoration: BoxDecoration(
        color: m.mine
            ? context.ink
            : (_leaving[m.id]?.selected ?? _selected.contains(m.id))
            ? (context.dark ? gray(54) : Colors.white)
            : context.surface,
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(m.mine ? 14 : 4),
          topRight: Radius.circular(m.mine ? 4 : 14),
          bottomLeft: const Radius.circular(14),
          bottomRight: const Radius.circular(14),
        ),
      ),
      child: m.ephemeral || selecting || _leaving.containsKey(m.id)
          ? SelectionContainer.disabled(child: label)
          : _MessageText(key: ObjectKey(m), home: this, entry: m, child: label),
    );
  }

  Widget _content(Entry m) {
    if (m.ephemeral) return burnCover(m);
    if (m.text != null) return _textBubble(m, m.text!);
    if ((m.picture || m.video) && m.path != null) {
      return _mediaBubble(m);
    }
    return _file(m);
  }

  Widget _mediaBubble(Entry m) {
    final narrow = context.compact;
    return Semantics(
      label: m.video ? '播放视频' : '查看图片',
      button: true,
      child: GestureDetector(
        key: ValueKey('media-bubble-${m.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => view(m),
        child: Container(
          constraints: BoxConstraints(
            maxWidth: narrow ? 252 : 332,
            maxHeight: narrow ? 276 : 334,
          ),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: context.surface,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Stack(
            children: [
              _MediaPreview(
                key: ValueKey(m.path),
                path: m.path!,
                video: m.video,
                bubble: true,
              ),
              if (m.mine && m.delivery != Delivery.sent)
                Positioned(
                  top: 7,
                  right: 7,
                  child: _TransferAction(
                    entry: m,
                    controller: c,
                    overlay: true,
                  ),
                ),
              if (m.delivery == Delivery.sending)
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: _Meter(bytes: m.transferred, total: m.size),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _file(Entry m) {
    final name = m.fileName!;
    final compact = context.compact;
    final radius = BorderRadius.circular(13);
    return Material(
      key: ValueKey('file-bubble-${m.id}'),
      color: context.dark ? gray(35) : Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: gray(context.dark ? 57 : 223)),
      ),
      child: InkWell(
        onTap: () => view(m),
        child: Container(
          width: compact ? 250 : 280,
          padding: EdgeInsets.fromLTRB(compact ? 10 : 13, 11, 9, 11),
          child: Row(
            children: [
              _FileSymbol(name: name, side: compact ? 35 : 40),
              SizedBox(width: compact ? 9 : 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Tooltip(
                      message: name,
                      child: Text(
                        name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          height: 1.35,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      formatSize(m.size),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.25,
                        color: context.muted,
                      ),
                    ),
                    if (m.delivery == Delivery.sending)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: _Meter(bytes: m.transferred, total: m.size),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              if (m.mine && m.delivery != Delivery.sent)
                _TransferAction(entry: m, controller: c)
              else
                IconButton(
                  tooltip: '另存为',
                  onPressed: () => save(m),
                  icon: Icon(
                    Icons.download_rounded,
                    size: 19,
                    color: context.muted,
                  ),
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(34),
                    maximumSize: const Size.square(34),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: EdgeInsets.zero,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> save(Entry m) async {
    if (m.ephemeral || !c.messages.contains(m)) return;
    try {
      if (await PlatformBridge.saveFile(c.systemLog, m.path!, m.fileName!)) {
        notice('文件已保存');
      }
    } on PlatformException catch (e) {
      if (e.code == 'busy') return;
      problem('保存失败，请检查文件和保存位置');
    } catch (_) {
      problem('系统无法打开保存窗口');
    }
  }

  bool _safeToOpen(Entry m) {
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
    return allowed.contains(extension);
  }

  Future<void> view(Entry m, {bool edit = false}) async {
    if (m.ephemeral) {
      await reveal(m);
      return;
    }
    if (!c.messages.contains(m)) return;
    if (m.unread && c.foreground) await c.markVisible(m);
    if (!mounted || !c.messages.contains(m)) return;
    if (m.text != null) {
      await showDialog<void>(
        context: context,
        builder: (ctx) {
          _viewRoutes[m] = ModalRoute.of(ctx)!;
          return AlertDialog(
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
          );
        },
      );
      _viewRoutes.remove(m);
      return;
    }
    if (!await File(m.path!).exists()) {
      notice('文件已被移走或删除');
      return;
    }
    if (!mounted || !c.messages.contains(m)) return;
    if (m.picture || m.video) {
      if (_windows && await openMediaWindow(m, edit: edit)) return;
      if (!mounted || !c.messages.contains(m)) return;
      final enlarged = m.picture
          ? ResizeImage(
              _ChatPhoto(m.path!),
              policy: ResizeImagePolicy.fit,
              width: 3000,
              height: 3000,
            )
          : null;
      await showDialog<void>(
        context: context,
        builder: (ctx) {
          _viewRoutes[m] = ModalRoute.of(ctx)!;
          return Dialog.fullscreen(
            child: SafeArea(
              child: Column(
                children: [
                  Row(
                    children: [
                      const CloseButton(),
                      Expanded(
                        child: Text(
                          m.fileName!,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        tooltip: '另存为',
                        onPressed: () => save(m),
                        icon: const Icon(Icons.download_rounded),
                      ),
                    ],
                  ),
                  Expanded(
                    child: m.video
                        ? ColoredBox(
                            color: Colors.black,
                            child: Center(
                              child: _InlineVideo(
                                key: ObjectKey(m),
                                entry: m,
                                path: m.path!,
                                expanded: true,
                              ),
                            ),
                          )
                        : InteractiveViewer(
                            minScale: .5,
                            maxScale: 5,
                            child: Center(
                              child: Image(
                                image: enlarged!,
                                errorBuilder: (_, _, _) =>
                                    const Text('无法预览这张图片'),
                              ),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      );
      _viewRoutes.remove(m);
      if (enlarged != null) await enlarged.evict();
      return;
    }
    if (!_safeToOpen(m)) {
      if (await confirm('另存文件？', '该文件类型不支持直接打开。请确认文件来源后另存。', '另存为')) {
        await save(m);
      }
      return;
    }
    try {
      if (!await PlatformBridge.accepted('openFile', {'path': m.path!})) {
        notice('没有可用的打开方式，请另存为');
      }
    } on PlatformException catch (error) {
      if (!mounted || error.code == 'busy') return;
      c.systemLog.failure(
        LogEvent.open,
        error,
        native: error.details is int ? error.details as int : null,
      );
      problem('无法打开文件，请尝试另存为');
    }
  }

  Widget collection() {
    final clipboard = page == 2;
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
        2 => m.video,
        3 => m.fileName != null && !m.picture && !m.video,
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
                  for (int i = 0; i < 4; i++)
                    ChoiceChip(
                      showCheckmark: false,
                      selectedColor: context.ink,
                      selected: filter == i,
                      label: Text(
                        ['全部', '图片', '视频', '其他'][i],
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
                    final item = GestureDetector(
                      onSecondaryTapUp: clipboard
                          ? null
                          : (d) => actions(m, d.globalPosition),
                      child: ListTile(
                        key: ValueKey('collection-${m.id}'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 6,
                        ),
                        leading: clipboard && context.compact
                            ? null
                            : (m.picture || m.video) && m.path != null
                            ? Container(
                                width: 44,
                                height: 44,
                                clipBehavior: Clip.antiAlias,
                                decoration: BoxDecoration(
                                  color: ctx.surface,
                                  borderRadius: BorderRadius.circular(7),
                                ),
                                child: _MediaPreview(
                                  key: ValueKey(m.path),
                                  path: m.path!,
                                  video: m.video,
                                ),
                              )
                            : m.fileName != null
                            ? _FileSymbol(name: m.fileName!, side: 40)
                            : const Icon(Icons.content_paste, size: 26),
                        title: Text(
                          m.preview,
                          maxLines: clipboard ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${fullTimestamp(m.date)} · ${m.status}${m.fileName == null ? '' : ' · ${formatSize(m.size)}'}',
                          maxLines: ctx.compact ? 3 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: ctx.muted, fontSize: 12),
                        ),
                        onTap: clipboard ? () => copy(m.text!) : () => view(m),
                        onLongPress: clipboard ? null : () => actions(m),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (clipboard || !context.compact || m.star)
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
                            if (!clipboard || !context.compact)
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
                            if (clipboard)
                              IconButton(
                                tooltip: '删除',
                                onPressed: () => _deleteMenu(m),
                                icon: const Icon(Icons.delete_outline_rounded),
                              )
                            else
                              IconButton(
                                tooltip: '更多',
                                onPressed: () => actions(m),
                                icon: const Icon(Icons.more_horiz),
                              ),
                          ],
                        ),
                      ),
                    );
                    if (!clipboard) return dragSource(m, item);
                    final clearing = _clearing.contains(m.id);
                    return IgnorePointer(
                      key: ValueKey('clipboard-row-${m.id}'),
                      ignoring: clearing,
                      child: TweenAnimationBuilder<double>(
                        duration: _duration(ctx, 205),
                        curve: Curves.easeInCubic,
                        tween: Tween(begin: 0, end: clearing ? 1 : 0),
                        child: item,
                        builder: (_, t, child) => Transform.translate(
                          offset: Offset(12 * t, 0),
                          child: Opacity(opacity: 1 - t, child: child),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget composer({bool tiny = false}) {
    final narrow = context.compact;
    final ime = MediaQuery.viewInsetsOf(context).bottom;
    final available = MediaQuery.sizeOf(context).height - ime;
    final short = available < 410;
    final small = available < 530;
    final parent = c.referenced(c.replyTo);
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
        enabled: !c.switching && !c.clearing,
        minLines: narrow || small ? 1 : 2,
        maxLines: short
            ? 1
            : small
            ? 2
            : narrow
            ? 4
            : 5,
        enableIMEPersonalizedLearning: !c.burnMode,
        enableSuggestions: !c.burnMode,
        autocorrect: !c.burnMode,
        textInputAction: TextInputAction.newline,
        keyboardType: TextInputType.multiline,
        onTapOutside: c.desktop ? null : (_) => inputFocus.unfocus(),
        style: const TextStyle(fontSize: 15, height: 1.45),
        decoration: InputDecoration(
          isCollapsed: true,
          contentPadding: EdgeInsets.zero,
          border: InputBorder.none,
          focusedBorder: InputBorder.none,
          enabledBorder: InputBorder.none,
          disabledBorder: InputBorder.none,
          hintText: c.burnMode
              ? '阅后即焚'
              : c.currentGroup != null
              ? '发送群消息'
              : narrow
              ? '输入消息'
              : '输入消息，或将文件拖到这里',
          hintStyle: TextStyle(
            color: context.muted,
            fontSize: c.burnMode && narrow ? 13 : 15,
          ),
        ),
      ),
    );
    final bar = LayoutBuilder(
      builder: (ctx, bounds) {
        final compact = bounds.maxWidth < 330;
        final btnSize = compact ? 38.0 : 43.0;
        Widget tool(String title, IconData icon, VoidCallback? tap) =>
            IconButton(
              tooltip: title,
              onPressed: tap,
              icon: Icon(icon, size: 21),
              constraints: BoxConstraints.tightFor(width: btnSize, height: 40),
              style: _canMergePhotos
                  ? IconButton.styleFrom(
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    )
                  : null,
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.standard,
            );
        return Row(
          children: [
            tool(
              '添加图片或视频',
              c.burnMode ? Icons.perm_media_outlined : Icons.image_outlined,
              choosing || _submitting ? null : () => pick(true),
            ),
            if (!c.burnMode)
              tool(
                '添加文件',
                Icons.folder_outlined,
                choosing || _submitting ? null : () => pick(false),
              ),
            if (tiny && parent != null)
              tool('取消回复', Icons.reply_rounded, () => c.chooseReply(null))
            else if (bounds.maxWidth >= (_canMergePhotos ? 285 : 246))
              tool('粘贴文字', Icons.content_paste_rounded, () async {
                final text = await Clipboard.getData(Clipboard.kTextPlain);
                if (!mounted) return;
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
              }),
            if (c.currentGroup == null)
              burnSwitch(narrow || bounds.maxWidth < 460),
            if (_canMergePhotos) ...[
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: _mergeButton(bounds.maxWidth),
                  ),
                ),
              ),
              const SizedBox(width: 5),
            ] else
              const Spacer(),
            SizedBox(
              width: compact ? 76 : 92,
              child: FilledButton(
                key: const ValueKey('send-message'),
                style: FilledButton.styleFrom(
                  backgroundColor: ctx.ink,
                  foregroundColor: ctx.contrasting,
                  padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 15),
                  minimumSize: Size(compact ? 64 : 82, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(11),
                  ),
                ),
                onPressed: c.clearing || c.switching || _submitting
                    ? null
                    : submit,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (bounds.maxWidth >= 276) ...[
                        Icon(
                          Icons.send_rounded,
                          color: ctx.contrasting,
                          size: 16,
                        ),
                        const SizedBox(width: 6),
                      ],
                      Text(
                        '发送',
                        style: TextStyle(
                          color: ctx.contrasting,
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
    return AnimatedContainer(
      key: const ValueKey('composer-panel'),
      duration: _duration(context, 155),
      padding: EdgeInsets.fromLTRB(8, short ? 6 : 10, 8, 5),
      margin: EdgeInsets.fromLTRB(
        narrow ? 12 : 26,
        5,
        narrow ? 12 : 26,
        narrow ? 6 : 19,
      ),
      decoration: BoxDecoration(
        color: gray(context.dark ? 31 : 255),
        border: Border.all(
          color: gray(
            c.burnMode ? (context.dark ? 104 : 166) : (context.dark ? 68 : 219),
          ),
        ),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (parent != null && !tiny) quoted(parent, composing: true),
          Padding(
            padding: EdgeInsets.fromLTRB(
              7,
              2,
              7,
              short
                  ? 1
                  : narrow
                  ? 5
                  : 11,
            ),
            child: field,
          ),
          bar,
        ],
      ),
    );
  }
}
