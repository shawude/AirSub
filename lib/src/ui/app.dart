import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show Float32List;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoDialogAction, CupertinoAlertDialog, showCupertinoDialog;
import 'package:flutter/gestures.dart'
    show
        EagerGestureRecognizer,
        GestureBinding,
        LongPressGestureRecognizer,
        PanGestureRecognizer,
        PointerScrollEvent,
        kPrimaryMouseButton,
        kSecondaryMouseButton,
        kDoubleTapTimeout,
        kDoubleTapSlop;
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:path/path.dart' as p;
import 'package:qr/qr.dart' as qr;

import '../controller.dart';
import '../data/app_version.dart';
import '../data/library.dart';
import '../data/photo_group.dart';
import '../data/platform_bridge.dart';
import '../data/release_client.dart';
import '../data/update_preferences.dart';
import '../data/system_log.dart';
import '../data/window_frame.dart';
import '../network/lan_link.dart'
    show LanException, PairedDevice, LanGroup, GroupLinks, GroupTransport;

part 'glass_bar.dart';
part 'home.dart';
part 'motion.dart';
part 'window_strip.dart';
part 'device.dart';
part 'device_list.dart';
part 'groups.dart';
part 'preferences.dart';
part 'updates.dart';
part 'update_dialog.dart';
part 'diagnostics.dart';
part 'cleanup_settings.dart';
part 'permission_guide.dart';
part 'video.dart';
part 'pairing.dart';
part 'pairing_comparison.dart';
part 'profile.dart';
part 'avatar_crop.dart';
part 'read_visibility.dart';
part 'burn.dart';
part 'bubble_menu.dart';
part 'particle_veil.dart';
part 'message_actions.dart';
part 'desktop_actions.dart';
part 'text_selection.dart';
part 'viewer.dart';
part 'media_process.dart';
part 'viewer_photo.dart';
part 'photo_markup.dart';
part 'photo_editor.dart';
part 'photo_tools.dart';
part 'photo_crop.dart';
part 'selection.dart';
part 'expiry_motion.dart';
part 'messages.dart';
part 'attachments.dart';
part 'media.dart';
part 'media_gallery.dart';
part 'gallery_actions.dart';
part 'gallery_sheet.dart';
part 'gallery_grid.dart';
part 'gallery_locate.dart';
part 'memory.dart';
part 'file_symbol.dart';
part 'photo_stack.dart';

Color gray(int level) => Color.fromARGB(255, level, level, level);

extension Palette on BuildContext {
  bool get dark => Theme.of(this).brightness == Brightness.dark;
  Color get ink => gray(dark ? 239 : 24);
  Color get muted => gray(dark ? 178 : 103);
  Color get line => gray(dark ? 54 : 231);
  Color get panel => gray(dark ? 30 : 246);
  Color get paper => gray(dark ? 21 : 255);
  Color get surface => gray(dark ? 39 : 246);
  Color get contrasting => gray(dark ? 22 : 255);
  bool get compact {
    final size = MediaQuery.sizeOf(this);
    return size.width < 730 ||
        ((Theme.of(this).platform == TargetPlatform.android ||
                Theme.of(this).platform == TargetPlatform.iOS) &&
            size.shortestSide < 530);
  }
}

/// Keep text as Unicode. Apple platforms have a native color emoji cascade.
/// The custom bitmap face includes empty components for keycap ligatures
/// (0-9, # and *), so never put it in the iOS fallback chain.
abstract final class AppEmoji {
  static const family = 'AirSub Emoji';
  static const asset = 'assets/airsub-emoji.ttf';
  static bool get usesAppleSystem =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;
  static const fallback = [
    family,
    'Microsoft YaHei',
    'Noto Sans CJK SC',
    'sans-serif',
  ];

  static Future<void>? _loaded;

  static Future<void> prepare() async {
    if (usesAppleSystem || !(Platform.isWindows || Platform.isAndroid)) return;
    // Every independent Windows window has a separate Flutter engine.
    await (_loaded ??= _register());
  }

  static Future<void> _register() async {
    try {
      await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
    } catch (_) {
      // A failed optional font load must not prevent chat from starting.
      debugPrint('同频表情字体不可用，使用系统字体');
    }
  }
}

ThemeData makeTheme(bool dark) {
  final fg = gray(dark ? 237 : 24),
      bg = gray(dark ? 21 : 255),
      surface = gray(dark ? 35 : 255);
  final palette =
      ColorScheme.fromSeed(
        seedColor: Colors.grey,
        brightness: dark ? Brightness.dark : Brightness.light,
      ).copyWith(
        primary: fg,
        onPrimary: bg,
        surface: bg,
        onSurface: fg,
        secondary: fg,
        surfaceContainerHighest: gray(dark ? 58 : 230),
        surfaceContainerLow: surface,
        onSurfaceVariant: gray(dark ? 185 : 95),
        outline: gray(dark ? 105 : 170),
        outlineVariant: gray(dark ? 65 : 220),
        surfaceTint: Colors.transparent,
        secondaryContainer: fg,
        onSecondaryContainer: bg,
      );
  return ThemeData(
    useMaterial3: true,
    colorScheme: palette,
    scaffoldBackgroundColor: bg,
    // Keep a concrete primary text family before the keycap components in
    // the emoji fallback. Android's generic "Roboto" alias is not universal.
    fontFamily: AppEmoji.usesAppleSystem
        ? null
        : Platform.isWindows
        ? 'Microsoft YaHei UI'
        : 'sans-serif',
    fontFamilyFallback: AppEmoji.usesAppleSystem ? null : AppEmoji.fallback,
    dividerColor: gray(dark ? 54 : 231),
    iconTheme: IconThemeData(color: fg, size: 21),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: fg,
      selectionColor: gray(dark ? 85 : 206),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: surface,
      showDragHandle: true,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(11)),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(11),
        borderSide: BorderSide(color: fg),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(72, 40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      ),
    ),
  );
}

class AirSubApp extends StatefulWidget {
  const AirSubApp({super.key, required this.controller, this.autoStart = true});
  final TransferController controller;
  final bool autoStart;
  @override
  State<AirSubApp> createState() => _AirSubAppState();
}

class _AirSubAppState extends State<AirSubApp>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final shot = GlobalKey();
  late final progress = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 490),
  );
  // Android respects the earlier background opt-in. iOS tracks completion
  // independently and never offers the Android resident service.
  late bool _showGuide =
      widget.autoStart &&
      (Platform.isAndroid || widget.controller.ios) &&
      !widget.controller.loopback &&
      !widget.controller.permissionGuideCompleted;
  late Appearance mode = widget.controller.appearance;
  bool get dark => mode == Appearance.system
      ? WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark
      : mode == Appearance.dark;
  ui.Image? previous;
  Offset center = Offset.zero;
  bool changing = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.autoStart && widget.controller.desktop) {
      _ImageBudget.apply(parked: false);
    }
    if (widget.autoStart) unawaited(PlatformBridge.setTitleBar(dark));
    progress.addStatusListener((s) {
      if (s != AnimationStatus.completed || !mounted) return;
      final used = previous;
      setState(() => previous = null);
      WidgetsBinding.instance.addPostFrameCallback((_) => used?.dispose());
    });
  }

  @override
  void didChangePlatformBrightness() {
    if (mode != Appearance.system || !mounted) return;
    setState(() {});
    if (widget.autoStart) unawaited(PlatformBridge.setTitleBar(dark));
  }

  Future<void> switchMode(BuildContext from) async {
    if (changing) return;
    changing = true;
    final next = Appearance.values[(mode.index + 1) % Appearance.values.length];
    final nextDark = next == Appearance.system
        ? WidgetsBinding.instance.platformDispatcher.platformBrightness ==
              Brightness.dark
        : next == Appearance.dark;
    final box = from.findRenderObject() as RenderBox?;
    final boundary =
        shot.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    ui.Image? frame;
    if (boundary != null &&
        box != null &&
        nextDark != dark &&
        widget.controller.privateVisible?.call() != true &&
        !MediaQuery.disableAnimationsOf(from)) {
      center = box.localToGlobal(box.size.center(Offset.zero));
      try {
        final area = boundary.size.width * boundary.size.height;
        final limit = math.sqrt(2400000 / math.max(1.0, area));
        frame = await boundary.toImage(
          pixelRatio: math.min(
            limit,
            math.min(1.5, View.of(from).devicePixelRatio),
          ),
        );
      } catch (_) {
        frame = null;
      }
    }
    changing = false;
    if (!mounted) {
      frame?.dispose();
      return;
    }
    final old = previous;
    setState(() {
      mode = next;
      previous = frame;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());
    if (frame != null) {
      progress.forward(from: 0);
    } else {
      progress.stop();
    }
    widget.controller.setAppearance(next);
    if (widget.autoStart) unawaited(PlatformBridge.setTitleBar(dark));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    progress.dispose();
    previous?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final night = dark;
    final c = widget.controller;
    final home = _showGuide
        ? MobilePermissionGuide(
            ios: c.ios,
            onLocalNetworkRequested: c.findNearby,
            notifications: c.notifications,
            keepConnected: c.keepConnected,
            onFinish: (notify, keep) async {
              await c.completePermissionGuide(notify, keep);
              if (mounted) setState(() => _showGuide = false);
            },
          )
        : AirSubHome(controller: c, autoStart: widget.autoStart);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: '同频',
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: makeTheme(night),
      themeAnimationDuration: Duration.zero,
      builder: (context, child) => Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(
            key: shot,
            child: _RailMotion(
              frame: widget.controller.frame,
              child: widget.controller.frame.available
                  ? Overlay.wrap(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          WindowStrip(frame: widget.controller.frame),
                          Expanded(child: child!),
                        ],
                      ),
                    )
                  : child!,
            ),
          ),
          if (previous != null)
            IgnorePointer(
              child: AnimatedBuilder(
                animation: progress,
                builder: (context, _) => ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (rect) {
                    final radius = math.sqrt(
                      math.pow(math.max(center.dx, rect.width - center.dx), 2) +
                          math.pow(
                            math.max(center.dy, rect.height - center.dy),
                            2,
                          ),
                    );
                    final t = Curves.easeInOutCubic.transform(progress.value);
                    final edge = (night ? t : 1 - t) * (radius + 110);
                    return ui.Gradient.radial(
                      center,
                      edge + 1,
                      night
                          ? const [
                              Colors.transparent,
                              Colors.transparent,
                              Colors.black,
                            ]
                          : const [
                              Colors.black,
                              Colors.black,
                              Colors.transparent,
                            ],
                      [0, ((edge - 110) / (edge + 1)).clamp(0.0, 1.0), 1],
                    );
                  },
                  child: RawImage(image: previous, fit: BoxFit.fill),
                ),
              ),
            ),
        ],
      ),
      home: widget.controller.ios
          ? AnnotatedRegion<SystemUiOverlayStyle>(
              key: const ValueKey('ios-status-bar'),
              value: night
                  ? SystemUiOverlayStyle.light
                  : SystemUiOverlayStyle.dark,
              child: home,
            )
          : home,
    );
  }
}

class ThemeToggle extends StatelessWidget {
  const ThemeToggle(this.mode, {super.key});
  final Appearance mode;
  @override
  Widget build(BuildContext context) {
    const titles = ['跟随系统', '月之亮面', '月之暗面'];
    const icons = [
      Icons.desktop_windows_outlined,
      Icons.light_mode_outlined,
      Icons.dark_mode_outlined,
    ];
    final motion = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    return Tooltip(
      message: '切换到${titles[(mode.index + 1) % 3]}',
      child: OutlinedButton(
        onPressed: () => context
            .findAncestorStateOfType<_AirSubAppState>()
            ?.switchMode(context),
        style: OutlinedButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: gray(context.dark ? 46 : 255),
          foregroundColor: context.ink,
          side: BorderSide(color: gray(context.dark ? 72 : 219)),
          minimumSize: Size(98, context.compact ? 40 : 34),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        ),
        child: AnimatedSwitcher(
          duration: motion,
          switchInCurve: Curves.easeOutCubic,
          transitionBuilder: (child, anim) => FadeTransition(
            opacity: anim,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, .32),
                end: Offset.zero,
              ).animate(anim),
              child: child,
            ),
          ),
          child: Row(
            key: ValueKey(mode),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icons[mode.index], size: 16),
              const SizedBox(width: 6),
              Text(titles[mode.index], style: const TextStyle(fontSize: 12.5)),
            ],
          ),
        ),
      ),
    );
  }
}
