part of 'app.dart';

class _ChatMediaGrid extends StatelessWidget {
  const _ChatMediaGrid({
    required this.items,
    required this.current,
    required this.home,
  });
  final List<_GalleryItem> items;
  final _GalleryItem current;
  final _Home home;

  @override
  Widget build(BuildContext context) {
    final byMonth = <(int, int), List<_GalleryItem>>{};
    for (final item in items.reversed) {
      final entry = item.owner as Entry;
      final date = entry.date.toLocal();
      (byMonth[(date.year, date.month)] ??= []).add(item);
    }
    return Scaffold(
      key: const ValueKey('chat-media-grid'),
      appBar: AppBar(
        leading: const BackButton(),
        title: const Text(
          '图片与视频',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        centerTitle: home.c.ios,
        backgroundColor: context.paper,
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              '${items.length} 项',
              style: TextStyle(color: context.muted, fontSize: 13),
            ),
          ),
        ],
      ),
      backgroundColor: context.paper,
      body: SafeArea(
        top: false,
        child: CustomScrollView(
          slivers: [
            for (final group in byMonth.entries) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 15, 14, 10),
                  child: Text(
                    '${group.key.$1}年${group.key.$2}月',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                      color: context.ink,
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: (MediaQuery.sizeOf(context).width / 100)
                        .round()
                        .clamp(3, 10),
                    mainAxisSpacing: 3,
                    crossAxisSpacing: 3,
                  ),
                  itemCount: group.value.length,
                  itemBuilder: (context, index) {
                    final item = group.value[index];
                    final entry = item.owner as Entry;
                    return Semantics(
                      button: true,
                      label: item.name,
                      selected: item == current,
                      child: GestureDetector(
                        key: ValueKey('media-grid-${entry.id}'),
                        onTap: () {
                          if (home._available(entry)) {
                            Navigator.pop(context, item);
                          }
                        },
                        child: Container(
                          color: context.surface,
                          foregroundDecoration: item == current
                              ? BoxDecoration(
                                  border: Border.all(
                                    color: const Color(0xff13b970),
                                    width: 3,
                                  ),
                                )
                              : null,
                          child: _MediaPreview(
                            path: item.path,
                            video: item.video,
                            album: true,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
            const SliverToBoxAdapter(child: SizedBox(height: 20)),
          ],
        ),
      ),
    );
  }
}
