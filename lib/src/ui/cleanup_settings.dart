part of 'app.dart';

class _CleanupPicker extends StatefulWidget {
  const _CleanupPicker(this.initial, this.scheduled, this.desktop);
  final int initial;
  final DateTime? scheduled;
  final bool desktop;
  @override
  State<_CleanupPicker> createState() => _CleanupPickerState();
}

class _CleanupPickerState extends State<_CleanupPicker> {
  static const presets = [0, 7, 10, 20];
  late int _choice = presets.contains(widget.initial) ? widget.initial : -1;
  late final TextEditingController _custom = TextEditingController(
    text: _choice < 0 ? widget.initial.toString() : '',
  );
  final _opened = DateTime.now();

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final value = _choice < 0 ? int.tryParse(_custom.text) : _choice;
    final valid = value != null && value <= 365 && (_choice == 0 || value > 0);
    final next = valid && value > 0
        ? (value == widget.initial && widget.scheduled != null
              ? widget.scheduled
              : LocalRetention.nextDate(_opened, value))
        : null;
    final hint = TextStyle(fontSize: 12.5, height: 1.6, color: context.muted);
    return AlertDialog(
      key: const ValueKey('cleanup-picker'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      title: const Text(
        '定期清空本机数据',
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
      ),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 355,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '到期会清空本机系统日志和所有会话，包括最近的消息、草稿、待发项、收藏、剪贴板和应用内附件。',
                style: hint,
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 6,
                runSpacing: 3,
                children: [
                  for (final n in [...presets, -1])
                    ChoiceChip(
                      key: ValueKey('cleanup-option-$n'),
                      selected: _choice == n,
                      showCheckmark: false,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 5,
                      ),
                      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                      label: Text(
                        n == 0
                            ? '关闭'
                            : n < 0
                            ? '自定义'
                            : '$n 天',
                        style: TextStyle(
                          fontSize: 13,
                          color: _choice == n
                              ? context.contrasting
                              : context.ink,
                        ),
                      ),
                      selectedColor: context.ink,
                      onSelected: (_) => setState(() => _choice = n),
                    ),
                ],
              ),
              if (_choice < 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextField(
                    key: const ValueKey('cleanup-days'),
                    controller: _custom,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(3),
                    ],
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: '每隔',
                      suffixText: '天',
                      hintText: '1 至 365',
                      errorText: !valid && _custom.text.isNotEmpty
                          ? '请输入 1 至 365 的整数'
                          : null,
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              if (next != null) ...[
                Text(
                  '下次清空  ${fullTimestamp(next).substring(0, 16)}',
                  key: const ValueKey('next-cleanup'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 6),
                Text('未运行时下次启动补清，传输期间会等到结束。清空后不能撤销。', style: hint),
                const SizedBox(height: 8),
              ],
              Text(
                widget.desktop
                    ? '保留配对、昵称、头像、设置及下载目录中的文件。其他设备不受影响。'
                    : '保留配对、昵称、头像、设置及另存到应用外的文件。其他设备不受影响。',
                style: hint,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('cleanup-confirm'),
          onPressed: valid ? () => Navigator.pop(context, value) : null,
          child: const Text('完成'),
        ),
      ],
    );
  }
}
