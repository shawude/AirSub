part of 'app.dart';

extension _BackgroundPrompt on _Home {
  Future<void> _askForBackground() async {
    if (!mounted ||
        c.desktop ||
        c.loopback ||
        c.askedForBackground ||
        !Platform.isAndroid) {
      return;
    }
    final enable = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('first-background-choice'),
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        title: const Text(
          '在后台保持连接？',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
        ),
        content: SingleChildScrollView(
          child: SizedBox(
            width: 330,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '配对后，离开同频也能接收消息和文件。',
                  style: TextStyle(fontSize: 15, height: 1.65),
                ),
                const SizedBox(height: 14),
                Text(
                  '开启后会常驻一条静音通知，可能增加耗电。你可以在通知栏或设置里关闭。',
                  style: TextStyle(fontSize: 13, height: 1.6, color: ctx.muted),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('暂不开启'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('开启常驻'),
          ),
        ],
      ),
    );
    if (mounted) {
      await c.chooseBackground(enable == true, requestPermission: false);
    }
  }
}
