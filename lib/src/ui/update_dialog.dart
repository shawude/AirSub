part of 'app.dart';

enum _InstallPhase { idle, downloading, installing, ignoring }

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.updates, required this.release});

  final _UpdateCoordinator updates;
  final AppRelease release;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  _UpdateCoordinator get updates => widget.updates;
  AppRelease get release => widget.release;
  _InstallPhase _phase = _InstallPhase.idle;
  int _received = 0;
  bool _cancelled = false, _manualFallback = false;
  String? _error;
  bool get _downloading => _phase == _InstallPhase.downloading;
  bool get _working => _phase != _InstallPhase.idle;
  bool get _browser =>
      updates.c.ios || release.asset == null || _manualFallback;

  @override
  void dispose() {
    if (_downloading) updates.client.cancel();
    super.dispose();
  }

  Future<void> _ignore() async {
    if (_working) return;
    setState(() => _phase = _InstallPhase.ignoring);
    try {
      await updates._checked(ignore: release.version);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _phase = _InstallPhase.idle;
          _error = '未能保存忽略设置，请重试。';
        });
      }
    }
  }

  void _cancel() {
    _cancelled = true;
    updates.client.cancel();
  }

  Future<void> _install() async {
    if (_working) return;
    setState(() {
      _error = null;
      _cancelled = false;
      _received = 0;
      _phase = _InstallPhase.installing;
    });
    try {
      if (!_browser && updates.c.desktop) {
        _manualFallback = !await PlatformBridge.accepted('canInstallUpdate');
        if (!mounted) return;
      }
      if (_browser) {
        if (!await PlatformBridge.accepted('openUpdateUrl', {
          'url': release.page.toString(),
        })) {
          throw PlatformException(code: 'open');
        }
      } else {
        final reason = updates.installBlock;
        if (reason != null) throw _UpdatePaused(reason);
        setState(() => _phase = _InstallPhase.downloading);
        final file = await updates.client.download(
          release,
          onProgress: (received, total) {
            if (mounted && !_cancelled) setState(() => _received = received);
          },
        );
        if (!mounted || _cancelled || updates._disposed) return;
        final blocked = updates.installBlock;
        if (blocked != null) throw _UpdatePaused(blocked);
        setState(() => _phase = _InstallPhase.installing);
        await updates.c.savePrefs();
        if (!mounted || updates._disposed) return;
        final accepted = await PlatformBridge.accepted('installUpdate', {
          'path': file.path,
          'sha256': file.sha256,
        });
        if (!accepted) throw PlatformException(code: 'update-failed');
      }
      if (mounted) Navigator.pop(context);
    } on ReleaseException catch (e) {
      if (!_cancelled) _error = e.message;
    } on _UpdatePaused catch (e) {
      _error = e.reason;
    } on PlatformException catch (e) {
      _error = switch (e.code) {
        'open' => '无法打开 GitHub 发布页，请检查浏览器。',
        'busy' => '当前操作尚未完成，请稍后重试。',
        'update_signature' => '安装包签名与当前应用不一致，已停止更新。请保留原应用。',
        'update_version' => '安装包的构建号没有提高，已停止更新。',
        'update-invalid' || 'update_invalid' => '更新包校验未通过，已停止安装。',
        'update_permission' => '未允许安装应用。再次点「立即更新」可重新授权。',
        'update-manual' ||
        'update_unavailable' => '无法在此设备直接安装，请前往 GitHub 发布页手动更新。',
        _ => '更新失败，当前版本已保留。',
      };
      if (e.code == 'update-manual' || e.code == 'update_unavailable') {
        _manualFallback = true;
      }
    } catch (_) {
      _error = '无法完成更新，请稍后重试。';
    } finally {
      if (mounted) setState(() => _phase = _InstallPhase.idle);
    }
  }

  String get _hint {
    if (updates.c.ios) return '前往 GitHub 下载 IPA，未签名的安装包需自行签名。';
    if (_browser) return '此版本需前往 GitHub 发布页手动更新。';
    if (updates.c.desktop) return '下载并校验通过后，同频将自动重启。';
    return '下载并校验通过后，请在系统安装界面确认。';
  }

  @override
  Widget build(BuildContext context) {
    final size = release.asset?.size ?? 0;
    final notes = release.notes.trim();
    final muted = TextStyle(color: context.muted, fontSize: 13, height: 1.55);
    final heading = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('发现新版本', style: muted.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text(
          'v${release.version}',
          style: TextStyle(
            color: context.ink,
            fontWeight: FontWeight.w700,
            fontSize: 27,
            height: 1.3,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '当前版本 v$appVersion${_browser || size == 0 ? '' : '  ·  ${formatSize(size)}'}',
          style: muted,
        ),
        const SizedBox(height: 16),
        const Divider(height: 1),
      ],
    );
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 15),
        const Text(
          '更新内容',
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 7),
        Text(
          notes.isEmpty ? '此版本未提供更新说明。' : notes,
          style: TextStyle(color: context.ink, fontSize: 14.5, height: 1.65),
        ),
        const SizedBox(height: 16),
        Text(_hint, style: muted),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text(
              _error!,
              style: muted.copyWith(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ],
        const SizedBox(height: 10),
      ],
    );
    final primary = FilledButton(
      key: const ValueKey('install-update'),
      onPressed: _working ? null : _install,
      child: Text(_manualFallback ? '前往发布页' : '立即更新'),
    );
    final later = OutlinedButton(
      key: const ValueKey('update-later'),
      style: OutlinedButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      ),
      onPressed: _working ? null : () => Navigator.pop(context),
      child: const Text('下次更新'),
    );
    final ignore = TextButton(
      key: const ValueKey('ignore-update'),
      onPressed: _working ? null : _ignore,
      style: TextButton.styleFrom(foregroundColor: context.muted),
      child: const Text('忽略此版本更新'),
    );
    final actions = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        if (_working) ...[
          LinearProgressIndicator(
            value: _downloading && size > 0
                ? (_received / size).clamp(0.0, 1.0)
                : null,
            borderRadius: BorderRadius.circular(4),
          ),
          const SizedBox(height: 12),
          Text(
            switch (_phase) {
              _InstallPhase.downloading =>
                _received == size
                    ? '正在校验安装包…'
                    : '正在下载  ${formatSize(_received)} / ${formatSize(size)}',
              _InstallPhase.ignoring => '正在保存…',
              _ => _browser ? '正在打开发布页…' : '正在准备安装…',
            },
            style: muted,
            textAlign: TextAlign.center,
          ),
          if (_downloading)
            TextButton(onPressed: _cancel, child: const Text('取消下载')),
          const SizedBox(height: 10),
        ] else ...[
          LayoutBuilder(
            builder: (ctx, bounds) {
              if (bounds.maxWidth < MediaQuery.textScalerOf(ctx).scale(245)) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [primary, const SizedBox(height: 6), later],
                );
              }
              return Row(
                children: [
                  Expanded(child: primary),
                  const SizedBox(width: 10),
                  Expanded(child: later),
                ],
              );
            },
          ),
          const SizedBox(height: 2),
          ignore,
        ],
      ],
    );
    return PopScope(
      canPop: !_working,
      child: Dialog(
        key: const ValueKey('update-dialog'),
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        constraints: const BoxConstraints(maxWidth: 445, maxHeight: 660),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 8),
          child: LayoutBuilder(
            builder: (ctx, bounds) {
              final textScale = MediaQuery.textScalerOf(ctx);
              final short = bounds.maxHeight < textScale.scale(370);
              final scrollAll = bounds.maxHeight < textScale.scale(162);
              final details = Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [if (short) heading, body],
              );
              final content = Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!short) heading,
                  if (scrollAll)
                    details
                  else
                    Flexible(child: SingleChildScrollView(child: details)),
                  actions,
                ],
              );
              return scrollAll
                  ? SingleChildScrollView(child: content)
                  : content;
            },
          ),
        ),
      ),
    );
  }
}

class _UpdatePaused implements Exception {
  const _UpdatePaused(this.reason);
  final String reason;
}
