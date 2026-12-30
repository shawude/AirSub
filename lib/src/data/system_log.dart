import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipEncoder;
import 'package:path/path.dart' as p;

import 'app_version.dart';

part 'log_archive.dart';

/// This schema deliberately has no free-form message, user, URL, path,
/// exception text, stack trace, network address, credential or payload field.
enum LogEvent {
  start('应用启动'),
  stop('应用退出'),
  runtime('应用运行'),
  storage('本机存储'),
  networkPermission('局域网访问'),
  interfaces('网卡选择'),
  listen('局域网监听'),
  firewall('Windows 防火墙'),
  discovery('附近发现'),
  discoverPeer('发现设备'),
  qr('扫码连接'),
  manual('地址连接'),
  reconnect('重新连接'),
  incoming('接入请求'),
  session('会话连接'),
  send('发送'),
  receive('接收'),
  pickMedia('选择图片或视频'),
  pickFiles('选择文件'),
  pickAvatar('选择头像'),
  drop('拖入附件'),
  preview('附件预览'),
  save('另存为'),
  open('打开文件'),
  overflow('日志写入队列已满'),
  export('导出日志');

  const LogEvent(this.title);
  final String title;
}

enum LogLevel { info, warning, error }

enum LogCode {
  begin('开始'),
  ok('成功'),
  cancelled('已取消'),
  busy('操作进行中'),
  denied('权限不足'),
  timeout('超时'),
  refused('连接被拒绝'),
  unreachable('网络不可达'),
  interrupted('连接中断'),
  inUse('端口或文件占用'),
  inboundLocked('当前网络阻止所有入站连接'),
  blockRule('找到本程序的入站阻止规则'),
  allowRule('找到本程序的入站允许规则'),
  noAppRule('未找到当前程序的入站规则'),
  firewallOff('系统防火墙未开启'),
  unavailable('暂不可用'),
  handshake('安全连接失败'),
  identity('身份不匹配'),
  expired('配对码已失效'),
  invalid('格式无效'),
  missing('文件不存在'),
  noSpace('存储空间不足'),
  dropped('已跳过部分记录'),
  failed('未完成');

  const LogCode(this.title);
  final String title;

  static LogCode classify(Object? error) {
    if (error is TimeoutException) return timeout;
    if (error is HandshakeException || error is TlsException) return handshake;
    if (error is FormatException) return invalid;
    final code = nativeError(error);
    if (error is SocketException) {
      // Dart on Windows can surface Win32 codes (e.g. ERROR_CONNECTION_REFUSED
      // = 1225 from ConnectEx) as well as WSA and POSIX socket errors.
      return switch (code) {
        60 || 110 || 121 || 1460 || 10060 => timeout,
        61 || 111 || 1225 || 10061 => refused,
        51 || 65 || 101 || 113 || 1231 || 1232 || 10051 || 10065 => unreachable,
        48 || 98 || 10048 => inUse,
        1 || 5 || 13 || 10013 => denied,
        54 || 104 || 1236 || 10054 => interrupted,
        _ => failed,
      };
    }
    if (error is FileSystemException) {
      return switch (code) {
        2 || 3 => missing,
        5 || 13 => denied,
        32 || 33 => inUse,
        28 || 112 => noSpace,
        _ => failed,
      };
    }
    return failed;
  }

  static int? nativeError(Object? error) => switch (error) {
    SocketException() => error.osError?.errorCode,
    FileSystemException() => error.osError?.errorCode,
    OSError() => error.errorCode,
    _ => null,
  };
}

class LogEntry {
  const LogEntry(
    this.time,
    this.event,
    this.level,
    this.code,
    this.tray, {
    this.native,
    this.count,
    this.elapsedMs,
  });
  final DateTime time;
  final LogEvent event;
  final LogLevel level;
  final LogCode code;
  final bool tray;
  final int? native, count, elapsedMs;
  String get process => tray ? 'tray' : 'app';

  Map<String, Object> toJson() => {
    'at': time.toUtc().toIso8601String(),
    'level': level.name,
    'process': process,
    'event': event.name,
    'code': code.name,
    'osCode': ?native,
    'count': ?count,
    'elapsedMs': ?elapsedMs,
  };

  // Rebuild the allowlisted schema even when reading our own files. Never
  // concatenate an old file into an export or forward a corrupt record.
  static LogEntry? parse(String line) {
    try {
      final obj = jsonDecode(line) as Map<String, dynamic>;
      if (obj['process'] != 'app' && obj['process'] != 'tray') return null;
      final at = DateTime.parse(obj['at'] as String);
      if (!at.isUtc || at.toIso8601String() != obj['at']) return null;

      return LogEntry(
        at,
        LogEvent.values.byName(obj['event'] as String),
        LogLevel.values.byName(obj['level'] as String),
        LogCode.values.byName(obj['code'] as String),
        obj['process'] == 'tray',
        native: _number(obj['osCode'], signed: true),
        count: _number(obj['count']),
        elapsedMs: _number(obj['elapsedMs']),
      );
    } catch (_) {
      return null;
    }
  }

  static int? _number(Object? value, {bool signed = false}) =>
      value is int && value >= (signed ? -2147483648 : 0) && value <= 0xffffffff
      ? value
      : null;
}

/// Prefer recent failures when a burst outruns storage. Leave a visible
/// count in the log instead of silently losing the tail of the incident.
class _WriteBatch {
  static const limit = 256;
  final entries = <LogEntry>[];
  int dropped = 0;

  void add(LogEntry entry) {
    if (entries.length == limit) {
      dropped++;
      var index = entries.indexWhere((e) => e.level == LogLevel.info);
      if (index < 0 &&
          entry.level == LogLevel.info &&
          entry.event != LogEvent.stop) {
        return;
      }
      if (index < 0) {
        index = entries.indexWhere((e) => e.level == LogLevel.warning);
      }
      if (index < 0 && entry.level == LogLevel.warning) return;
      entries.removeAt(index < 0 ? 0 : index);
    }
    entries.add(entry);
  }

  Iterable<LogEntry> get records sync* {
    if (dropped > 0) {
      yield LogEntry(
        entries.first.time,
        LogEvent.overflow,
        LogLevel.warning,
        LogCode.dropped,
        entries.first.tray,
        count: dropped,
      );
    }
    yield* entries;
  }
}

/// Serial, bounded local diagnostics. Nothing here makes a network request.
/// Normal operation is append-only. The current and previous two UTC days
/// have independent size limits. The UI and tray hand over after flushing.
class SystemLog {
  SystemLog(
    this.home, {
    this.tray = false,
    this.memoryOnly = false,
    DateTime Function()? clock,
    this.dailyBytes = defaultDailyBytes,
  }) : _clock = clock ?? DateTime.now;

  static const version = appBuildVersion;
  static const days = 3;
  static const memoryLimit = 128;
  static const defaultDailyBytes = 256 * 1024;
  final Directory home;
  final bool tray;
  final int dailyBytes;
  final DateTime Function() _clock;
  final bool memoryOnly;
  final _recent = Queue<LogEntry>();
  final _repeated = <(LogEvent, LogCode), DateTime>{};
  late Future<void> _tail = Future.value();
  bool _started = false, _closed = false, _exporting = false;
  bool get exporting => _exporting;
  bool _volatile = false;
  bool get volatile => _volatile || memoryOnly;
  _WriteBatch? _pending;
  String? _activeDay;
  int _length = 0;
  void Function(LogEntry entry)? onProblem;

  Directory get _dir => Directory(p.join(home.path, 'diagnostics'));
  static final _pattern = RegExp(r'^events-\d{4}-\d{2}-\d{2}\.(log|jsonl)$');
  static String _date(DateTime date) =>
      date.toUtc().toIso8601String().substring(0, 10);
  static String _name(DateTime date) => 'events-${_date(date)}.log';
  static DateTime _start(DateTime now) =>
      DateTime.utc(now.year, now.month, now.day - (days - 1));

  Future<void> start() async {
    if (_started || _closed) return;
    _started = true;
    record(LogEvent.start);
    if (memoryOnly) return;
    await _cleanInterruptedExports();
    await flush();
  }

  Future<void> _cleanInterruptedExports() async {
    try {
      final outbox = Directory(p.join(home.path, 'outbox'));
      if (await FileSystemEntity.type(outbox.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return;
      }
      final stage = RegExp(r'^diagnostic-[A-Za-z0-9_-]+$');
      // Also retire interrupted exports made by the former text writer.
      final report = RegExp(r'^AirSub-log-\d{8}T\d{6}Z\.(zip|txt)$');
      await for (final folder in outbox.list(followLinks: false)) {
        if (folder is! Directory || !stage.hasMatch(p.basename(folder.path))) {
          continue;
        }
        await for (final file in folder.list(followLinks: false)) {
          if (file is File && report.hasMatch(p.basename(file.path))) {
            await file.delete();
          }
        }
        if (await folder.list(followLinks: false).isEmpty) {
          await folder.delete();
        }
      }
    } on FileSystemException {
      // Best effort; never make access to the chat store depend on this.
    }
  }

  void record(
    LogEvent event, {
    LogCode code = LogCode.ok,
    LogLevel level = LogLevel.info,
    int? native,
    int? count,
    int? elapsedMs,
    bool prompt = false,
    bool throttle = false,
  }) {
    if (_closed) return;
    final now = _clock().toUtc();
    if (throttle) {
      final key = (event, code);
      final last = _repeated[key];
      if (last != null &&
          !now.isBefore(last) &&
          now.difference(last) < const Duration(seconds: 30)) {
        return;
      }
      _repeated[key] = now;
    }
    final entry = LogEntry(
      now,
      event,
      level,
      code,
      tray,
      native: LogEntry._number(native, signed: true),
      count: LogEntry._number(count),
      elapsedMs: LogEntry._number(elapsedMs),
    );
    _recent.addLast(entry);
    if (_recent.length > memoryLimit) _recent.removeFirst();
    if (!memoryOnly) (_pending ??= _queueBatch()).add(entry);
    if (prompt) onProblem?.call(entry);
  }

  _WriteBatch _queueBatch() {
    final batch = _WriteBatch();
    _tail = _tail.then((_) async {
      if (identical(_pending, batch)) _pending = null;
      try {
        final data = BytesBuilder(copy: false);
        DateTime? day;
        for (final entry in batch.records) {
          final bytes = utf8.encode('${jsonEncode(entry)}\n');
          if (bytes.length > dailyBytes) throw const FileSystemException();
          if (day != null &&
              (_name(day) != _name(entry.time) ||
                  data.length + bytes.length > dailyBytes)) {
            await _append(day, data.takeBytes());
          }
          day = entry.time;
          data.add(bytes);
        }
        if (day != null) await _append(day, data.takeBytes());
      } catch (_) {
        // A full disk or a read-only profile must not break chat or
        // recursively attempt to log an I/O failure.
        _volatile = true;
        _activeDay = null;
      }
    });
    return batch;
  }

  LogCode failure(
    LogEvent event,
    Object? error, {
    LogCode? code,
    int? native,
    int? elapsedMs,
    bool warning = false,
    bool prompt = false,
    bool throttle = false,
  }) {
    final cause = code ?? LogCode.classify(error);
    record(
      event,
      level: warning ? LogLevel.warning : LogLevel.error,
      code: cause,
      native: native ?? LogCode.nativeError(error),
      elapsedMs: elapsedMs,
      prompt: prompt,
      throttle: throttle,
    );
    return cause;
  }

  Future<void> _ensureDirectory() async {
    final type = await FileSystemEntity.type(_dir.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      await _dir.create(recursive: true);
    } else if (type != FileSystemEntityType.directory) {
      throw const FileSystemException();
    }
  }

  Future<List<File>> _files(DateTime now, {bool clear = false}) async {
    await _ensureDirectory();
    final known = {
      for (var i = 0; i < days; ++i) _name(now.subtract(Duration(days: i))),
    };
    final current = <File>[];
    final files = _dir.list(followLinks: false).where((f) => f is File);
    for (final file in (await files.toList()).cast<File>()) {
      final name = p.basename(file.path);
      if (!_pattern.hasMatch(name)) continue;
      final target = p.setExtension(name, '.log');
      if (clear ||
          !known.contains(target) ||
          await file.length() > dailyBytes) {
        await file.delete();
      } else if (name != target &&
          await FileSystemEntity.type(
                p.join(_dir.path, target),
                followLinks: false,
              ) ==
              FileSystemEntityType.notFound) {
        // Earlier builds wrote the same line format under .jsonl. Never
        // replace another log (or link) that is already present.
        current.add(await file.rename(p.join(_dir.path, target)));
      } else {
        current.add(file);
      }
    }
    return current..sort((a, b) => a.path.compareTo(b.path));
  }

  Future<List<LogEntry>> _read(File file) async {
    final bytes = await file
        .openRead(0, dailyBytes)
        .fold<BytesBuilder>(
          BytesBuilder(copy: false),
          (data, chunk) => data..add(chunk),
        );
    return _parseBytes(bytes.takeBytes());
  }

  static Future<List<LogEntry>> _parseBytes(Uint8List bytes) async {
    if (bytes.length > 32 * 1024) return Isolate.run(() => _decode(bytes));
    return _decode(bytes);
  }

  static List<LogEntry> _decode(Uint8List bytes) {
    final lines = utf8.decode(bytes, allowMalformed: true).split('\n');
    return [
      for (final line in lines)
        if (line.isNotEmpty && line.length <= 512) ?LogEntry.parse(line),
    ];
  }

  Future<void> _append(DateTime day, Uint8List bytes) async {
    final name = _name(day);
    final file = File(p.join(_dir.path, name));
    var separator = false;
    if (_activeDay != name) {
      final current = await _files(day);
      _length = current.any((f) => f.path == file.path)
          ? await file.length()
          : 0;
      // A crash may have left a partial line. Isolate it from the first
      // valid event of the next run, so a broken row cannot hide startup.
      if (_length > 0) {
        final last = await file.openRead(_length - 1, _length).first;
        separator = last.single != 10;
      }
      _activeDay = name;
    }
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw const FileSystemException();
    }
    if (_length + bytes.length + (separator ? 1 : 0) > dailyBytes &&
        type == FileSystemEntityType.file) {
      final records = await _read(file);
      final retained = records.skip((records.length + 1) ~/ 2);
      final head = utf8.encode(
        retained.map((r) => '${jsonEncode(r)}\n').join(),
      );
      final keep = head.length + bytes.length <= dailyBytes
          ? head
          : const <int>[];
      await file.writeAsBytes([...keep, ...bytes]);
      _length = keep.length + bytes.length;
      return;
    }
    if (separator) bytes = Uint8List.fromList([10, ...bytes]);
    await file.writeAsBytes(bytes, mode: FileMode.append);
    _length += bytes.length;
  }

  Future<void> flush() {
    if (memoryOnly) return Future.value();
    // Seal the current batch. Events recorded after this boundary belong to
    // a later operation and must never enter an earlier snapshot or clear.
    _pending = null;
    return _tail;
  }

  Future<List<LogEntry>> snapshot() async {
    final result = <LogEntry>[];
    final now = _clock().toUtc();
    final recent = _recent.toList();
    if (memoryOnly) {
      result.addAll(recent);
    } else {
      await (_tail = flush().then((_) async {
        if (_volatile) return;
        try {
          for (final file in await _files(now)) {
            result.addAll(await _read(file));
          }
        } catch (_) {
          _volatile = true;
          result.clear();
        }
      }));
      if (_volatile) result.addAll(recent);
    }
    final start = _start(now);
    final end = start.add(const Duration(days: days));
    return result
        .where((r) => !r.time.isBefore(start) && r.time.isBefore(end))
        .toList();
  }

  Future<void> clear() async {
    if (_exporting) throw StateError('Export in progress');
    _recent.clear();
    _repeated.clear();
    if (memoryOnly) return;
    var failed = false;
    await (_tail = flush().then((_) async {
      _activeDay = null;
      try {
        await _files(_clock().toUtc(), clear: true);
        _volatile = false;
      } catch (_) {
        failed = true;
      }
    }));
    if (failed) throw const FileSystemException('无法清空系统日志');
  }

  /// The existing Android and iOS document pickers accept only application
  /// inbox/outbox files. This private copy never enters the chat queue.
  Future<bool> export(
    Future<bool> Function(File file, String name) save,
  ) async {
    if (_exporting || _closed) return false;
    _exporting = true;
    Directory? scratch;
    File? file;
    var staged = false;
    try {
      final entries = await snapshot();
      if (entries.isEmpty) return false;
      final archive = _LogArchive(entries, _clock().toUtc(), volatile);
      final outbox = Directory(p.join(home.path, 'outbox'));
      await outbox.create(recursive: true);
      if (await FileSystemEntity.type(outbox.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const FileSystemException();
      }
      scratch = await outbox.createTemp('diagnostic-');
      file = File(p.join(scratch.path, archive.name));
      await file.writeAsBytes(await archive.encode(), flush: true);
      staged = true;
      return await save(file, archive.name);
    } catch (error) {
      // The platform bridge already records picker outcomes with native codes.
      if (!staged) failure(LogEvent.export, error);
      rethrow;
    } finally {
      try {
        if (file != null && await file.exists()) await file.delete();
        if (scratch != null && await scratch.exists()) await scratch.delete();
      } on FileSystemException {
        // A platform picker can briefly retain a handle. Startup prunes these.
      }
      _exporting = false;
    }
  }

  Future<void> close() async {
    if (!_closed) {
      record(LogEvent.stop);
      _closed = true;
      onProblem = null;
    }
    await flush();
  }
}
