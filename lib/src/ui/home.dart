part of 'app.dart';

const _phoneTabLabels = ['同频', '文件', '剪贴板', '收藏'];

const _tabs = [
  ('设备列表', Icons.devices_outlined),
  ('全部文件', Icons.folder_outlined),
  ('剪贴板', Icons.content_paste_rounded),
  ('我的收藏', Icons.star_border_rounded),
];

class AirSubHome extends StatefulWidget {
  const AirSubHome({
    super.key,
    required this.controller,
    required this.autoStart,
    this.releaseClient,
    this.updateClock = DateTime.now,
  });
  final TransferController controller;
  final bool autoStart;
  final ReleaseClient? releaseClient;
  final DateTime Function() updateClock;
  @override
  State<AirSubHome> createState() => _Home();
}

class _Home extends State<AirSubHome> with WidgetsBindingObserver {
  late final _updates = _UpdateCoordinator(this);
  TransferController get c => widget.controller;
  final scaffold = GlobalKey<ScaffoldState>();
  final _deviceListKey = GlobalKey();
  final editor = TextEditingController(),
      query = TextEditingController(),
      address = TextEditingController();
  final inputFocus = FocusNode(), searchFocus = FocusNode();
  final scroll = ScrollController();
  bool get collapsed => c.frame.collapsed;
  set collapsed(bool value) => c.frame.setCollapsed(value);
  final _freshIds = <String>{};
  int page = 0, filter = 0, _direction = 1;
  bool searching = false, receivingShare = false, choosing = false;
  Timer? draftSave, _readTimer;
  bool _sampling = false, _scanning = false, _devicesOpen = false;
  final _disclosed = <Entry, _Payload>{};
  final _loadingPrivate = <Entry>{};
  final _bubbles = <String, BuildContext>{};
  final _selectionViewport = GlobalKey();
  final _selected = <String>{};
  final _selectionRows = <String, BuildContext>{};
  _DragRange? _drag;
  int? _edgeFrame;
  Duration? _edgeTime;
  final _clearing = <String>{};
  bool _selectionBusy = false;
  bool get selecting => _selected.isNotEmpty || _drag != null;
  final _viewRoutes = <Entry, ModalRoute<dynamic>>{};
  GlobalKey<_MediaGalleryState>? _gallery;
  _GalleryLocation? _galleryLocation;
  int _viewerSession = 0;
  Set<Entry> _viewerItems = {};
  final _photoEditors = <int, Entry>{};
  int _nextEditor = 0;
  bool _secure = false;
  bool _parked = false, _windowIdle = false;
  Timer? _parkDelay;
  bool _changingChat = false;
  final _dismissFocus = FocusNode(skipTraversal: true);
  bool _drawerBusy = false;
  bool _insetsMoving = false;
  Timer? _insetsIdle;
  final _watches = <_VisibleMessageState>{};
  final _leaving = <String, _ExitRow>{};
  final _exitTimers = <String, Timer>{};
  final _collectionKeys = <String, BuildContext>{};
  final _attachments = <String?, List<_DraftFile>>{};
  List<_DraftFile> get sharedFiles =>
      _attachments.putIfAbsent(c.chatKey, () => []);
  bool _submitting = false, _shareAgain = false;
  final _separatePhotos = <String?>{};
  _PhotoRows? _photoRows;
  bool get _canMergePhotos =>
      !c.burnMode &&
      sharedFiles
              .where((file) => isPhotoName(file.name))
              .take(PhotoGroup.minimum)
              .length >=
          PhotoGroup.minimum;
  String? _notificationTarget;
  @override
  void initState() {
    super.initState();
    if (widget.autoStart || widget.releaseClient != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _updates.start();
      });
    }
    editor.text = c.draft;
    editor.addListener(() {
      if (_changingChat) return;
      c.draft = c.burnMode ? '' : editor.text;
      draftSave?.cancel();
      draftSave = Timer(const Duration(milliseconds: 400), c.savePrefs);
    });
    query.addListener(refresh);
    c.onNotice = notice;
    c.systemLog.onProblem = _problemNotice;
    c.canClearLocal = () =>
        !_submitting &&
        !choosing &&
        !receivingShare &&
        !_selectionBusy &&
        !PlatformBridge.dialogActive &&
        !c.systemLog.exporting;
    c.onLocalClear = () {
      if (!mounted) return;
      _gallery?.currentState?.close();
      closeEditorsFor((_) => true);
      closeMediaWindow();
      draftSave?.cancel();
      for (final e in {
        ..._disclosed.keys,
        ..._loadingPrivate,
        ..._viewRoutes.keys,
      }) {
        hideContent(e);
      }
      for (final key in _attachments.keys.toList()) {
        discardAttachments(key);
      }
      _separatePhotos.clear();
      _photoRows = null;
      _freshIds.clear();
      _bubbles.clear();
      dismissKeyboard();
    };
    c.showingNewest = _showingNewest;
    c.privateVisible = () =>
        _secure || _disclosed.isNotEmpty || _loadingPrivate.isNotEmpty;
    scroll.addListener(_clearVisibleAlerts);
    c.onMediaRemoved = (e) {
      _gallery?.currentState?.discard(e);
      invalidateMedia(e);
    };
    c.onRemoving = (e, i) {
      _photoRows = null;
      _selectionRows.remove(e.id);
      if (_drag?.anchor == e.id) endDrag(rebuild: false);
      hideContent(e);
      stageRemoval(e, i);
      _selected.remove(e.id);
      _drag?.original.remove(e.id);
    };
    c.onSealing = (entry) {
      _gallery?.currentState?.discard(entry);
      invalidateMedia(entry);
      _photoRows = null;
      hideContent(entry);
    };
    c.releaseVideo = _InlineVideoState.release;
    c.onGroupRetired = (key) {
      if (_viewerItems.firstOrNull?.peerKey == key) closeMediaWindow();
      closeEditorsFor((entry) => entry.peerKey == key);
      discardAttachments(key);
    };
    c.onChatReset = () {
      _galleryLocation = null;
      _photoRows = null;
      if (!mounted) return;
      _gallery?.currentState?.close();
      dismissDisclosures();
      resetSelection(rebuild: false);
      _selectionRows.clear();
      if (c.chatKey != null && c.currentGroup == null) {
        final unassigned = _attachments.remove(null);
        if (unassigned != null) sharedFiles.addAll(unassigned);
      }
      _changingChat = true;
      draftSave?.cancel();
      editor.text = c.draft;
      editor.selection = TextSelection.collapsed(offset: editor.text.length);
      _changingChat = false;
      _leaving.clear();
      for (final timer in _exitTimers.values) {
        timer.cancel();
      }
      _exitTimers.clear();
      _freshIds.clear();
      _bubbles.clear();
      _collectionKeys.clear();
      query.clear();
      searching = false;
      page = 0;
      filter = 0;
      resetReadTimers();
      if (scroll.hasClients && scroll.positions.length == 1) scroll.jumpTo(0);
      // Each conversation has its own active editor and scroll history.
      inputFocus.unfocus();
      searchFocus.unfocus();
      refresh();
    };
    if (widget.autoStart) {
      c.foreground =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    }
    c.onNewEntry = (entries) {
      if (_windowIdle) return;
      if (page == 0 &&
          !selecting &&
          !searching &&
          (c.messages.last.mine ||
              !scroll.hasClients ||
              (scroll.positions.length == 1 && scroll.offset < 130))) {
        _freshIds.addAll(entries.reversed.take(12).map((m) => m.id));
        toLatest();
      }
    };
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_globalKeys);
    if (widget.autoStart) {
      if (c.desktop) MediaWindows.handler = _mediaMessage;
      PlatformBridge.channel.setMethodCallHandler((call) async {
        if (const {
          'editorClosed',
          'viewerClosed',
          'requestEditor',
          'editorTargets',
          'forwardEdited',
        }.contains(call.method)) {
          return _mediaMessage(call);
        }
        if (call.method == 'prepareStandby' && !_canStandby) return false;
        if (call.method == 'prepareQuit' || call.method == 'prepareStandby') {
          if (call.arguments case {'update': true}) {
            if (_updates.installBlock != null) return false;
          }
          _updates.dispose();
          closeEditorsFor((_) => true);
          draftSave?.cancel();
          _readTimer?.cancel();
          dismissDisclosures(rebuild: false);
          await c.shutdown();
          return true;
        }
        if (call.method == 'privateCapture' && c.ios) {
          dismissDisclosures();
          return null;
        }
        if (call.method == 'residentStopped') {
          await c.chooseBackground(false);
          return null;
        }
        if (call.method == 'frameState') c.frame.update(call.arguments);
        if (call.method == 'windowHidden') windowHidden(call.arguments == true);
        if (call.method == 'notificationReady') {
          await _takeNotification();
          return null;
        }
        if (call.method == 'openNotification') {
          _notificationTarget = call.arguments as String?;
          refresh();
        }
        if (call.method == 'foregroundChanged') {
          c.foreground = call.arguments == true;
          _updates.schedule();
          if (c.foreground) {
            refresh();
          } else {
            endDrag();
            resetReadTimers();
            dismissDisclosures();
          }
        }
        if (call.method == 'dropFiles') {
          final paths = List<String>.from(call.arguments as List);
          if (ModalRoute.of(context)?.isCurrent != true ||
              _submitting ||
              choosing) {
            if (c.ios) await discardPickerFiles(paths, c.home);
            return null;
          }
          if (c.desktop) {
            await _dropFiles(paths);
          } else {
            await receiveFiles(paths);
          }
        }
        if (call.method == 'sharedReady') await shared();
        if (call.method == 'shareFailed') notice('无法读取分享的文件，请重试');
        return null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await c.start();
        if (mounted && (Platform.isAndroid || c.ios)) {
          await _takeNotification();
          if (Platform.isAndroid) await shared();
        }
      });
    }
  }

  bool _showingNewest() =>
      mounted &&
      c.foreground &&
      page == 0 &&
      !searching &&
      !selecting &&
      !_drawerBusy &&
      !choosing &&
      !c.switching &&
      ModalRoute.isCurrentOf(context) == true &&
      scaffold.currentState?.isDrawerOpen != true &&
      (!scroll.hasClients ||
          (scroll.positions.length == 1 && scroll.offset < 130));

  void _clearVisibleAlerts() {
    if (!mounted) return;
    final key = c.chatKey;
    if (key != null && c.alerts.has(key) && _showingNewest()) {
      c.alerts.clear(key);
    }
  }

  Future<void> _takeNotification() async {
    final target = await PlatformBridge.channel.invokeMethod<String>(
      'takeNotification',
    );
    if (target == null || !mounted) return;
    _notificationTarget = target;
    refresh();
  }

  Future<void> _handleNotification() async {
    if (!mounted ||
        !c.foreground ||
        c.switching ||
        _submitting ||
        choosing ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final key = _notificationTarget;
    _notificationTarget = null;
    if (key == null) {
      _clearVisibleAlerts();
      return;
    }
    if (key.isEmpty) {
      if (!c.hasChat) navigate(0);
      return;
    }
    if (key != c.chatKey) {
      if (!c.hasConversation(key)) return;
      await _switchDevice(key);
      if (!mounted || c.chatKey != key) return;
    }
    navigate(0);
    toLatest();
    c.alerts.clear(key);
  }

  Future<void> shared() async {
    if (!Platform.isAndroid || !mounted) return;
    if (receivingShare) {
      _shareAgain = true;
      return;
    }
    receivingShare = true;
    try {
      final paths = await PlatformBridge.paths('takeShared');
      final text = await PlatformBridge.channel.invokeMethod<String>(
        'takeText',
      );
      if (!mounted) return;
      if (text != null && text.trim().isNotEmpty) {
        navigate(0);
        editor.text = editor.text.isEmpty ? text : '${editor.text}\n$text';
        editor.selection = TextSelection.collapsed(offset: editor.text.length);
      }
      if (paths.isNotEmpty) await receiveFiles(paths);
    } on PlatformException {
      notice('无法读取分享内容');
    } finally {
      receivingShare = false;
      if (_shareAgain && mounted) {
        _shareAgain = false;
        unawaited(shared());
      }
    }
  }

  Future<void> receiveFiles(List<String> paths) async {
    if (paths.isEmpty || !mounted) return;
    if (page != 0 || searching || selecting) navigate(0);
    final staged = sharedFiles;
    final known = staged.map((f) => f.path).toSet();
    for (final path in paths) {
      if (path.isNotEmpty && known.add(path)) staged.add(_DraftFile(path));
    }
    refresh();
    if (!c.hasChat) {
      notice('已暂存 ${staged.length} 个附件，配对后可发送');
    } else if (c.burnMode && staged.any((f) => !f.privateMedia)) {
      notice('阅后模式只支持图片和视频，请移除其他附件');
    }
  }

  void removeAttachment(_DraftFile file) {
    if (_submitting || !sharedFiles.remove(file)) return;
    if (!_canMergePhotos) _separatePhotos.remove(c.chatKey);
    unawaited(discardPickerFiles([file.path], c.home));
    refresh();
  }

  void discardAttachments(String? peer) {
    _separatePhotos.remove(peer);
    final removed = _attachments.remove(peer);
    if (removed != null) {
      unawaited(discardPickerFiles(removed.map((f) => f.path), c.home));
    }
  }

  bool _canAcceptFiles(String? peer) =>
      mounted &&
      peer == c.chatKey &&
      !c.switching &&
      !c.clearing &&
      !_submitting;

  Future<void> _dropFiles(List<String> paths) async {
    if (choosing || c.clearing || c.switching || _submitting) return;
    final key = c.chatKey;
    final log = c.systemLog;
    final watch = Stopwatch()..start();
    setState(() => choosing = true);
    try {
      // File attributes on a slow disk or share must not run in WM_DROPFILES.
      // Preserve ordering without issuing one unbounded Future per file.
      final accepted = <String>[];
      for (var i = 0; i < paths.length && _canAcceptFiles(key); i += 12) {
        final batch = paths.sublist(i, math.min(i + 12, paths.length));
        final valid = await Future.wait(
          batch.map((path) async {
            try {
              return await FileSystemEntity.type(path) ==
                  FileSystemEntityType.file;
            } on FileSystemException {
              return false;
            }
          }),
        ).timeout(const Duration(seconds: 5));
        for (var j = 0; j < batch.length; ++j) {
          if (valid[j]) accepted.add(batch[j]);
        }
      }
      if (!_canAcceptFiles(key)) return;
      log.record(
        LogEvent.drop,
        count: accepted.length,
        elapsedMs: watch.elapsedMilliseconds,
      );
      await receiveFiles(accepted);
      if (accepted.length != paths.length) notice('已跳过文件夹或无法访问的文件');
    } catch (error) {
      log.failure(LogEvent.drop, error, elapsedMs: watch.elapsedMilliseconds);
      if (mounted) problem('未能读取拖入的文件');
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  Future<void> pick(bool images) async {
    if (choosing ||
        c.clearing ||
        c.switching ||
        _submitting ||
        PlatformBridge.dialogActive) {
      return;
    }
    final key = c.chatKey;
    final client = c;
    setState(() => choosing = true);
    try {
      final result = await PlatformBridge.chooseFiles(
        client.systemLog,
        media: images || client.burnMode,
      );
      if (!_canAcceptFiles(key)) {
        await discardPickerFiles(result, client.home);
        return;
      }
      await receiveFiles(result);
    } on PlatformException catch (e) {
      if (mounted && e.code != 'busy') problem('无法选择文件，请重试');
    } catch (_) {
      if (mounted) problem('无法打开系统文件窗口');
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  @override
  void didChangeMetrics() {
    if (!mounted || c.desktop) return;
    // A bubble briefly crossing the viewport while the IME is animating
    // should not consume its read receipt.
    _insetsMoving = true;
    resetReadTimers();
    _insetsIdle?.cancel();
    _insetsIdle = Timer(
      const Duration(milliseconds: 100),
      () => _insetsMoving = false,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    c.foreground = state == AppLifecycleState.resumed;
    _updates.schedule();
    if (!c.foreground) {
      endDrag();
      resetReadTimers();
      dismissDisclosures();
    }
    if (!widget.autoStart) return;
    if (c.foreground) {
      refresh();
      unawaited(c.checkRetention());
      if (c.ios) {
        unawaited(_takeNotification());
      }
      if (Platform.isAndroid) {
        unawaited(c.resumeIfAllowed());
        unawaited(c.syncBackground(force: true));
        unawaited(shared());
      }
      c.link.discover();
    } else {
      unawaited(c.savePrefs());
    }
  }

  @override
  void dispose() {
    if (widget.autoStart && c.desktop) MediaWindows.handler = null;
    closeEditorsFor((_) => true);
    closeMediaWindow();
    _updates.dispose();
    HardwareKeyboard.instance.removeHandler(_globalKeys);
    WidgetsBinding.instance.removeObserver(this);
    if (widget.autoStart) PlatformBridge.channel.setMethodCallHandler(null);
    if (!_submitting) {
      for (final key in _attachments.keys.toList()) {
        discardAttachments(key);
      }
    }
    c.canClearLocal = null;
    c.onLocalClear = null;
    _parkDelay?.cancel();
    c.privateVisible = null;
    c.showingNewest = null;
    c.onNotice = null;
    c.systemLog.onProblem = null;
    c.onNewEntry = null;
    c.onRemoving = null;
    c.onMediaRemoved = null;
    c.onSealing = null;
    c.onGroupRetired = null;
    c.onChatReset = null;
    dismissDisclosures(rebuild: false);
    _dismissFocus.dispose();
    _readTimer?.cancel();
    _insetsIdle?.cancel();
    stopEdgeScroll();
    for (final timer in _exitTimers.values) {
      timer.cancel();
    }
    draftSave?.cancel();
    editor.dispose();
    query.dispose();
    address.dispose();
    inputFocus.dispose();
    searchFocus.dispose();
    scroll.dispose();
    super.dispose();
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  void notice(String label) {
    if (!mounted || _parked) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        width: context.compact ? null : 360,
        duration: const Duration(seconds: 2),
        content: Text(label),
      ),
    );
  }

  Future<bool> confirm(String title, String body, String action) async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(
              title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            content: SingleChildScrollView(child: Text(body)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(action),
              ),
            ],
          ),
        ) ??
        false;
  }

  void toLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        scroll.jumpTo(0);
      } else {
        scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  void navigate(int index) {
    resetReadTimers();
    if (!mounted) return;
    resetSelection(rebuild: false);
    if (index != page || searching) dismissDisclosures();
    if (!c.desktop) dismissKeyboard();
    setState(() {
      if (index != page) {
        _direction = index > page ? 1 : -1;
        _freshIds.clear();
      }
      page = index;
      searching = false;
      filter = 0;
    });
    query.clear();
    searchFocus.unfocus();
    if (index != 0) inputFocus.unfocus();
    scaffold.currentState?.closeDrawer();
  }

  void toggleSearch() {
    resetSelection(rebuild: false);
    dismissDisclosures();
    resetReadTimers();
    _freshIds.clear();
    searching = !searching;
    query.clear();
    filter = 0;
    refresh();
    if (searching) {
      searchFocus.requestFocus();
    } else {
      searchFocus.unfocus();
    }
  }

  Future<void> submit() async {
    if (!c.hasChat) {
      showDeviceList();
      return;
    }
    if (c.clearing || c.switching || _submitting || choosing) return;
    if (editor.text.trim().isEmpty && sharedFiles.isEmpty) {
      if (c.desktop) inputFocus.requestFocus();
      return;
    }
    final key = c.chatKey;
    final content = editor.text;
    final drafts = sharedFiles;
    final batch = List.of(drafts);
    _submitting = true;
    editor.clear();
    refresh();
    try {
      await c.enqueueBatch(
        content,
        batch.map((f) => f.path).toList(),
        mergePhotos: !_separatePhotos.contains(key),
      );
      _separatePhotos.remove(key);
      drafts.removeWhere(batch.toSet().contains);
      if (!mounted || key != c.chatKey) return;
      if (c.desktop) inputFocus.requestFocus();
    } catch (e) {
      if (!mounted || key != c.chatKey) return;
      editor.text = content + editor.text;
      editor.selection = TextSelection.collapsed(offset: editor.text.length);
      c.systemLog.failure(LogEvent.send, e);
      problem(
        e is FormatException
            ? e.message
            : e is LanException
            ? e.message
            : '消息未发送，请检查文件与存储',
      );
    } finally {
      _submitting = false;
      if (mounted) refresh();
    }
  }

  // The previously focused sidebar button is removed while sliding. Keep
  // shortcuts available between focus targets, but never behind a dialog.
  bool _globalKeys(KeyEvent event) {
    if (!mounted ||
        event is! KeyDownEvent ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    if (selecting) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        resetSelection();
        return true;
      }
      if (event.logicalKey == LogicalKeyboardKey.delete) {
        unawaited(batchDelete());
        return true;
      }
      if (keyboard.isControlPressed &&
          event.logicalKey == LogicalKeyboardKey.keyA) {
        selectAll();
        return true;
      }
      if (keyboard.isControlPressed &&
          event.logicalKey == LogicalKeyboardKey.keyC) {
        unawaited(batchCopy());
        return true;
      }
    }
    if (!keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isShiftPressed ||
        keyboard.isMetaPressed) {
      return false;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyB) {
      if (context.compact) {
        final shell = scaffold.currentState;
        if (shell == null) return false;
        if (shell.isDrawerOpen) {
          shell.closeDrawer();
        } else {
          openSide();
        }
      } else {
        setState(() => collapsed = !collapsed);
      }
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyK ||
        event.logicalKey == LogicalKeyboardKey.keyF) {
      scaffold.currentState?.closeDrawer();
      toggleSearch();
      return true;
    }
    return false;
  }

  void closePanel() {
    if (selecting) {
      resetSelection();
    } else if (scaffold.currentState?.isDrawerOpen ?? false) {
      scaffold.currentState!.closeDrawer();
    } else if (searching) {
      toggleSearch();
    } else if (page != 0) {
      navigate(0);
    } else {
      inputFocus.unfocus();
    }
  }

  // The keyboard, reply, and multiline composer all change the available
  // height independently. Measure the space left after the editor is laid
  // out so neither animated strip can push the send button off screen.
  Widget _chatHistory(bool attachmentsVisible) => LayoutBuilder(
    builder: (ctx, bounds) {
      final height = bounds.maxHeight;
      final tight = height < 232;
      // A collapsing strip can briefly retain both rows while the IME
      // moves. Reserve its largest animated height until there is room.
      const trayBudget = 110.0;
      final showTray =
          !selecting &&
          height >= trayBudget &&
          (attachmentsVisible ||
              c.incoming.isEmpty ||
              height >= trayBudget + 66);
      final showProgress = height >= (showTray ? trayBudget : 0) + 66;
      return Column(
        children: [
          Offstage(
            offstage: !showProgress,
            child: _Band(child: c.incoming.isEmpty ? null : incomingBar()),
          ),
          Expanded(child: c.hasChat ? conversation() : connectPanel()),
          Offstage(
            offstage: !showTray,
            child: TextFieldTapRegion(
              key: ValueKey(('drafts', c.chatKey)),
              child: _Band(
                fromTop: false,
                child: attachmentsVisible
                    ? _AttachmentTray(
                        files: List.of(sharedFiles),
                        compact: tight,
                        onRemove: _submitting ? null : removeAttachment,
                        onPreview: c.desktop || choosing || _submitting
                            ? null
                            : _reviewMedia,
                      )
                    : null,
              ),
            ),
          ),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      if (_parked) return ColoredBox(color: context.paper);
      if ((_notificationTarget != null || c.alerts.has(c.chatKey)) &&
          ModalRoute.isCurrentOf(context) == true) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(_handleNotification());
        });
      }
      final narrow = context.compact;
      final rail = !narrow && !collapsed;
      final phone = !c.desktop && narrow;
      final railAmount = _RailScope.of(context);
      final ime = MediaQuery.viewInsetsOf(context).bottom;
      final barHeight = c.floating
          ? GlassBar.floor(context) + 75
          : 66 + MediaQuery.viewPaddingOf(context).bottom;
      final fraction = MediaQuery.disableAnimationsOf(context)
          ? (ime == 0 ? 1.0 : 0.0)
          : (1 - ime / barHeight).clamp(0.0, 1.0);
      final isChat = page == 0 && !searching;
      final phase = (
        page,
        searching,
        isChat && c.hasChat,
        isChat && !c.hasChat && c.link.pendingApproval,
      );
      // The system already animates IME insets. Reserve one bottom edge,
      // shared by the keyboard and the dock. Never resize the Scaffold too.
      final bottomSpace = !phone
          ? 0.0
          : isChat || !c.floating
          ? math.max(ime, barHeight)
          : ime;
      final chatHeight =
          MediaQuery.sizeOf(context).height -
          MediaQuery.viewPaddingOf(context).top -
          bottomSpace;
      final attachmentsVisible = isChat && !selecting && sharedFiles.isNotEmpty;
      final shortChat = phone && chatHeight < (attachmentsVisible ? 388 : 225);
      final body = Scaffold(
        key: scaffold,
        onDrawerChanged: drawerChanged,
        drawerEnableOpenDragGesture: !selecting,
        resizeToAvoidBottomInset: !phone,
        extendBody: phone,
        drawer: !rail
            ? Drawer(
                backgroundColor: context.panel,
                width: 265,
                shape: const RoundedRectangleBorder(),
                child: SafeArea(child: side(true)),
              )
            : null,
        body: Focus(
          focusNode: _dismissFocus,
          skipTraversal: true,
          child: Padding(
            key: const ValueKey('chat-bottom-inset'),
            padding: EdgeInsets.only(bottom: bottomSpace),
            child: SafeArea(
              bottom: !phone,
              child: Row(
                children: [
                  if (railAmount > 0)
                    ClipRect(
                      child: Align(
                        key: const ValueKey('rail-slide'),
                        widthFactor: railAmount,
                        alignment: Alignment.centerRight,
                        child: IgnorePointer(
                          ignoring: !rail,
                          child: ExcludeFocus(
                            excluding: !rail,
                            child: SizedBox(
                              width: _railWidth(context),
                              child: side(false),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: Column(
                      children: [
                        Offstage(
                          offstage: shortChat && isChat && c.hasChat,
                          child: top(phone, railAmount),
                        ),
                        if (!c.hasChat &&
                            c.link.pendingApproval &&
                            (page != 0 || searching))
                          TextButton.icon(
                            onPressed: () => navigate(0),
                            icon: const Icon(Icons.link),
                            label: const Text('查看配对请求'),
                          ),
                        _Band(
                          child: searching
                              ? Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    18,
                                    12,
                                    18,
                                    0,
                                  ),
                                  child: TextField(
                                    controller: query,
                                    focusNode: searchFocus,
                                    textInputAction: TextInputAction.search,
                                    decoration: InputDecoration(
                                      hintText: '搜索消息或文件名',
                                      prefixIcon: const Icon(Icons.search),
                                      suffixIcon: IconButton(
                                        onPressed: toggleSearch,
                                        icon: const Icon(Icons.close),
                                      ),
                                    ),
                                  ),
                                )
                              : null,
                        ),
                        Expanded(
                          child: _Arrival(
                            phase: phase,
                            offset: phone
                                ? Offset(_direction * 14.0, 0)
                                : const Offset(0, 7),
                            child: Column(
                              children: [
                                if (isChat) ...[
                                  Expanded(
                                    child: _chatHistory(attachmentsVisible),
                                  ),
                                  if (c.hasChat)
                                    selectionDock(
                                      TextFieldTapRegion(
                                        child: composer(
                                          tiny:
                                              phone &&
                                              chatHeight <
                                                  (attachmentsVisible
                                                      ? 330
                                                      : 175),
                                        ),
                                      ),
                                    ),
                                ] else
                                  Expanded(child: collection()),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        bottomNavigationBar: phone
            ? _ImeBar(
                fraction: fraction,
                child: c.floating
                    ? GlassBar(
                        index: page,
                        select: navigate,
                        blur: c.blur,
                        liquid: c.liquid,
                        tilt: c.tilt,
                      )
                    : NavigationBar(
                        height: 66,
                        backgroundColor: context.panel,
                        indicatorColor: context.ink,
                        elevation: 0,
                        selectedIndex: page,
                        onDestinationSelected: navigate,
                        destinations: [
                          for (int i = 0; i < _tabs.length; i++)
                            NavigationDestination(
                              icon: Icon(_tabs[i].$2, color: context.muted),
                              selectedIcon: Icon(
                                _tabs[i].$2,
                                color: context.contrasting,
                              ),
                              label: _phoneTabLabels[i],
                            ),
                        ],
                      ),
              )
            : null,
      );
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): closePanel,
        },
        child: PopScope(
          canPop: page == 0 && !searching && !selecting && !c.residentActive,
          onPopInvokedWithResult: (ok, _) {
            if (ok) return;
            if (c.residentActive &&
                !selecting &&
                !searching &&
                page == 0 &&
                scaffold.currentState?.isDrawerOpen != true) {
              dismissKeyboard();
              unawaited(PlatformBridge.call('moveToBackground'));
            } else {
              closePanel();
            }
          },
          child: TickerMode(enabled: !_windowIdle, child: body),
        ),
      );
    },
  );
  Widget side(bool drawer) {
    final height =
        MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    final dense = height < 640;
    final integrated = c.frame.custom && !drawer;
    final list = Column(
      children: [
        Padding(
          padding: integrated
              ? const EdgeInsets.fromLTRB(22, 0, 10, 15)
              : EdgeInsets.fromLTRB(22, dense ? 9 : 21, 10, dense ? 7 : 22),
          child: Row(
            children: [
              const Text(
                '同频',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                ),
              ),
              const Spacer(),
              ThemeToggle(c.appearance),
              IconButton(
                tooltip: '收起侧栏',
                onPressed: () => drawer
                    ? scaffold.currentState?.closeDrawer()
                    : setState(() => collapsed = true),
                icon: Icon(
                  drawer ? Icons.close : Icons.view_sidebar_outlined,
                  size: 20,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: CustomScrollView(
            key: PageStorageKey('device-rail-$drawer'),
            slivers: [
              SliverList.list(
                children: [
                  deviceAccordion(dense),
                  if (c.desktop || !context.compact)
                    for (int i = 1; i < _tabs.length; i++)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 3,
                          horizontal: 15,
                        ),
                        child: Material(
                          animationDuration: _duration(context, 155),
                          color: page == i ? context.ink : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => navigate(i),
                            child: Container(
                              height: dense ? 38 : 47,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 17,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    _tabs[i].$2,
                                    size: 21,
                                    color: page == i
                                        ? context.contrasting
                                        : context.ink,
                                  ),
                                  const SizedBox(width: 15),
                                  Text(
                                    _tabs[i].$1,
                                    style: TextStyle(
                                      color: page == i
                                          ? context.contrasting
                                          : context.ink,
                                      fontSize: 15,
                                      fontWeight: page == i
                                          ? FontWeight.w600
                                          : FontWeight.normal,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  if (!c.desktop && context.compact) ...[
                    ListTile(
                      leading: const Icon(Icons.settings_outlined),
                      title: const Text('设置'),
                      onTap: () {
                        scaffold.currentState?.closeDrawer();
                        settings();
                      },
                    ),
                  ],
                ],
              ),
              if (c.art)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: SizedBox(
                      width: double.infinity,
                      height: dense ? 118 : 238,
                      child: listener(),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Divider(height: 1, color: context.line),
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: 14,
            vertical: dense ? 1 : 10,
          ),
          child: Row(
            children: [
              Expanded(
                child: ListTile(
                  contentPadding: const EdgeInsets.only(left: 8),
                  leading: GestureDetector(
                    onTap: settings,
                    child: ProfileAvatar(bytes: c.avatar, diameter: 36),
                  ),
                  title: Text(
                    c.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  onTap: settings,
                ),
              ),
              IconButton(
                onPressed: settings,
                tooltip: '设置',
                icon: const Icon(Icons.settings_outlined),
              ),
            ],
          ),
        ),
      ],
    );
    return Material(
      color: context.panel,
      shape: Border(right: BorderSide(color: context.line)),
      child: LayoutBuilder(
        builder: (ctx, b) => b.maxHeight < 345
            ? SingleChildScrollView(child: SizedBox(height: 358, child: list))
            : list,
      ),
    );
  }

  Future<void> illustrationMenu(BuildContext anchor) async {
    final options = <(String, IconData, String)>[
      (
        'image',
        c.burnMode ? Icons.perm_media_outlined : Icons.image_outlined,
        c.burnMode ? '发送图片或视频' : '发送图片',
      ),
      if (!c.burnMode) ('file', Icons.folder_outlined, '发送文件'),
      ('theme', Icons.contrast_rounded, '切换主题'),
      ('device', Icons.devices_outlined, c.groups.isEmpty ? '切换设备' : '切换会话'),
      ('settings', Icons.settings_outlined, '设置'),
    ];
    String? choice;
    if (c.desktop) {
      final window =
          Overlay.of(anchor).context.findRenderObject()! as RenderBox;
      final rect = anchor.findRenderObject()! as RenderBox;
      final right = rect.localToGlobal(
        rect.size.centerRight(Offset.zero),
        ancestor: window,
      );
      final origin = Offset(
        right.dx - 16,
        (right.dy - 128).clamp(8.0, math.max(8.0, window.size.height - 292)),
      );
      choice = await showMenu<String>(
        context: context,
        semanticLabel: '其他',
        position: RelativeRect.fromRect(
          origin & const Size(1, 1),
          Offset.zero & window.size,
        ),
        items: [
          const PopupMenuItem<String>(
            enabled: false,
            height: 32,
            child: Text('其他', style: TextStyle(fontSize: 12)),
          ),
          for (final item in options) ...[
            if (item.$1 == 'theme') const PopupMenuDivider(),
            PopupMenuItem<String>(
              value: item.$1,
              height: 41,
              child: Row(
                children: [
                  Icon(item.$2, size: 19),
                  const SizedBox(width: 13),
                  Text(item.$3),
                ],
              ),
            ),
          ],
        ],
      );
    } else {
      choice = await showModalBottomSheet<String>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '其他',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 17),
                ),
                const SizedBox(height: 10),
                for (final item in options)
                  ListTile(
                    leading: Icon(item.$2),
                    title: Text(item.$3),
                    onTap: () => Navigator.pop(ctx, item.$1),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      );
    }
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'image':
        await pick(true);
      case 'file':
        await pick(false);
      case 'theme':
        if (anchor.mounted) {
          await anchor.findAncestorStateOfType<_AirSubAppState>()?.switchMode(
            anchor,
          );
        }
      case 'device':
        showDeviceList();
      case 'settings':
        await settings();
    }
  }

  Widget listener() => Builder(
    builder: (anchor) => Tooltip(
      message: '其他',
      child: InkWell(
        onTap: () => illustrationMenu(anchor),
        onSecondaryTap: c.desktop ? () => illustrationMenu(anchor) : null,
        hoverColor: Colors.transparent,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: context.dark
                ? const RadialGradient(
                    radius: .68,
                    colors: [Color(0xff555555), Color(0x001e1e1e)],
                  )
                : null,
          ),
          child: AnimatedSwitcher(
            duration: _duration(context, 160),
            child: Image.asset(
              'assets/listener_${c.chatOnline ? 'online' : 'offline'}${context.dark ? '_dark' : ''}.png',
              fit: BoxFit.contain,
              cacheWidth: _imageEdge(
                c.desktop ? 300 : 240,
                MediaQuery.devicePixelRatioOf(context),
                ceiling: 990,
              ),
              alignment: Alignment.bottomCenter,
              gaplessPlayback: true,
              key: ValueKey(c.chatOnline),
            ),
          ),
        ),
      ),
    ),
  );
  Widget top(bool phone, double railAmount) {
    final compact = context.compact;
    final chat = page == 0;
    return Container(
      constraints: BoxConstraints(
        minHeight: c.frame.custom
            ? 65
            : compact
            ? 68
            : 84,
      ),
      padding: EdgeInsets.only(
        left: 6 + 24 * railAmount,
        right: compact ? 4 : 21,
        bottom: c.frame.custom ? 13 : 0,
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.line)),
      ),
      child: AnimatedSwitcher(
        duration: _duration(context, 195),
        reverseDuration: _duration(context, 135),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInQuad,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, .16),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: selecting
            ? selectionHeader()
            : Row(
                key: const ValueKey('normal-heading'),
                children: [
                  if (railAmount < 1)
                    ClipRect(
                      child: Align(
                        widthFactor: 1 - railAmount,
                        alignment: Alignment.centerRight,
                        child: Opacity(
                          opacity: 1 - railAmount,
                          child: IconButton(
                            tooltip: '展开侧栏',
                            onPressed: () => compact
                                ? openSide()
                                : setState(() => collapsed = false),
                            icon: const Icon(Icons.menu_rounded),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: chat ? showDeviceList : null,
                      child: _Arrival(
                        phase: (page, c.stateLabel, c.peer),
                        offset: const Offset(0, 3),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    chat ? c.peer : _tabs[page].$1,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: compact ? 18 : 20,
                                    ),
                                  ),
                                ),
                                if (chat)
                                  const Padding(
                                    padding: EdgeInsets.only(left: 4),
                                    child: Icon(
                                      Icons.keyboard_arrow_down_rounded,
                                      size: 18,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                if (chat) ...[
                                  Icon(
                                    c.currentGroup != null
                                        ? Icons.group_outlined
                                        : c.chatOnline
                                        ? Icons.wifi_rounded
                                        : Icons.wifi_find_rounded,
                                    size: 15,
                                    color: context.muted,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Flexible(
                                  child: Text(
                                    chat
                                        ? '${c.stateLabel}${c.currentGroup == null && c.chatOnline && !compact ? '  ·  ${c.link.peerIp}' : ''}'
                                        : [
                                            '',
                                            '本机收发的文件',
                                            '互传过的文字与链接',
                                            '已收藏的消息和文件',
                                          ][page],
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: context.muted,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (chat && c.currentGroup != null)
                    IconButton(
                      tooltip: '群聊信息',
                      onPressed: () => groupInfo(c.currentGroup!.key),
                      icon: const Icon(Icons.people_outline_rounded),
                    ),
                  IconButton(
                    tooltip: '搜索 (Ctrl+K)',
                    onPressed: toggleSearch,
                    icon: const Icon(Icons.search_rounded),
                  ),
                  PopupMenuButton<String>(
                    tooltip: '更多',
                    icon: Icon(phone ? Icons.more_vert : Icons.more_horiz),
                    onSelected: (value) {
                      switch (value) {
                        case 'add':
                          if (page == 0) unawaited(_switchDevice(null));
                        case 'newGroup':
                          if (page == 0) unawaited(editGroup());
                        case 'network':
                          if (page == 0) unawaited(toggleNetwork());
                        case 'clear':
                          if (page == 2) unawaited(clearClipboard());
                        case 'settings':
                          settings();
                        case 'folder':
                          if (page == 1 && c.desktop) folder();
                        case 'tray':
                          unawaited(PlatformBridge.call('minimizeToTray'));
                        case 'quit':
                          unawaited(PlatformBridge.call('quit'));
                      }
                    },
                    itemBuilder: (_) => [
                      if (page == 0 && c.hasChat)
                        const PopupMenuItem(value: 'add', child: Text('添加设备')),
                      if (page == 0 && c.link.pairedDevices.isNotEmpty)
                        const PopupMenuItem(
                          value: 'newGroup',
                          child: Text('发起群聊'),
                        ),
                      if (page == 0 && !c.starting)
                        PopupMenuItem(
                          value: 'network',
                          child: Text(c.link.running ? '暂停连接' : '启用连接'),
                        ),
                      if (page == 1 && c.desktop)
                        const PopupMenuItem(
                          value: 'folder',
                          child: Text('打开接收目录'),
                        ),
                      if (page == 2)
                        PopupMenuItem(
                          key: const ValueKey('clear-clipboard'),
                          enabled:
                              _clearing.isEmpty &&
                              c.clipboardEntries.isNotEmpty,
                          value: 'clear',
                          child: const Text('清空全部'),
                        ),
                      const PopupMenuItem(value: 'settings', child: Text('设置')),
                      if (c.desktop) ...[
                        const PopupMenuDivider(),
                        const PopupMenuItem(
                          value: 'tray',
                          child: Text('最小化到托盘'),
                        ),
                        const PopupMenuItem(value: 'quit', child: Text('退出同频')),
                      ],
                    ],
                  ),
                ],
              ),
      ),
    );
  }

  Future<void> folder() async {
    try {
      await PlatformBridge.call('openFolder', {'path': c.inbox.path});
    } on PlatformException catch (error) {
      if (!mounted || error.code == 'busy') return;
      c.systemLog.failure(
        LogEvent.open,
        error,
        native: error.details is int ? error.details as int : null,
      );
      problem('无法打开接收目录');
    }
  }
}
