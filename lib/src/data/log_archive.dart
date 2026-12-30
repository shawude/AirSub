part of 'system_log.dart';

/// Only a validated snapshot crosses into the encoder. Never archive files
/// from the data directory, even when they look like earlier event logs.
class _LogArchive {
  const _LogArchive(this.entries, this.exportedAt, this.memory);

  final List<LogEntry> entries;
  final DateTime exportedAt;
  final bool memory;

  String get name {
    final stamp = exportedAt
        .toIso8601String()
        .substring(0, 19)
        .replaceAll(RegExp('[-:]'), '');
    return 'AirSub-log-${stamp}Z.zip';
  }

  Future<Uint8List> encode() => Isolate.run(_encode, debugName: 'log-export');

  Uint8List _encode() {
    final levels = {for (final level in LogLevel.values) level.name: 0};
    var first = entries.first.time;
    var last = first;
    final events = StringBuffer();
    final lines = StringBuffer();
    for (final entry in entries) {
      if (entry.time.isBefore(first)) first = entry.time;
      if (entry.time.isAfter(last)) last = entry.time;
      levels[entry.level.name] = levels[entry.level.name]! + 1;
      events.writeln(jsonEncode(entry));
      lines.writeln(
        [
          entry.time.toIso8601String(),
          '[${entry.level.name.toUpperCase()}]',
          '[${entry.process}]',
          '${entry.event.title} · ${entry.code.title}',
          if (entry.native case final n?) '系统码=$n',
          if (entry.count case final n?) '数量=$n',
          if (entry.elapsedMs case final n?) '耗时=$n ms',
        ].join(' '),
      );
    }

    final platform = Platform.operatingSystem;
    final abi = Abi.current().toString();
    final manifest = {
      'schema': 'airsub.log.v1',
      'app': SystemLog.version,
      'platform': platform,
      'abi': abi,
      'exportedAt': exportedAt.toIso8601String(),
      'source': memory ? 'memory' : 'disk',
      'firstAt': first.toIso8601String(),
      'lastAt': last.toIso8601String(),
      'entries': entries.length,
      'levels': levels,
    };
    const pretty = JsonEncoder.withIndent('  ');
    final report = StringBuffer()
      ..writeln('同频 AirSub 运行日志  v${SystemLog.version}')
      ..writeln('平台  $platform ($abi)')
      ..writeln('导出时间  ${exportedAt.toIso8601String()}')
      ..writeln('时间范围  ${first.toIso8601String()} 至 ${last.toIso8601String()}')
      ..writeln('来源  ${memory ? '本次运行的内存记录' : '本机保留的运行记录'}')
      ..writeln(
        '共 ${entries.length} 条  信息 ${levels['info']}  '
        '提醒 ${levels['warning']}  异常 ${levels['error']}',
      )
      ..writeln()
      ..writeln('时间 (UTC)  [级别]  [进程]  事件 · 结果  附加信息')
      ..write(lines);
    final archive = Archive()
      ..addFile(
        ArchiveFile.string('manifest.json', '${pretty.convert(manifest)}\n'),
      )
      ..addFile(ArchiveFile.string('events.log', events.toString()))
      ..addFile(ArchiveFile.string('report.log', report.toString()));
    return ZipEncoder().encodeBytes(archive, level: 6, modified: exportedAt);
  }
}
