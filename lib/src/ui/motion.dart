part of 'app.dart';

Duration _duration(BuildContext context, int ms) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : Duration(milliseconds: ms);

/// One progress value drives the client area and the custom frame. The
/// sidebar always lays out at its final width, then slides under the clip.
class _RailMotion extends StatelessWidget {
  const _RailMotion({required this.frame, required this.child});
  final WindowFrame frame;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: frame,
      child: child,
      builder: (context, body) {
        final end = frame.collapsed ? 0.0 : 1.0;
        return TweenAnimationBuilder<double>(
          tween: Tween(begin: end, end: end),
          duration: _duration(context, 235),
          curve: Curves.easeInOutCubic,
          child: body,
          builder: (ctx, value, content) =>
              _RailScope(value: value, child: content!),
        );
      },
    );
  }
}

class _RailScope extends InheritedWidget {
  const _RailScope({required this.value, required super.child});
  final double value;
  static double of(BuildContext context) {
    final stage = context.dependOnInheritedWidgetOfExactType<_RailScope>();
    return context.compact ? 0.0 : stage?.value ?? 1.0;
  }

  @override
  bool updateShouldNotify(_RailScope oldWidget) => oldWidget.value != value;
}

/// Single live subtree. A second copy of an editor, global key or scroll
/// controller during a route change would retarget focus and keyboard input.
class _Arrival extends StatefulWidget {
  const _Arrival({
    super.key,
    required this.phase,
    required this.child,
    this.enter = false,
    this.offset = const Offset(0, 7),
    this.grow = false,
    this.millis = 175,
  });
  final Object phase;
  final Widget child;
  final bool enter, grow;
  final Offset offset;
  final int millis;
  @override
  State<_Arrival> createState() => _ArrivalState();
}

class _ArrivalState extends State<_Arrival>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, value: 1);
  late final _ease = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
  );
  bool _first = true;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else if (_first && widget.enter) {
      _play();
    }
    _first = false;
  }

  void _play() {
    _controller.duration = Duration(milliseconds: widget.millis);
    _controller.forward(from: 0);
  }

  @override
  void didUpdateWidget(_Arrival oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.phase != oldWidget.phase &&
        !MediaQuery.disableAnimationsOf(context)) {
      _play();
    }
  }

  @override
  void dispose() {
    _ease.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget result = AnimatedBuilder(
      animation: _ease,
      child: widget.child,
      builder: (ctx, child) {
        return Transform.translate(
          offset: widget.offset * (1 - _ease.value),
          child: Opacity(
            opacity: .20 + .8 * _ease.value,
            child: widget.grow
                ? Transform.scale(
                    scale: .93 + .07 * _ease.value,
                    alignment: widget.offset.dx > 0
                        ? Alignment.bottomRight
                        : Alignment.bottomLeft,
                    child: child,
                  )
                : child,
          ),
        );
      },
    );
    if (widget.grow) {
      result = SizeTransition(
        sizeFactor: _ease,
        alignment: Alignment.bottomCenter,
        child: result,
      );
    }
    return result;
  }
}

/// Reserve the row and lift the outgoing bubble on the same timeline. An
/// acknowledgement can replace its metadata without restarting the flight.
class _Outgoing extends StatefulWidget {
  const _Outgoing({super.key, required this.enter, required this.child});
  final bool enter;
  final Widget child;

  @override
  State<_Outgoing> createState() => _OutgoingState();
}

class _OutgoingState extends State<_Outgoing>
    with SingleTickerProviderStateMixin {
  AnimationController? _clock;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.disableAnimationsOf(context);
    if (!_initialized && widget.enter && !still) {
      _clock = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 330),
      )..forward();
    } else if (still) {
      _clock?.value = 1;
    }
    _initialized = true;
  }

  @override
  void dispose() {
    _clock?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final clock = _clock;
    if (clock == null) return widget.child;
    return SizeTransition(
      alignment: Alignment.bottomCenter,
      sizeFactor: clock.drive(
        CurveTween(
          curve: const Interval(0, .88, curve: Cubic(.18, .72, .22, 1)),
        ),
      ),
      child: _SendTimeline(clock: clock.view, child: widget.child),
    );
  }
}

class _SendTimeline extends InheritedWidget {
  const _SendTimeline({required this.clock, required super.child});
  final Animation<double> clock;

  @override
  bool updateShouldNotify(_SendTimeline oldWidget) => oldWidget.clock != clock;
}

/// The profile and timestamp stay aligned while the bubble settles. Only
/// transforms and opacity change; text and textures are not rebuilt per frame.
class _SendPart extends StatelessWidget {
  const _SendPart({required this.child, this.bubble = false});
  final Widget child;
  final bool bubble;
  @override
  Widget build(BuildContext context) {
    final clock = context
        .dependOnInheritedWidgetOfExactType<_SendTimeline>()
        ?.clock;
    if (clock == null) return child;
    final narrow = context.compact;
    return AnimatedBuilder(
      animation: clock,
      child: child,
      builder: (_, content) {
        final t = clock.value;
        if (!bubble) {
          final a = const Interval(
            .21,
            .92,
            curve: Curves.easeOutCubic,
          ).transform(t);
          return Transform.translate(
            offset: Offset(0, 6 * (1 - a)),
            child: Opacity(opacity: a, child: content),
          );
        }
        final lift = const Cubic(.18, .87, .24, 1).transform(t);
        final spring = Curves.easeOutBack.transform(t);
        final alpha = const Interval(
          0,
          .50,
          curve: Curves.easeOut,
        ).transform(t);
        return Transform.translate(
          offset: Offset(
            (narrow ? 7 : 12) * (1 - lift),
            (narrow ? 23 : 30) * (1 - spring),
          ),
          child: Transform.scale(
            alignment: Alignment.bottomRight,
            scale: .9 + .1 * spring,
            child: Opacity(opacity: alpha, child: content),
          ),
        );
      },
    );
  }
}

/// Optional rows slide closed with their previous content. Never animate the
/// identity of a file by its percentage or recreate an input while hiding it.
class _Band extends StatefulWidget {
  const _Band({required this.child, this.fromTop = true});
  final Widget? child;
  final bool fromTop;
  @override
  State<_Band> createState() => _BandState();
}

class _BandState extends State<_Band> {
  Widget? _last;
  @override
  Widget build(BuildContext context) {
    final open = widget.child != null;
    final end = open ? 1.0 : 0.0;
    if (open) _last = widget.child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: end, end: end),
      curve: Curves.easeOutCubic,
      duration: _duration(context, 180),
      child: _last,
      onEnd: () {
        if (mounted && widget.child == null && _last != null) {
          setState(() => _last = null);
        }
      },
      builder: (ctx, t, child) {
        if (child == null || t == 0 && !open) return const SizedBox.shrink();
        return IgnorePointer(
          ignoring: !open,
          child: ExcludeFocus(
            excluding: !open,
            child: ClipRect(
              child: Align(
                heightFactor: t,
                alignment: widget.fromTop
                    ? Alignment.bottomCenter
                    : Alignment.topCenter,
                child: Opacity(opacity: t, child: child),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Meter extends StatelessWidget {
  const _Meter({super.key, required this.bytes, required this.total});
  final int bytes, total;
  @override
  Widget build(BuildContext context) {
    if (total == 0) return const LinearProgressIndicator();
    final target = (bytes / total).clamp(0.0, 1.0);
    return TweenAnimationBuilder<double>(
      duration: _duration(context, 105),
      curve: Curves.easeOut,
      tween: Tween(begin: target, end: target),
      builder: (_, value, _) => LinearProgressIndicator(value: value),
    );
  }
}

class _ImeBar extends StatelessWidget {
  const _ImeBar({required this.fraction, required this.child});
  final double fraction;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    if (fraction == 0) return const SizedBox.shrink();
    return IgnorePointer(
      ignoring: fraction < 1,
      child: ClipRect(
        child: Align(
          heightFactor: fraction,
          alignment: Alignment.topCenter,
          child: Opacity(opacity: fraction, child: child),
        ),
      ),
    );
  }
}

/// Fast sends are normally acknowledged during the entry animation. Only
/// reserve space for a cancel button if the transfer is still in progress.
class _TransferAction extends StatefulWidget {
  const _TransferAction({
    required this.entry,
    required this.controller,
    this.overlay = false,
    this.small = false,
  });
  final bool overlay, small;
  final Entry entry;
  final TransferController controller;
  @override
  State<_TransferAction> createState() => _TransferActionState();
}

class _TransferActionState extends State<_TransferAction> {
  Timer? _delay;
  bool _showCancel = false;

  void _update() {
    if (!widget.entry.active) {
      _delay?.cancel();
      _delay = null;
      _showCancel = false;
    } else if (!widget.controller.link.online) {
      _delay?.cancel();
      _delay = null;
      _showCancel = true;
    } else if (!_showCancel) {
      _delay ??= Timer(const Duration(milliseconds: 350), () {
        _delay = null;
        if (mounted && widget.entry.active) setState(() => _showCancel = true);
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _update();
  }

  @override
  void didUpdateWidget(_TransferAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  @override
  void dispose() {
    _delay?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.entry;
    final retry =
        m.delivery == Delivery.failed || m.delivery == Delivery.cancelled;
    if (!retry && !_showCancel) return const SizedBox.shrink();
    final side = widget.small
        ? 24.0
        : context.compact
        ? 36.0
        : 32.0;
    return _Arrival(
      phase: retry,
      enter: true,
      millis: 135,
      offset: const Offset(0, 2),
      child: IconButton(
        key: ValueKey('transfer-action-${m.id}'),
        tooltip: retry ? '重试' : '取消发送',
        onPressed: () =>
            retry ? widget.controller.retry(m) : widget.controller.cancel(m),
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
          foregroundColor: widget.overlay ? Colors.white : context.ink,
          backgroundColor: widget.overlay
              ? const Color(0x97000000)
              : context.ink.withValues(alpha: .065),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          minimumSize: Size.square(side),
          maximumSize: Size.square(side),
        ),
        icon: Icon(
          retry ? Icons.refresh_rounded : Icons.close_rounded,
          size: widget.small ? 15 : 18,
        ),
      ),
    );
  }
}
