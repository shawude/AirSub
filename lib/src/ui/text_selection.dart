part of 'app.dart';

/// Each ordinary message is its own selection boundary. Flutter handles word
/// boundaries, graphemes, bidirectional text, touch handles and Ctrl+C.
class _MessageText extends StatefulWidget {
  const _MessageText({
    super.key,
    required this.home,
    required this.entry,
    required this.child,
  });
  final _Home home;
  final Entry entry;
  final Widget child;

  @override
  State<_MessageText> createState() => _MessageTextState();
}

class _MessageTextState extends State<_MessageText> {
  final _area = GlobalKey<SelectionAreaState>();
  final _focus = FocusNode(skipTraversal: true);
  String? _selection;
  PointerDownEvent? _press;
  Offset? _lastTap;
  Offset? _secondary;
  Timer? _expires;

  @override
  void dispose() {
    _expires?.cancel();
    _focus.dispose();
    super.dispose();
  }

  void _dismiss() {
    _lastTap = null;
    if (!_focus.hasFocus && _selection == null) return;
    final region = _area.currentState?.selectableRegion;
    region?.hideToolbar();
    region?.clearSelection();
    _focus.unfocus();
  }

  void _down(PointerDownEvent event) {
    _secondary = event.buttons == kSecondaryMouseButton ? event.position : null;
    _press = event.buttons == kPrimaryMouseButton ? event : null;
    if (_press == null) _lastTap = null;
  }

  void _up(PointerUpEvent event) {
    final down = _press;
    _press = null;
    if (down == null ||
        event.pointer != down.pointer ||
        event.timeStamp - down.timeStamp > kDoubleTapTimeout ||
        (event.position - down.position).distance > 8) {
      _lastTap = null;
      return;
    }
    final first = _lastTap;
    _expires?.cancel();
    if (first == null ||
        (event.position - first).distance > math.min(kDoubleTapSlop, 24)) {
      _lastTap = event.position;
      _expires = Timer(kDoubleTapTimeout, () => _lastTap = null);
      return;
    }
    _lastTap = null;
    // Let the standard tap-and-drag recognizer finish selecting a word. A
    // separate double-tap recognizer would delay or steal a mouse drag.
    scheduleMicrotask(() {
      if (!mounted || widget.home.selecting) return;
      _area.currentState?.selectableRegion.selectAll(
        widget.home.c.desktop
            ? SelectionChangedCause.doubleTap
            : SelectionChangedCause.toolbar,
      );
    });
  }

  Widget _contextMenu(BuildContext context, SelectableRegionState region) {
    final home = widget.home, entry = widget.entry;
    if (!mounted ||
        !home.mounted ||
        entry.ephemeral ||
        !home.c.messages.contains(entry)) {
      return const SizedBox.shrink();
    }
    final selection = _selection;
    final actions = home.messageActions(entry, selection: selection);
    void choose([String? action]) {
      if (!mounted || !region.mounted) return;
      region.hideToolbar();
      if (action == 'allText') {
        region.selectAll(
          home.c.desktop
              ? SelectionChangedCause.doubleTap
              : SelectionChangedCause.toolbar,
        );
        return;
      }
      region.clearSelection();
      if (action != null) {
        unawaited(home.performAction(entry, action, selection: selection));
      }
    }

    final anchor = home._anchorFor(entry, null);
    if (home._windows) {
      return _DesktopMenuPanel(
        at: _secondary ?? anchor.center,
        items: actions,
        choose: choose,
      );
    }
    return _BubblePanel(
      anchor: anchor,
      mine: entry.mine,
      items: actions,
      choose: choose,
      autofocus: false,
    );
  }

  @override
  Widget build(BuildContext context) => TapRegion(
    // Flutter places the handles and menu in this same tap group. Tapping
    // them must not clear the selection before their action is delivered.
    groupId: SelectableRegion,
    onTapOutside: (_) => _dismiss(),
    child: Listener(
      onPointerDown: _down,
      onPointerCancel: (_) {
        _press = null;
        _lastTap = null;
      },
      onPointerUp: _up,
      child: SelectionArea(
        focusNode: _focus,
        key: _area,
        onSelectionChanged: (value) => _selection = value?.plainText,
        contextMenuBuilder: _contextMenu,
        child: DefaultSelectionStyle(
          selectionColor: const Color(0x70448eff),
          child: widget.child,
        ),
      ),
    ),
  );
}
