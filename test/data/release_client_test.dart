import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:airsub/src/data/release_client.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _latest = 'https://api.github.com/repos/shawude/AirSub/releases/latest';
const _prefix = 'https://github.com/shawude/AirSub/releases/download/v0.2.10/';
const _exe = 'AirSub-v0.2.10-windows-x64.exe';
const _apk = 'AirSub-v0.2.10-android-arm64-v8a-test.apk';
const _manifest = 'SHA256SUMS.txt';
final _payload = utf8.encode('AirSub test fixture');
final _hash = sha256.convert(_payload).toString();

class _Headers extends Fake implements HttpHeaders {
  _Headers([this.location]);
  final String? location;
  @override
  String? value(String name) =>
      name == HttpHeaders.locationHeader ? location : null;
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class _Response extends Fake implements HttpClientResponse {
  _Response({
    this.statusCode = 200,
    this.contentLength = -1,
    String? location,
    Stream<List<int>>? stream,
  }) : headers = _Headers(location),
       _stream = stream ?? const Stream.empty();
  factory _Response.data(List<int> bytes) =>
      _Response(contentLength: bytes.length, stream: Stream.value(bytes));
  factory _Response.json(Object data) =>
      _Response.data(utf8.encode(jsonEncode(data)));
  @override
  final int statusCode;
  @override
  final int contentLength;
  @override
  final HttpHeaders headers;
  final Stream<List<int>> _stream;
  @override
  bool get isRedirect => statusCode == 302;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}

typedef _Send = FutureOr<_Response> Function(Uri url);

class _Outgoing extends Fake implements HttpClientRequest {
  _Outgoing(this.uri, this.send);
  @override
  final Uri uri;
  final _Send send;
  @override
  final HttpHeaders headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  Future<HttpClientResponse> close() async {
    if (followRedirects) throw StateError('Unexpected automatic redirect');
    return send(uri);
  }
}

class _Client extends Fake implements HttpClient {
  _Client(this.send);
  final _Send send;
  @override
  Duration? connectionTimeout;
  @override
  String? userAgent;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _Outgoing(url, send);
  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _asset(String name, {int? size, String? digest}) => {
  'name': name,
  'state': 'uploaded',
  'browser_download_url': '$_prefix$name',
  'size': size ?? _payload.length,
  'digest': digest,
};

Map<String, dynamic> _release({
  String tag = 'v0.2.10',
  List<Object> assets = const [],
}) => {
  'tag_name': tag,
  'draft': false,
  'prerelease': false,
  'body': '  新增群聊\n修复断线  ',
  'assets': assets,
};

Matcher _failure(ReleaseFailure failure) =>
    isA<ReleaseException>().having((e) => e.failure, 'failure', failure);

/// Use a Windows junction so link tests do not require administrator rights
/// or a machine-wide Developer Mode setting.
Future<Link> _directoryLink(String path, Directory target) async {
  if (!Platform.isWindows) return Link(path).create(target.path);
  final result = await Process.run(
    'powershell.exe',
    [
      '-NoProfile',
      '-NonInteractive',
      '-WindowStyle',
      'Hidden',
      '-Command',
      r'New-Item -ItemType Junction -Path $env:TEST_LINK -Target $env:TEST_TARGET -ErrorAction Stop',
    ],
    environment: {'TEST_LINK': path, 'TEST_TARGET': target.path},
  );
  if (result.exitCode != 0) throw StateError('Cannot create test junction');
  return Link(path);
}

void main() {
  late Directory temp, cache;
  late ReleaseClient client;
  late List<Uri> requests;
  late _Send handler;

  ReleaseClient build(UpdatePlatform platform) => ReleaseClient(
    platform: platform,
    cacheRoot: () async => cache,
    createClient: () => _Client((uri) {
      requests.add(uri);
      return handler(uri);
    }),
  );

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('airsub-release-test-');
    cache = Directory(p.join(temp.path, 'airsub-updates'));
    requests = [];
    client = build(UpdatePlatform.windowsX64);
  });
  tearDown(() async => temp.delete(recursive: true));

  Future<AppRelease> getRelease({
    String? digest,
    String? fallback,
    int? size,
  }) async {
    handler = (_) => _Response.json(
      _release(
        assets: [
          _asset(_exe, size: size, digest: digest),
          if (fallback != null) _asset(fallback, size: 200),
        ],
      ),
    );
    return (await client.latest('0.2.9'))!;
  }

  Future<({String path, String sha256})> download(AppRelease r) =>
      client.download(r, onProgress: (_, _) {});

  test('只读公开 Release 元数据，按三段数字比较版本，忽略构建号和预发布', () async {
    handler = (_) => _Response.json(_release());
    final r = (await client.latest('0.2.9+55'))!;
    expect(r.version, '0.2.10');
    expect(r.notes, '新增群聊\n修复断线');
    expect(
      r.page.toString(),
      'https://github.com/shawude/AirSub/releases/tag/v0.2.10',
    );
    expect(r.asset, isNull);
    expect(await client.latest('0.2.10+1'), isNull);
    expect(await client.latest('0.10.0'), isNull);
    expect(await client.latest('1.0.0'), isNull);
    for (final flag in ['draft', 'prerelease']) {
      handler = (_) => _Response.json(_release()..[flag] = true);
      expect(await client.latest('0.1.3'), isNull);
    }
    handler = (_) => _Response.json(_release(tag: '0.3.0'));
    expect((await client.latest('v0.2.9'))!.version, '0.3.0');
    handler = (_) => _Response(statusCode: 404);
    expect(await client.latest('0.1.0'), isNull);
    expect(requests.every((uri) => uri.toString() == _latest), isTrue);
    expect(await cache.exists(), isFalse);
  });

  test('拒绝非正式标签、不合法或过大的元数据，区分网络和服务错误', () async {
    for (final tag in [
      'develop',
      'v1.02.0',
      'v2.0.0-rc.1',
      'v1.3',
      'v1.2.0/other',
      'v1.0.0+4',
    ]) {
      handler = (_) => _Response.json(_release(tag: tag));
      await expectLater(
        client.latest('0.1.3'),
        throwsA(_failure(ReleaseFailure.invalid)),
      );
    }
    for (final data in [
      _Response.json([]),
      _Response.data([0xff]),
      _Response(contentLength: 1024 * 1024 + 1),
    ]) {
      handler = (_) => data;
      await expectLater(
        client.latest('0.1.3'),
        throwsA(_failure(ReleaseFailure.invalid)),
      );
    }
    handler = (_) => throw const SocketException('offline');
    await expectLater(
      client.latest('0.1.3'),
      throwsA(_failure(ReleaseFailure.network)),
    );
    handler = (_) => _Response(statusCode: 429);
    await expectLater(
      client.latest('0.1.3'),
      throwsA(_failure(ReleaseFailure.unavailable)),
    );
  });

  test('按平台和 ABI 选择包，优先正式签名，兼容现有测试包，iOS 仅打开页面', () async {
    const x64 = _exe;
    const arm64 = 'AirSub-v0.2.10-windows-arm64.exe';
    const phone = 'AirSub-v0.2.10-android-arm64-v8a.apk';
    const arm = 'AirSub-v0.2.10-android-armeabi-v7a-test.apk';
    const all = 'AirSub-v0.2.10-android-all-test.apk';
    final names = [all, _apk, arm, arm64, x64, phone];
    handler = (_) => _Response.json(
      _release(
        assets: [
          for (final name in names) _asset(name, digest: 'sha256:$_hash'),
        ],
      ),
    );
    for (final entry in {
      UpdatePlatform.windowsX64: x64,
      UpdatePlatform.windowsArm64: arm64,
      UpdatePlatform.androidArm64: phone,
      UpdatePlatform.androidArm: arm,
      UpdatePlatform.androidOther: all,
      UpdatePlatform.ios: null,
    }.entries) {
      final release = await build(entry.key).latest('0.1.3');
      expect(release!.asset?.name, entry.value);
    }
    names.remove(phone);
    final mobile = build(UpdatePlatform.androidArm64);
    expect((await mobile.latest('0.1.3'))!.asset!.name, _apk);
    names.remove(_apk);
    expect((await mobile.latest('0.1.3'))!.asset!.name, all);
    names.remove(x64);
    expect((await client.latest('0.1.3'))!.asset, isNull);
    expect(requests.every((uri) => uri.toString() == _latest), isTrue);
  });

  test('无摘要只能查看发布页，错误的包大小、摘要或不可信网址均不下载', () async {
    final noDigest = await getRelease();
    expect(noDigest.asset, isNull);
    await expectLater(
      download(noDigest),
      throwsA(_failure(ReleaseFailure.unavailable)),
    );
    await expectLater(
      getRelease(digest: 'sha256:bad'),
      throwsA(_failure(ReleaseFailure.checksum)),
    );
    for (final asset in [
      _asset(_exe, size: 0),
      _asset(_exe, size: 1 << 30),
      _asset(_exe)..['browser_download_url'] = 'https://example.org/$_exe',
    ]) {
      handler = (_) => _Response.json(_release(assets: [asset]));
      await expectLater(
        client.latest('0.1.3'),
        throwsA(_failure(ReleaseFailure.invalid)),
      );
    }
    expect(requests.every((uri) => uri.toString() == _latest), isTrue);
    expect(await cache.exists(), isFalse);
  });

  test('跟随 GitHub 资产重定向，分段落盘，校验成功后才返回规范路径', () async {
    final release = await getRelease(digest: 'sha256:$_hash');
    const destination =
        'https://release-assets.githubusercontent.com/demo?url=abc';
    handler = (uri) {
      if (uri.toString() == '$_prefix$_exe') {
        return _Response(statusCode: 302, location: destination);
      }
      expect(uri.toString(), destination);
      return _Response(
        stream: Stream.fromIterable([
          _payload.sublist(0, 4),
          _payload.sublist(4),
        ]),
      );
    };
    final samples = <(int, int)>[];
    final result = await client.download(
      release,
      onProgress: (n, t) => samples.add((n, t)),
    );
    expect(requests.map((uri) => uri.toString()), [
      _latest,
      '$_prefix$_exe',
      destination,
    ]);
    expect(result.sha256, _hash);
    expect(await File(result.path).readAsBytes(), _payload);
    expect(p.basename(result.path), _exe);
    expect(p.dirname(p.dirname(result.path)), cache.path);
    expect(
      p.basename(p.dirname(result.path)),
      matches(r'^airsub-[0-9a-f]{32}$'),
    );
    expect(samples.first, (0, _payload.length));
    expect(samples.last, (_payload.length, _payload.length));
  });

  test('校验旁文件和清单只在用户下载时读取，支持归档工具的相对路径', () async {
    for (final sidecar in ['$_exe.sha256', _manifest]) {
      final release = await getRelease(fallback: sidecar);
      expect(requests.last.toString(), _latest);
      final check = sidecar == _manifest
          ? '$_hash  Android/$_apk\n$_hash  Windows/$_exe\n'
          : '$_hash  $_exe\n';
      handler = (uri) => uri.path.endsWith(sidecar)
          ? _Response.data(utf8.encode(check))
          : _Response.data(_payload);
      final installed = await download(release);
      expect(installed.sha256, _hash);
      expect(requests[requests.length - 2].toString(), '$_prefix$sidecar');
    }
    final release = await getRelease(fallback: _manifest);
    for (final text in [
      '$_hash  Android/$_exe',
      '$_hash  ../$_exe',
      '$_hash  $_exe\n$_hash  Windows/$_exe',
    ]) {
      handler = (_) => _Response.data(utf8.encode(text));
      await expectLater(
        download(release),
        throwsA(_failure(ReleaseFailure.checksum)),
      );
      expect(requests.last.path.endsWith(_manifest), isTrue);
    }
  });

  test('禁止离开 GitHub 受信 HTTPS 范围并限制重定向次数', () async {
    final release = await getRelease(digest: 'sha256:$_hash');
    for (final url in [
      'http://release-assets.githubusercontent.com/a',
      'https://release-assets.githubusercontent.com.example.org/a',
      'https://bad@objects.githubusercontent.com/a',
      'https://objects.githubusercontent.com:4040/a',
      'https://github.com/other/repo',
      'https://release-assets.githubusercontent.com/loop',
    ]) {
      final count = requests.length;
      handler = (_) => _Response(statusCode: 302, location: url);
      await expectLater(
        download(release),
        throwsA(_failure(ReleaseFailure.invalid)),
      );
      expect(requests.length - count, url.endsWith('/loop') ? 5 : 1);
    }
    expect(await cache.list().isEmpty, isTrue);
  });

  test('截断、超长或内容不符均清理临时文件', () async {
    final release = await getRelease(digest: 'sha256:$_hash');
    for (final data in [
      _Response.data([0]),
      _Response(stream: Stream.value(_payload.sublist(1))),
      _Response(stream: Stream.value([..._payload, 0])),
      _Response.data(List.filled(_payload.length, 3)),
    ]) {
      handler = (_) => data;
      await expectLater(
        download(release),
        throwsA(_failure(ReleaseFailure.checksum)),
      );
      expect(await cache.list().isEmpty, isTrue);
    }
  });

  test('取消等待中的请求头或响应流立即完成，后续请求独立', () async {
    final headers = Completer<_Response>();
    handler = (_) => headers.future;
    final pending = client.latest('0.1.3');
    await Future<void>.delayed(Duration.zero);
    client.cancel();
    await expectLater(
      pending.timeout(const Duration(seconds: 2)),
      throwsA(_failure(ReleaseFailure.cancelled)),
    );
    headers.complete(_Response(statusCode: 404));
    final release = await getRelease(digest: 'sha256:$_hash');
    final started = Completer<void>();
    final stream = StreamController<List<int>>(onListen: started.complete);
    handler = (_) => _Response(stream: stream.stream);
    final suspended = download(release);
    await started.future.timeout(const Duration(seconds: 2));
    client.cancel();
    await expectLater(
      suspended.timeout(const Duration(seconds: 2)),
      throwsA(_failure(ReleaseFailure.cancelled)),
    );
    expect(await cache.list().isEmpty, isTrue);
    await stream.close();
    handler = (_) => _Response.data(_payload);
    expect((await download(release)).sha256, _hash);
  });

  testWidgets('元数据响应不再返回时按总时限终止，不再等待下一段数据', (tester) async {
    final stream = StreamController<List<int>>();
    handler = (_) => _Response(stream: stream.stream);
    Object? failure;
    unawaited(
      client
          .latest('0.1.3')
          .then<void>(
            (_) {},
            onError: (Object e) {
              failure = e;
            },
          ),
    );
    await tester.pump();
    expect(stream.hasListener, isTrue);
    await tester.pump(const Duration(seconds: 15));
    expect(stream.hasListener, isFalse);
    expect(failure, _failure(ReleaseFailure.network));
    unawaited(stream.close());
  });

  test('写入最后一段时取消，不会留下可安装文件', () async {
    final release = await getRelease(digest: 'sha256:$_hash');
    handler = (_) => _Response.data(_payload);
    await expectLater(
      client.download(
        release,
        onProgress: (received, total) {
          if (received == total) client.cancel();
        },
      ),
      throwsA(_failure(ReleaseFailure.cancelled)),
    );
    expect(await cache.list().isEmpty, isTrue);
  });

  test('下载时再次核对仓库、平台和文件名，拒绝外部地址与文件路径', () async {
    final release = await getRelease(digest: 'sha256:$_hash');
    for (final (page, name) in [
      (Uri.parse('https://example.org/releases/tag/v0.2.10'), _exe),
      (release.page, _apk),
      (release.page, '../$_exe'),
    ]) {
      final invalid = AppRelease(
        version: release.version,
        notes: '',
        page: page,
        asset: ReleaseAsset(name: name, size: _payload.length, digest: _hash),
      );
      await expectLater(
        download(invalid),
        throwsA(_failure(ReleaseFailure.invalid)),
      );
    }
    expect(requests, hasLength(1));
    expect(await cache.exists(), isFalse);
  });

  test('缓存根目录或子目录为链接时不得写入、跟随清理', () async {
    final outside = await Directory(p.join(temp.path, 'outside')).create();
    final name = 'airsub-${'0' * 32}';
    final oldFolder = await Directory(p.join(outside.path, name)).create();
    final stale = await File(p.join(oldFolder.path, _exe))
        .writeAsString('keep');
    await stale.setLastModified(
      DateTime.now().subtract(const Duration(days: 2)),
    );
    final rootLink = await _directoryLink(cache.path, outside);
    final release = await getRelease(digest: 'sha256:$_hash');
    await expectLater(
      download(release),
      throwsA(_failure(ReleaseFailure.storage)),
    );
    await client.cleanup();
    expect(await stale.readAsString(), 'keep');
    await rootLink.delete();
    await cache.create();
    await _directoryLink(p.join(cache.path, name), oldFolder);
    await client.cleanup();
    expect(await stale.readAsString(), 'keep');
  });

  test('清理只删除已过期的专用缓存，保留正常下载及其他文件', () async {
    await client.cleanup();
    expect(await cache.exists(), isFalse);
    final release = await getRelease(digest: 'sha256:$_hash');
    handler = (_) => _Response.data(_payload);
    final old = File((await download(release)).path);
    final fresh = File((await download(release)).path);
    final extra = await File(p.join(old.parent.path, 'unrelated.bin'))
        .writeAsString('keep');
    final other = await File(p.join(cache.path, _exe)).writeAsString('keep');
    final then = DateTime.now().subtract(const Duration(hours: 25));
    for (final file in [old, extra, other]) {
      await file.setLastModified(then);
    }
    await client.cleanup();
    expect(await old.exists(), isFalse);
    expect(await extra.exists(), isTrue);
    expect(await other.exists(), isTrue);
    expect(await fresh.exists(), isTrue);
  });
}
