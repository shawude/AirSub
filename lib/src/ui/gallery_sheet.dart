part of 'app.dart';

typedef _Recipient = ({String key, String name, Widget avatar});

List<_Recipient> _recipients(_Home home) {
  final c = home.c;
  final targets = <_Recipient>[
    for (final device in c.link.pairedDevices)
      (
        key: device.key,
        name: device.name,
        avatar: ProfileAvatar(
          bytes: device.avatar,
          diameter: 46,
          fallbackName: device.name,
        ),
      ),
    for (final room in c.groups)
      (
        key: room.key,
        name: room.name,
        avatar: SizedBox.square(
          dimension: 46,
          child: FittedBox(
            child: _GroupIcon(room: room, controller: c),
          ),
        ),
      ),
  ];
  final here = targets.indexWhere((t) => t.key == c.chatKey);
  if (here > 0) targets.insert(0, targets.removeAt(here));
  return targets;
}

Future<String?> _pickRecipient(BuildContext context, _Home home) {
  final targets = _recipients(home);
  return showModalBottomSheet<String>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .72,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 10, 4),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '转发到',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                ],
              ),
            ),
            if (targets.isEmpty)
              const Padding(
                padding: EdgeInsets.all(22),
                child: Text('暂无可转发的会话'),
              ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: targets.length,
                itemBuilder: (ctx, i) {
                  final target = targets[i];
                  return ListTile(
                    key: ValueKey('recipient-${target.key}'),
                    leading: target.avatar,
                    title: Text(
                      target.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: target.key == home.c.chatKey
                        ? const Text('当前会话')
                        : null,
                    onTap: () => Navigator.pop(ctx, target.key),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 18),
              child: Text(
                '选择后放入输入框，确认后发送',
                style: TextStyle(color: context.muted, fontSize: 13),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<_GalleryChoice?> _mediaSheet(
  BuildContext context,
  _Home home,
  Entry entry,
) {
  return showModalBottomSheet<_GalleryChoice>(
    context: context,
    backgroundColor: Colors.transparent,
    showDragHandle: false,
    useSafeArea: true,
    isScrollControlled: true,
    barrierColor: Colors.black54,
    builder: (ctx) => _GallerySheet(
      entry: entry,
      recipients: _recipients(home),
      ios: home.c.ios,
    ),
  );
}

class _GallerySheet extends StatelessWidget {
  const _GallerySheet({
    required this.entry,
    required this.recipients,
    required this.ios,
  });
  final Entry entry;
  final List<_Recipient> recipients;
  final bool ios;

  @override
  Widget build(BuildContext context) {
    final dark = context.dark;
    final background = dark ? gray(33) : gray(246);
    final tile = dark ? gray(43) : Colors.white;
    final accent = dark ? const Color(0xff25cf7a) : const Color(0xff098754);
    final label = TextStyle(
      fontSize: 11,
      height: 1.25,
      color: dark ? gray(205) : gray(73),
    );
    final scale = MediaQuery.textScalerOf(context).scale(11) / 11;
    final column =
        math.max(
          66.0,
          math.min(84.0, MediaQuery.sizeOf(context).width / 5.48),
        ) *
        scale.clamp(1.0, 1.35);
    void choose(_GalleryAction action, [String? target]) {
      final _GalleryChoice result = (action: action, target: target);
      Navigator.pop(context, result);
    }

    Widget item(
      Key key,
      Widget icon,
      String caption,
      VoidCallback tap, {
      bool avatar = false,
    }) => SizedBox(
      width: column,
      child: InkWell(
        key: key,
        onTap: tap,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          children: [
            SizedBox(
              height: avatar ? 46 : 50,
              child: Center(child: icon),
            ),
            const SizedBox(height: 7),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Text(
                caption,
                textAlign: TextAlign.center,
                maxLines: avatar ? 1 : 2,
                overflow: TextOverflow.ellipsis,
                style: label,
              ),
            ),
          ],
        ),
      ),
    );
    Widget action(
      _GalleryAction kind,
      String title,
      IconData glyph, {
      Color? tint,
    }) => item(
      ValueKey('menu-${kind.name}'),
      Container(
        width: 50,
        height: 50,
        decoration: BoxDecoration(
          color: tile,
          borderRadius: BorderRadius.circular(ios ? 15 : 13),
        ),
        child: Icon(glyph, color: tint ?? context.ink, size: 24),
      ),
      title,
      () => choose(kind),
    );
    Widget lane(List<Widget> items, {bool contacts = false}) => SizedBox(
      height: (contacts ? 58 : 64) + (contacts ? 14 : 28) * scale,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 7),
        children: items,
      ),
    );
    return Material(
      key: const ValueKey('gallery-menu'),
      color: background,
      borderRadius: BorderRadius.vertical(top: Radius.circular(ios ? 20 : 15)),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (recipients.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(17, 19, 16, 10),
                        child: Text(
                          '转发给',
                          style: TextStyle(
                            color: context.ink,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      lane([
                        for (final target in recipients)
                          item(
                            ValueKey('quick-forward-${target.key}'),
                            target.avatar,
                            target.name,
                            () => choose(_GalleryAction.forward, target.key),
                            avatar: true,
                          ),
                      ], contacts: true),
                      Divider(
                        indent: 16,
                        endIndent: 16,
                        color: context.line,
                        height: 24,
                        thickness: .6,
                      ),
                    ] else
                      const SizedBox(height: 20),
                    lane([
                      if (recipients.isNotEmpty)
                        action(
                          _GalleryAction.forward,
                          '转发',
                          Icons.send_rounded,
                          tint: accent,
                        ),
                      action(
                        _GalleryAction.favorite,
                        entry.star ? '取消收藏' : '收藏',
                        entry.star
                            ? Icons.star_rounded
                            : Icons.star_outline_rounded,
                        tint: const Color(0xffefb23d),
                      ),
                      if (entry.picture)
                        action(
                          _GalleryAction.qr,
                          '识别二维码',
                          Icons.qr_code_scanner_rounded,
                          tint: const Color(0xff5799ea),
                        ),
                      action(
                        _GalleryAction.share,
                        '更多\n打开方式',
                        ios
                            ? Icons.ios_share_rounded
                            : Icons.open_in_new_rounded,
                      ),
                      action(
                        _GalleryAction.reply,
                        '引用',
                        Icons.format_quote_rounded,
                      ),
                    ]),
                    lane([
                      action(
                        _GalleryAction.save,
                        entry.video ? '保存视频' : '保存图片',
                        Icons.save_alt_rounded,
                      ),
                      if (entry.picture)
                        action(_GalleryAction.edit, '编辑', Icons.edit_outlined),
                      action(
                        _GalleryAction.locate,
                        '定位到\n聊天位置',
                        Icons.chat_bubble_outline_rounded,
                      ),
                      action(
                        _GalleryAction.grid,
                        '全部图片\n与视频',
                        Icons.grid_view_rounded,
                      ),
                      action(
                        _GalleryAction.export,
                        '另存为',
                        Icons.folder_open_rounded,
                      ),
                      action(
                        _GalleryAction.info,
                        '文件信息',
                        Icons.info_outline_rounded,
                      ),
                    ]),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
            ),
            ColoredBox(
              color: dark ? gray(25) : gray(232),
              child: const SizedBox(height: 6, width: double.infinity),
            ),
            InkWell(
              onTap: () => Navigator.pop(context),
              child: SizedBox(
                height: math.max(52.0, 38 * scale),
                width: double.infinity,
                child: Center(
                  child: Text(
                    '取消',
                    style: TextStyle(
                      fontSize: 16,
                      color: ios ? const Color(0xff3589ed) : context.ink,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
