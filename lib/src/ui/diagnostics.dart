part of 'app.dart';

Future<String> _exportSystemLog(BuildContext context, SystemLog log) async {
  if (log.exporting || PlatformBridge.dialogActive) return '请先完成当前文件操作';
  FocusManager.instance.primaryFocus?.unfocus();
  try {
    await PlatformBridge.logFirewallStatus(log);
    if (!context.mounted) return '已取消导出';
    var outcome = '暂无运行记录';
    final saved = await log.export((file, name) async {
      outcome = '已取消导出';
      if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
        return false;
      }
      return PlatformBridge.saveFile(log, file.path, name, report: true);
    });
    return saved ? '已保存日志压缩包' : outcome;
  } catch (_) {
    return '导出失败，请检查可用空间或更换保存位置。';
  }
}

/// Show feedback at the point of export, including inside settings and alerts
/// where a Scaffold snack bar would appear behind the dialog.
class LogExportButton extends StatefulWidget {
  const LogExportButton({super.key, required this.log})
    : _settings = false,
      enabled = true;

  const LogExportButton.settings({
    super.key,
    required this.log,
    required this.enabled,
  }) : _settings = true;

  final SystemLog log;
  final bool _settings, enabled;

  @override
  State<LogExportButton> createState() => _LogExportButtonState();
}

class _LogExportButtonState extends State<LogExportButton> {
  String? _status;
  bool _busy = false;

  Future<void> _export() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = '正在导出日志…';
    });
    final result = await _exportSystemLog(context, widget.log);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = result;
    });
  }

  Future<void> _clear() async {
    if (_busy || widget.log.exporting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空系统日志？'),
        content: const Text('仅删除本机的运行记录。已导出的文件和聊天记录会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('confirm-log-clear'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _status = '正在清空日志…';
    });
    try {
      await widget.log.clear();
      _status = '已清空系统日志';
    } catch (_) {
      _status = '暂时无法清空，请稍后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled && !_busy;
    final status = Semantics(
      liveRegion: true,
      child: Text(
        _status ?? 'ZIP 未加密，不会自动上传',
        style: TextStyle(fontSize: 12.5, color: context.muted),
      ),
    );
    if (widget._settings) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            key: const ValueKey('settings-system-log'),
            contentPadding: EdgeInsets.zero,
            title: const Text('导出系统日志', style: TextStyle(fontSize: 14.5)),
            subtitle: status,
            trailing: const Icon(Icons.file_download_outlined, size: 20),
            onTap: enabled ? _export : null,
          ),
          TextButton(
            key: const ValueKey('log-clear'),
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            onPressed: enabled ? _clear : null,
            child: const Text('清空系统日志'),
          ),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton.icon(
          key: const ValueKey('issue-export-log'),
          onPressed: enabled ? _export : null,
          icon: const Icon(Icons.file_download_outlined, size: 18),
          label: const Text('导出日志（ZIP）'),
        ),
        if (_status != null) status,
      ],
    );
  }
}

extension _Problems on _Home {
  void _problemNotice(LogEntry entry) {
    if (!mounted || _parked) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        problem('${entry.event.title}${entry.code.title}');
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void problem(String detail) {
    if (!mounted || _parked) return;
    final host = ScaffoldMessenger.of(context);
    host.clearSnackBars();
    host.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        width: context.compact ? null : 444,
        duration: const Duration(seconds: 8),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(detail),
            const SizedBox(height: 3),
            const Text('可将日志发给开发者', style: TextStyle(fontSize: 12)),
          ],
        ),
        action: SnackBarAction(
          label: '导出日志',
          onPressed: () async {
            if (!mounted) return;
            notice(await _exportSystemLog(context, c.systemLog));
          },
        ),
      ),
    );
  }
}
