part of 'app.dart';

/// A display-only, reversible mapping of the existing six digits. Keep this
/// order stable across clients, including leading zeroes and repeated items.
class PairingComparison extends StatefulWidget {
  const PairingComparison({super.key, required this.code});
  final String code;

  @override
  State<PairingComparison> createState() => _PairingComparisonState();
}

class _PairingComparisonState extends State<PairingComparison> {
  static const _symbols = [
    ('🌙', '月亮'),
    ('🍎', '苹果'),
    ('🐼', '熊猫'),
    ('🚗', '汽车'),
    ('🎸', '吉他'),
    ('🚀', '火箭'),
    ('🍌', '香蕉'),
    ('🐢', '乌龟'),
    ('🎈', '气球'),
    ('🍉', '西瓜'),
  ];
  bool _legacy = false;

  @override
  void didUpdateWidget(PairingComparison oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code) _legacy = false;
  }

  @override
  Widget build(BuildContext context) {
    final items = [
      for (final digit in widget.code.codeUnits) _symbols[digit - 0x30],
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          key: const ValueKey('pairing-comparison'),
          excludeSemantics: true,
          label: _legacy
              ? '数字配对码，${widget.code.split('').join('，')}'
              : '配对码，从左到右，${items.map((e) => e.$2).join('，')}',
          child: _legacy
              ? FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    widget.code,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(
                      fontSize: 36,
                      letterSpacing: 7,
                      fontWeight: FontWeight.w600,
                      fontFeatures: [ui.FontFeature.tabularFigures()],
                    ),
                  ),
                )
              : Row(
                  textDirection: TextDirection.ltr,
                  children: [
                    for (final (symbol, _) in items)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: Image.asset(
                            'assets/pairing-${symbol.runes.single.toRadixString(16)}.png',
                            height: 42,
                            width: 42,
                            fit: BoxFit.contain,
                            filterQuality: FilterQuality.high,
                            excludeFromSemantics: true,
                            // Keep an incomplete development build usable.
                            errorBuilder: (_, _, _) => FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                symbol,
                                style: const TextStyle(fontSize: 36),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 14),
        Text(
          _legacy ? '请确认两台设备上的数字一致' : '请从左到右核对，六个表情和顺序都要一致。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14, height: 1.55, color: context.muted),
        ),
        TextButton(
          key: const ValueKey('pairing-toggle-code'),
          onPressed: () => setState(() => _legacy = !_legacy),
          child: Text(_legacy ? '改用表情核对' : '与旧版设备核对数字'),
        ),
      ],
    );
  }
}
