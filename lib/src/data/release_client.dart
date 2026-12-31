import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;

enum UpdatePlatform {
  windowsX64,
  windowsArm64,
  androidArm64,
  androidArm,
  androidOther,
  ios;

  Iterable<String> _names(String version) sync* {
    final prefix = 'AirSub-v$version';
    if (this == ios) return;
    if (this == windowsX64 || this == windowsArm64) {
      yield '$prefix-windows-${this == windowsX64 ? 'x64' : 'arm64'}.exe';
      return;
    }
    for (final suffix in ['.apk', '-test.apk']) {
      if (this == androidArm64) yield '$prefix-android-arm64-v8a$suffix';
      if (this == androidArm) yield '$prefix-android-armeabi-v7a$suffix';
      yield '$prefix-android-all$suffix';
    }
  }
}

enum ReleaseFailure {
  network,
  unavailable,
  invalid,
  checksum,
  cancelled,
  storage,
}

class ReleaseException implements Exception {
  const ReleaseException(this.failure);
  final ReleaseFailure failure;
  String get message => switch (failure) {
    ReleaseFailure.network => '无法连接 GitHub，请检查网络后重试',
    ReleaseFailure.unavailable => '暂时无法获取更新，请稍后重试',
    ReleaseFailure.invalid => '更新信息无效，请稍后重试',
    ReleaseFailure.checksum => '更新包校验失败，已取消安装',
    ReleaseFailure.cancelled => '已取消更新',
    ReleaseFailure.storage => '无法保存更新包，请检查可用空间',
  };
  @override
  String toString() => message;
}

class AppRelease {
  const AppRelease({
    required this.version,
    required this.notes,
    required this.page,
    this.asset,
  });
  final String version, notes;
  final Uri page;
  final ReleaseAsset? asset;
}

class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.size,
    this.digest,
    this.checksumName,
  });
  final String name;
  final int size;
  final String? digest, checksumName;
}

const _repo = 'shawude/AirSub';
const _manifest = 'SHA256SUMS.txt';
const _maxPackage = 256 * 1024 * 1024;
const _maxChecksum = 64 * 1024;
const _invalid = ReleaseException(ReleaseFailure.invalid);
const _mismatch = ReleaseException(ReleaseFailure.checksum);
const _unavailable = ReleaseException(ReleaseFailure.unavailable);
const _network = ReleaseException(ReleaseFailure.network);
const _storage = ReleaseException(ReleaseFailure.storage);
const _part = r'(?:0|[1-9][0-9]{0,8})';
const _version = '$_part\\.$_part\\.$_part';
final _tagPattern = RegExp('^v?$_version\$');
final _sha = RegExp(r'^[a-fA-F0-9]{64}$');
final _checksumLine = RegExp(r'^([a-fA-F0-9]{64}) [ *](.+)$');
final _folder = RegExp(r'^airsub-[a-f0-9]{32}$');
final _artifact = RegExp(
  '^AirSub-v$_version-'
  r'(?:windows-(?:arm64|x64)\.exe|android-(?:arm64-v8a|armeabi-v7a|all)(?:-test)?\.apk)(?:\.part)?$',
);

String _bare(String tag) => tag.startsWith('v') ? tag.substring(1) : tag;

bool _isNewer(String version, String installed) {
  final current = installed.replaceFirst(RegExp(r'\+[0-9]+$'), '');
  if (!_tagPattern.hasMatch(current)) throw _invalid;
  final before = _bare(current).split('.');
  final after = version.split('.');
  for (var i = 0; i < 3; i++) {
    final diff = int.parse(after[i]) - int.parse(before[i]);
    if (diff != 0) return diff > 0;
  }
  return false;
}

Uri _page(String tag) => Uri.https('github.com', '/$_repo/releases/tag/$tag');
Uri _download(String tag, String name) =>
    Uri.https('github.com', '/$_repo/releases/download/$tag/$name');

/// The client contacts a single public repository without credentials.
/// Checking reads only release metadata. Assets are fetched on explicit action.
class ReleaseClient {
  ReleaseClient({
    required this.platform,
    Future<Directory> Function()? cacheRoot,
    HttpClient Function()? createClient,
  }) : _cacheRoot = cacheRoot ?? _defaultCache,
       _createClient = createClient ?? HttpClient.new;

  static Future<Directory> _defaultCache() async =>
      Directory(p.join(Directory.systemTemp.path, 'airsub-updates'));

  final UpdatePlatform platform;
  final Future<Directory> Function() _cacheRoot;
  final HttpClient Function() _createClient;
  final _active = <_Request>{};

  void cancel() {
    for (final request in _active.toList()) {
      request.abort(const ReleaseException(ReleaseFailure.cancelled));
    }
  }

  Future<T> _run<T>(Duration limit, Future<T> Function(_Request) task) async {
    final request = _Request(_createClient());
    _active.add(request);
    final timer = Timer(limit, () => request.abort(_network));
    try {
      return await task(request);
    } catch (e) {
      request.check();
      if (e is ReleaseException) rethrow;
      if (e is FileSystemException) throw _storage;
      if (e is IOException || e is TimeoutException) throw _network;
      if (e is FormatException) throw _invalid;
      rethrow;
    } finally {
      timer.cancel();
      _active.remove(request);
      request.http.close(force: true);
    }
  }

  Future<AppRelease?> latest(String currentVersion) => _run(
    const Duration(seconds: 15),
    (request) async {
      final uri = Uri.https('api.github.com', '/repos/$_repo/releases/latest');
      final data = await request.text(uri, 1024 * 1024, metadata: true);
      if (data == null) return null;
      final row = jsonDecode(data);
      if (row is! Map<String, dynamic>) throw _invalid;
      if (row['prerelease'] == true || row['draft'] == true) return null;
      final tag = row['tag_name'];
      if (row['prerelease'] != false ||
          row['draft'] != false ||
          tag is! String ||
          !_tagPattern.hasMatch(tag)) {
        throw _invalid;
      }
      final version = _bare(tag);
      if (!_isNewer(version, currentVersion)) return null;
      final body = row['body'] ?? '';
      final assets = row['assets'];
      if (body is! String || assets is! List) throw _invalid;
      return AppRelease(
        version: version,
        notes: body
            .replaceAll(
              RegExp(
                r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\u202a-\u202e\u2066-\u2069]',
              ),
              '',
            )
            .trim(),
        page: _page(tag),
        asset: _select(tag, assets),
      );
    },
  );

  ReleaseAsset? _select(String tag, List<dynamic> assets) {
    final entries = <String, Map<String, dynamic>>{};
    for (final item in assets) {
      if (item is! Map<String, dynamic> || item['state'] != 'uploaded') {
        continue;
      }
      final name = item['name'];
      if (name is! String) continue;
      if (entries.containsKey(name)) throw _invalid;
      entries[name] = item;
    }
    for (final name in platform._names(_bare(tag))) {
      final entry = entries[name];
      if (entry == null) continue;
      final size = entry['size'];
      if (size is! int || size <= 0 || size > _maxPackage) throw _invalid;
      // Never follow a URL supplied by the release body or the asset record.
      final url = entry['browser_download_url'];
      if (url != null && url != _download(tag, name).toString()) throw _invalid;
      final digest = entry['digest'];
      if (digest != null) {
        if (digest is! String ||
            !digest.startsWith('sha256:') ||
            !_sha.hasMatch(digest.substring(7))) {
          throw _mismatch;
        }
        return ReleaseAsset(
          name: name,
          size: size,
          digest: digest.substring(7).toLowerCase(),
        );
      }
      for (final key in ['$name.sha256', _manifest]) {
        final checksum = entries[key];
        if (checksum == null) continue;
        final length = checksum['size'];
        if (length is! int || length <= 0 || length > _maxChecksum) {
          throw _mismatch;
        }
        return ReleaseAsset(name: name, size: size, checksumName: key);
      }
    }
    return null;
  }

  Future<String> _expected(
    _Request request,
    String tag,
    ReleaseAsset asset,
  ) async {
    final digest = asset.digest;
    if (digest != null) {
      if (!_sha.hasMatch(digest)) throw _mismatch;
      return digest.toLowerCase();
    }
    final checksum = asset.checksumName;
    if (checksum == null ||
        (checksum != _manifest && checksum != '${asset.name}.sha256')) {
      throw _mismatch;
    }
    final contents = await request.text(_download(tag, checksum), _maxChecksum);
    if (contents == null) throw _mismatch;
    final platformDir = asset.name.endsWith('.apk') ? 'Android' : 'Windows';
    final path = '$platformDir/${asset.name}';
    String? found;
    for (final line in const LineSplitter().convert(contents)) {
      if (line.isEmpty) continue;
      if (checksum != _manifest && _sha.hasMatch(line) && found == null) {
        found = line;
        continue;
      }
      final match = _checksumLine.firstMatch(line);
      if (match == null) throw _mismatch;
      if (match[2] == asset.name ||
          (checksum == _manifest && match[2] == path)) {
        if (found != null) throw _mismatch;
        found = match[1];
      } else if (checksum != _manifest) {
        throw _mismatch;
      }
    }
    if (found == null) throw _mismatch;
    return found.toLowerCase();
  }

  Future<({String path, String sha256})> download(
    AppRelease release, {
    required void Function(int received, int total) onProgress,
  }) => _run(const Duration(minutes: 15), (request) async {
    final asset = release.asset;
    if (asset == null) throw _unavailable;
    final tag = release.page.pathSegments.lastOrNull ?? '';
    if (!_tagPattern.hasMatch(tag) ||
        _bare(tag) != release.version ||
        release.page != _page(tag) ||
        !platform._names(release.version).contains(asset.name) ||
        asset.size <= 0 ||
        asset.size > _maxPackage) {
      throw _invalid;
    }
    final digest = await _expected(request, tag, asset);
    request.check();
    final dir = await _newFolder(request);
    final file = File(p.join(dir.path, '${asset.name}.part'));
    final target = File(p.join(dir.path, asset.name));
    var created = false, renamed = false;
    try {
      request.check();
      await file.create(exclusive: true);
      created = true;
      final handle = await file.open(mode: FileMode.writeOnly);
      try {
        final rate = Stopwatch()..start();
        onProgress(0, asset.size);
        await request.read(
          _download(tag, asset.name),
          asset.size,
          exact: true,
          consume: (chunk, received) async {
            await handle.writeFrom(chunk);
            if (rate.elapsedMilliseconds >= 80 || received == asset.size) {
              onProgress(received, asset.size);
              rate.reset();
            }
          },
        );
        await handle.flush();
      } finally {
        await handle.close();
      }
      request.check();
      final actual = await sha256
          .bind(
            file.openRead().map((chunk) {
              request.check();
              return chunk;
            }),
          )
          .first;
      if (actual.toString() != digest) throw _mismatch;
      if (await FileSystemEntity.type(target.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw _storage;
      }
      request.check();
      await file.rename(target.path);
      renamed = true;
      request.check();
      return (path: target.path, sha256: digest);
    } catch (_) {
      try {
        if (created) await (renamed ? target : file).delete();
        await dir.delete();
      } on FileSystemException {
        // A locked partial is handled by the next cache cleanup.
      }
      rethrow;
    }
  });

  Future<Directory> _newFolder(_Request request) async {
    final root = await request._wait(_cacheRoot());
    if (await FileSystemEntity.type(root.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      await root.create();
    }
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw _storage;
    }
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final dir = Directory(p.join(root.path, 'airsub-$id'));
    if (await FileSystemEntity.type(dir.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw _storage;
    }
    await dir.create();
    if (await FileSystemEntity.type(dir.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw _storage;
    }
    return dir;
  }

  /// Keep recent downloads for the system installer. Never recursively remove
  /// a directory or traverse a link in the shared temporary folder.
  Future<void> cleanup() async {
    final root = await _cacheRoot();
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    final cutoff = DateTime.now().subtract(const Duration(hours: 24));
    await for (final dir in root.list(followLinks: false)) {
      if (dir is! Directory || !_folder.hasMatch(p.basename(dir.path))) {
        continue;
      }
      try {
        final stale = (await dir.stat()).modified.isBefore(cutoff);
        var removed = false;
        await for (final item in dir.list(followLinks: false)) {
          if (item is File &&
              _artifact.hasMatch(p.basename(item.path)) &&
              (await item.lastModified()).isBefore(cutoff)) {
            await item.delete();
            removed = true;
          }
        }
        if ((stale || removed) && await dir.list(followLinks: false).isEmpty) {
          await dir.delete();
        }
      } on FileSystemException {
        // Never force removal while the OS is using a package.
      }
    }
  }
}

class _Request {
  _Request(this.http) {
    http.connectionTimeout = const Duration(seconds: 10);
    http.userAgent = 'AirSub';
  }
  final HttpClient http;
  final _stop = Completer<void>();
  ReleaseException? _error;
  StreamIterator<List<int>>? _reader;

  void check() {
    if (_error case final e?) throw e;
  }

  void abort(ReleaseException error) {
    if (_error != null) return;
    _error = error;
    _stop.complete();
    // Unblock a pending moveNext even before the transport closes the socket.
    _reader?.cancel().ignore();
    http.close(force: true);
  }

  Future<T> _wait<T>(Future<T> task) =>
      Future.any<T>([task, _stop.future.then<T>((_) => throw _error!)])
          .timeout(const Duration(seconds: 20));

  Future<HttpClientResponse> _open(Uri uri, bool metadata) async {
    for (var hop = 0; hop <= 4; hop++) {
      check();
      final request = await _wait(http.getUrl(uri));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await _wait(request.close());
      if (!response.isRedirect) return response;
      final to = response.headers.value(HttpHeaders.locationHeader);
      if (metadata || to == null) throw _invalid;
      final next = uri.resolve(to);
      if (next.scheme != 'https' ||
          next.userInfo.isNotEmpty ||
          next.port != 443 ||
          !const {
            'release-assets.githubusercontent.com',
            'objects.githubusercontent.com',
            'github-releases.githubusercontent.com',
          }.contains(next.host)) {
        throw _invalid;
      }
      await _wait(response.listen(null).cancel());
      uri = next;
    }
    throw _invalid;
  }

  Future<String?> text(Uri uri, int max, {bool metadata = false}) async {
    final data = BytesBuilder(copy: false);
    final available = await read(
      uri,
      max,
      metadata: metadata,
      consume: (chunk, _) async => data.add(chunk),
    );
    return available ? utf8.decode(data.takeBytes()) : null;
  }

  Future<bool> read(
    Uri uri,
    int limit, {
    required Future<void> Function(List<int>, int) consume,
    bool exact = false,
    bool metadata = false,
  }) async {
    final response = await _open(uri, metadata);
    check();
    if (metadata && response.statusCode == 404) return false;
    if (response.statusCode != 200) throw _unavailable;
    if (response.contentLength > limit ||
        (exact &&
            response.contentLength >= 0 &&
            response.contentLength != limit)) {
      throw exact ? _mismatch : _invalid;
    }
    var received = 0;
    final stream = _reader = StreamIterator(response);
    try {
      while (await stream.moveNext().timeout(const Duration(seconds: 20))) {
        check();
        received += stream.current.length;
        if (received > limit) throw exact ? _mismatch : _invalid;
        await consume(stream.current, received);
        check();
      }
      check();
      if (exact && received != limit) throw _mismatch;
      return true;
    } finally {
      _reader = null;
      stream.cancel().ignore();
    }
  }
}
