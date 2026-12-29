part of 'app.dart';

const _tabs = [
  ('设备互传', Icons.chat_bubble_outline_rounded),
  ('全部文件', Icons.folder_outlined),
  ('剪贴板', Icons.content_paste_rounded),
  ('我的收藏', Icons.star_border_rounded),
];

class AirSubHome extends StatefulWidget {
  const AirSubHome({
    super.key,
    required this.controller,
    required this.autoStart,
  });
  final TransferController controller;
  final bool autoStart;
  @override
  State<AirSubHome> createState() => _Home();
}

class _Home extends State<AirSubHome> with WidgetsBindingObserver {
  TransferController get c => widget.controller;
  final scaffold = GlobalKey<ScaffoldState>();
  final editor = TextEditingController(),
      query = TextEditingController(),
      address = TextEditingController();
  final inputFocus = FocusNode(), searchFocus = FocusNode();
  final scroll = ScrollController();
  final composeKey = GlobalKey();
  double composeHeight = 109;
  void measureEditor() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final height = composeKey.currentContext?.size?.height;
      if (mounted && height != null && (height - composeHeight).abs() > .5) {
        setState(() => composeHeight = height);
      }
    });
  }

  bool get collapsed => c.frame.collapsed;
  set collapsed(bool value) => c.frame.setCollapsed(value);
  final _freshIds = <String>{};
  int page = 0, filter = 0, _direction = 1;
  bool searching = false, receivingShare = false, choosing = false;
  Timer? draftSave, _readTimer;
  bool _sampling = false, _viewerActive = false, _scanning = false;
  VoidCallback? _closeViewer;
  final _watches = <_VisibleMessageState>{};
  final _leaving = <String, _ExitRow>{};
  final _exitTimers = <String, Timer>{};
  final _collectionKeys = <String, BuildContext>{};
  final sharedFiles = <String>[];
  @override
  void initState() {
    super.initState();
    editor.text = c.draft;
    editor.addListener(() {
      c.draft = editor.text;
      draftSave?.cancel();
      draftSave = Timer(const Duration(milliseconds: 400), c.savePrefs);
    });
    query.addListener(refresh);
    c.onNotice = notice;
    c.onRemoving = stageRemoval;
    if (widget.autoStart) {
      c.foreground =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    }
    c.onNewEntry = () {
      if (page == 0 &&
          !searching &&
          (c.messages.last.mine || !scroll.hasClients || scroll.offset < 130)) {
        _freshIds.add(c.messages.last.id);
        toLatest();
      }
    };
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_globalKeys);
    if (widget.autoStart) {
      PlatformBridge.channel.setMethodCallHandler((call) async {
        if (call.method == 'frameState') c.frame.update(call.arguments);
        if (call.method == 'foregroundChanged') {
          c.foreground = call.arguments == true;
          if (!c.foreground) {
            resetReadTimers();
            _closeViewer?.call();
          }
        }
        if (call.method == 'dropFiles') {
          if (_viewerActive) return null;
          await receiveFiles(List<String>.from(call.arguments as List));
        }
        if (call.method == 'sharedReady') await shared();
        if (call.method == 'shareFailed') notice('无法读取分享的文件，请重试');
        return null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await c.start();
        if (Platform.isAndroid) await shared();
      });
    }
  }

  Future<void> shared() async {
    if (receivingShare || !Platform.isAndroid || !mounted) return;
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
    }
  }

  Future<void> receiveFiles(List<String> paths) async {
    if (paths.isEmpty || !mounted) return;
    navigate(0);
    if (!c.link.paired) {
      sharedFiles.addAll(paths);
      refresh();
      notice('已暂存 ${sharedFiles.length} 个文件，配对后可确认发送');
      return;
    }
    final ok = await confirm(
      '发送到${c.peer}？',
      '${paths.take(4).map(p.basename).join('\n')}${paths.length > 4 ? '\n共 ${paths.length} 个文件' : ''}${c.link.online ? '' : '\n设备离线，重连后发送。'}',
      '发送',
    );
    if (ok && mounted) {
      for (final path in paths) {
        try {
          await c.enqueueFile(path);
        } catch (_) {
          notice('无法添加 ${p.basename(path)}');
        }
      }
      toLatest();
    }
  }

  Future<void> pick(bool images) async {
    if (choosing) return;
    choosing = true;
    try {
      final result = await PlatformBridge.paths('pickFiles', {
        'images': images,
      });
      await receiveFiles(result);
    } on PlatformException catch (e) {
      notice(e.message ?? '无法选择文件');
    } finally {
      choosing = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    c.foreground = state == AppLifecycleState.resumed;
    if (!c.foreground) {
      resetReadTimers();
      _closeViewer?.call();
    }
    if (!widget.autoStart) return;
    if (c.foreground) {
      if (Platform.isAndroid) {
        unawaited(c.resumeIfAllowed());
        unawaited(shared());
      }
      c.link.discover();
    } else {
      unawaited(c.savePrefs());
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_globalKeys);
    WidgetsBinding.instance.removeObserver(this);
    if (widget.autoStart) PlatformBridge.channel.setMethodCallHandler(null);
    c.onNotice = null;
    c.onNewEntry = null;
    c.onRemoving = null;
    _readTimer?.cancel();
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
    if (!mounted) return;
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
    if (!c.link.paired) {
      devices();
      return;
    }
    if (editor.text.trim().isEmpty) {
      inputFocus.requestFocus();
      return;
    }
    final content = editor.text;
    editor.clear();
    try {
      await c.enqueueText(content);
      toLatest();
      if (c.desktop) inputFocus.requestFocus();
    } catch (e) {
      editor.text = content + editor.text;
      notice(e is FormatException ? e.message : '消息未发送，请检查连接与存储');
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
          shell.openDrawer();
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
    if (scaffold.currentState?.isDrawerOpen ?? false) {
      scaffold.currentState!.closeDrawer();
    } else if (searching) {
      toggleSearch();
    } else if (page != 0) {
      navigate(0);
    } else {
      inputFocus.unfocus();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final narrow = context.compact;
      final rail = !narrow && !collapsed;
      final phone = !c.desktop && narrow;
      final overGlass = phone && c.floating && c.link.paired;
      final railAmount = _RailScope.of(context);
      final ime = MediaQuery.viewInsetsOf(context).bottom;
      final barHeight = c.floating
          ? GlassBar.floor(context) + 75
          : 66 + MediaQuery.viewPaddingOf(context).bottom;
      final fraction = MediaQuery.disableAnimationsOf(context)
          ? (ime == 0 ? 1.0 : 0.0)
          : (1 - ime / barHeight).clamp(0.0, 1.0);
      final navigationSpace = barHeight * fraction;
      final isChat = page == 0 && !searching;
      final phase = (
        page,
        searching,
        isChat && c.link.paired,
        isChat && !c.link.paired && c.link.pendingApproval,
      );
      if (overGlass) measureEditor();
      final body = Scaffold(
        key: scaffold,
        extendBody:
            phone && c.floating && (page != 0 || searching || c.link.paired),
        drawer: !rail
            ? Drawer(
                backgroundColor: context.panel,
                width: 265,
                shape: const RoundedRectangleBorder(),
                child: SafeArea(child: side(true)),
              )
            : null,
        body: SafeArea(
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
                    top(phone, railAmount),
                    if (!c.link.paired &&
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
                              padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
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
                              _Band(
                                child: c.incoming.isNotEmpty
                                    ? incomingBar()
                                    : null,
                              ),
                              if (overGlass)
                                Expanded(
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      conversation(
                                        reserve:
                                            navigationSpace + composeHeight,
                                      ),
                                      Positioned(
                                        left: 0,
                                        right: 0,
                                        bottom: navigationSpace,
                                        child:
                                            NotificationListener<
                                              SizeChangedLayoutNotification
                                            >(
                                              onNotification: (_) {
                                                measureEditor();
                                                return true;
                                              },
                                              child: SizeChangedLayoutNotifier(
                                                key: composeKey,
                                                child: Column(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    _Band(
                                                      fromTop: false,
                                                      child:
                                                          sharedFiles.isNotEmpty
                                                          ? pendingFiles()
                                                          : null,
                                                    ),
                                                    composer(),
                                                  ],
                                                ),
                                              ),
                                            ),
                                      ),
                                    ],
                                  ),
                                )
                              else ...[
                                Expanded(
                                  child: !c.link.paired
                                      ? connectPanel()
                                      : conversation(),
                                ),
                                _Band(
                                  fromTop: false,
                                  child: sharedFiles.isNotEmpty
                                      ? pendingFiles()
                                      : null,
                                ),
                                if (c.link.paired) composer(),
                              ],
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
                              label: ['互传', '文件', '剪贴板', '收藏'][i],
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
          canPop: page == 0 && !searching,
          onPopInvokedWithResult: (ok, _) {
            if (!ok) closePanel();
          },
          child: body,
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
        if (c.desktop || !context.compact)
          for (int i = 0; i < _tabs.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 15),
              child: Material(
                animationDuration: _duration(context, 155),
                color: page == i ? context.ink : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => navigate(i),
                  child: Container(
                    height: dense ? 38 : 47,
                    padding: const EdgeInsets.symmetric(horizontal: 17),
                    child: Row(
                      children: [
                        Icon(
                          _tabs[i].$2,
                          size: 21,
                          color: page == i ? context.contrasting : context.ink,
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
            leading: const Icon(Icons.devices_outlined),
            title: const Text('设备连接'),
            onTap: () {
              scaffold.currentState?.closeDrawer();
              devices();
            },
          ),
          ListTile(
            leading: const Icon(Icons.settings_outlined),
            title: const Text('设置'),
            onTap: () {
              scaffold.currentState?.closeDrawer();
              settings();
            },
          ),
        ],
        Expanded(
          child: Align(
            alignment: Alignment.bottomCenter,
            child: c.art
                ? AspectRatio(aspectRatio: 330 / 344, child: listener())
                : null,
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
                  subtitle: Text(
                    c.localIp,
                    style: TextStyle(fontSize: 12, color: context.muted),
                  ),
                  onTap: devices,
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
      ('image', Icons.image_outlined, '发送图片'),
      ('file', Icons.folder_outlined, '发送文件'),
      ('theme', Icons.contrast_rounded, '切换主题'),
      ('device', Icons.devices_outlined, '设备连接'),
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
        await devices();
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
              'assets/listener_${c.link.online ? 'online' : 'offline'}${context.dark ? '_dark' : ''}.png',
              fit: BoxFit.contain,
              alignment: Alignment.bottomCenter,
              gaplessPlayback: true,
              key: ValueKey(c.link.online),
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
      height: c.frame.custom
          ? 65
          : compact
          ? 68
          : 84,
      padding: EdgeInsets.only(
        left: 6 + 24 * railAmount,
        right: compact ? 4 : 21,
        bottom: c.frame.custom ? 13 : 0,
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.line)),
      ),
      child: Row(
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
                        ? scaffold.currentState?.openDrawer()
                        : setState(() => collapsed = false),
                    icon: const Icon(Icons.menu_rounded),
                  ),
                ),
              ),
            ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: chat ? devices : null,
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
                            c.link.online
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
                                ? '${c.stateLabel}${c.link.online && !compact ? '  ·  ${c.link.peerIp}' : ''}'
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
          if (c.desktop && page == 1 && !compact)
            IconButton(
              tooltip: '打开接收目录',
              onPressed: () => folder(),
              icon: const Icon(Icons.folder_open_outlined),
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
                case 'device':
                  devices();
                case 'settings':
                  settings();
                case 'folder':
                  folder();
                case 'tray':
                  unawaited(PlatformBridge.call('minimizeToTray'));
                case 'quit':
                  unawaited(PlatformBridge.call('quit'));
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'device', child: Text('设备连接')),
              if (c.desktop)
                const PopupMenuItem(value: 'folder', child: Text('打开接收目录')),
              const PopupMenuItem(value: 'settings', child: Text('设置')),
              if (c.desktop) ...[
                const PopupMenuDivider(),
                const PopupMenuItem(value: 'tray', child: Text('最小化到托盘')),
                const PopupMenuItem(value: 'quit', child: Text('退出同频')),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Future<void> folder() async {
    try {
      await PlatformBridge.call('openFolder', {'path': c.inbox.path});
    } on PlatformException {
      notice('无法打开接收目录');
    }
  }
}
