part of 'app.dart';

/// Export always invokes a system document picker. No address, account or
/// upload endpoint is needed, and the temporary file is never a chat draft.
Future<void> showSystemLog(
  BuildContext context,
  SystemLog log, {
  bool exportNow = false,
}) async {
  if (!context.mounted || log.exporting || PlatformBridge.dialogActive) return;
  FocusManager.instance.primaryFocus?.unfocus();
  await showDialog<void>(
    context: context,
    builder: (_) => _LogDialog(log: log, exportNow: exportNow),
  );
}

class _LogHelp extends StatelessWidget {
  const _LogHelp({required this.log});
  final SystemLog log;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    key: const ValueKey('issue-export-log'),
    onPressed: () => showSystemLog(context, log, exportNow: true),
    icon: const Icon(Icons.file_download_outlined, size: 18),
    label: const Text('导出日志（ZIP）'),
  );
}

class _LogDialog extends StatefulWidget {
  const _LogDialog({required this.log, required this.exportNow});
  final SystemLog log;
  final bool exportNow;

  @override
  State<_LogDialog> createState() => _LogDialogState();
}

class _LogDialogState extends State<_LogDialog> {
  static const _previewLimit = 30;
  List<LogEntry>? _entries;
  int _total = 0;
  String? _status;
  bool _busy = false;
  SystemLog get log => widget.log;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await PlatformBridge.logFirewallStatus(log);
      if (!mounted) return;
      await _refresh();
      if (mounted && widget.exportNow) await _export();
    });
  }

  Future<void> _refresh() async {
    final rows = await log.snapshot();
    if (!mounted) return;
    setState(() {
      _entries = rows.reversed.take(_previewLimit).toList();
      _total = rows.length;
      _busy = false;
    });
  }

  Future<void> _export() async {
    if (_busy || log.exporting || _total == 0) return;
    setState(() {
      _busy = true;
      _status = '正在导出日志压缩包…';
    });
    try {
      final saved = await log.export((file, name) async {
        if (!mounted) return false;
        return PlatformBridge.saveFile(log, file.path, name, report: true);
      });
      _status = saved ? '已保存日志压缩包。如需反馈，请自行发送 ZIP 文件。' : '已取消导出';
    } catch (_) {
      _status = '导出失败，请检查可用空间或更换保存位置。';
    } finally {
      if (mounted) await _refresh();
    }
  }

  Future<void> _clear() async {
    if (_busy) return;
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
      await log.clear();
      _status = '已清空系统日志';
    } catch (_) {
      _status = '暂时无法清空，请稍后重试。';
    } finally {
      if (mounted) await _refresh();
    }
  }

  Widget _record(LogEntry entry) {
    final attention = entry.level != LogLevel.info;
    final (label, icon) = switch (entry.level) {
      LogLevel.info => ('信息', Icons.info_outline_rounded),
      LogLevel.warning => ('提醒', Icons.warning_amber_rounded),
      LogLevel.error => ('异常', Icons.error_outline_rounded),
    };
    final details = [
      fullTimestamp(entry.time),
      if (entry.tray) '托盘',
      if (entry.native case final n?) '系统码 $n',
      if (entry.elapsedMs case final n?) '$n ms',
      if (entry.count case final n?) '$n 项',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              icon,
              semanticLabel: label,
              size: 17,
              color: attention ? context.ink : context.muted,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${entry.event.title} · ${entry.code.title}',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: attention ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  details,
                  style: TextStyle(fontSize: 12, color: context.muted),
                ),
                if (entry.event == LogEvent.firewall && attention)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      switch (entry.code) {
                        LogCode.firewallOff => '建议开启防火墙，仅在可信的专用网络放行同频。',
                        LogCode.blockRule || LogCode.noAppRule =>
                          '连接失败时，请在防火墙中核对当前 airsub.exe 的专用网络权限。',
                        LogCode.inboundLocked => '请检查当前网络的入站限制，或联系网络管理员。',
                        _ => '可在 Windows 安全中心检查同频的网络权限。',
                      },
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: context.muted,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _entries;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        key: const ValueKey('system-log-dialog'),
        constraints: const BoxConstraints(maxWidth: 480),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
        titlePadding: const EdgeInsets.fromLTRB(22, 16, 10, 8),
        title: Row(
          children: [
            const Expanded(
              child: Text(
                '系统日志',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
              ),
            ),
            IconButton(
              tooltip: '关闭',
              onPressed: _busy ? null : () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
        contentPadding: const EdgeInsets.fromLTRB(22, 4, 22, 0),
        content: SizedBox(
          width: 418,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  log.volatile
                      ? '当前只能读取本次运行的日志，最多 ${SystemLog.memoryLimit} 条。'
                      : '本机保留最近 ${SystemLog.days} 天的日志（按 UTC 划分），每天最多 ${log.dailyBytes ~/ 1024} KiB。',
                  style: const TextStyle(fontSize: 14, height: 1.5),
                ),
                const SizedBox(height: 5),
                Text(
                  '不记录聊天内容、文件名、设备地址或配对码。导出的 ZIP 包含中文报告、全部保留的 .log 记录和清单，未加密，不会自动上传。',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: context.muted,
                  ),
                ),
                const SizedBox(height: 12),
                const Divider(height: 1),
                if (rows == null)
                  const Padding(
                    padding: EdgeInsets.all(22),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (rows.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 22),
                    child: Text(
                      '暂无运行记录',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.muted),
                    ),
                  )
                else ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      _total > rows.length
                          ? '共 $_total 条，预览最近 ${rows.length} 条 · 本地时间'
                          : '共 $_total 条 · 本地时间',
                      style: TextStyle(fontSize: 12, color: context.muted),
                    ),
                  ),
                  for (final entry in rows) _record(entry),
                ],
              ],
            ),
          ),
        ),
        actionsPadding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
        actions: [
          SizedBox(
            width: 418,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_status != null)
                  Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 0, 10),
                      child: Text(
                        _status!,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  ),
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    TextButton(
                      key: const ValueKey('log-clear'),
                      onPressed: _busy || rows == null || rows.isEmpty
                          ? null
                          : _clear,
                      child: const Text('清空'),
                    ),
                    FilledButton.icon(
                      key: const ValueKey('log-export'),
                      onPressed: _busy || rows == null || rows.isEmpty
                          ? null
                          : _export,
                      icon: const Icon(Icons.file_download_outlined, size: 18),
                      label: const Text('导出 ZIP'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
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
          onPressed: () {
            if (mounted) {
              unawaited(showSystemLog(context, c.systemLog, exportNow: true));
            }
          },
        ),
      ),
    );
  }
}
