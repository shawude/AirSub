part of 'lan_link.dart';

// Resuming is opt-in per ordinary file. Private messages never have a
// checkpoint and old peers continue to start at byte zero.
const _resumeMinimum = 8 * 1024 * 1024;
const _keepPartial = Duration(hours: 24);
final _partialName = RegExp(r'^[a-f0-9]{64}\.part$');
final _hashText = RegExp(r'^[a-f0-9]{64}$');

extension _PartialFiles on LanLink {
  Directory get _partials =>
      Directory(p.join(_store.folder.parent.path, 'partial'));

  File? _checkpoint(String id, String name, int size) {
    final key = peerKey;
    if (key == null || size < _resumeMinimum) return null;
    final label = _hash(jsonEncode([id, name, size]));
    return File(p.join(_partials.path, _hash(key), '$label.part'));
  }

  Future<void> _cleanPartials({String? forget}) async {
    final remove = forget == null ? null : _hash(forget);
    try {
      final root = _partials;
      if (!await root.exists()) return;
      final cutoff = DateTime.now().subtract(_keepPartial);
      await for (final dir in root.list(followLinks: false)) {
        if (dir is! Directory || !_hashText.hasMatch(p.basename(dir.path))) {
          continue;
        }
        final retired = p.basename(dir.path) == remove;
        await for (final item in dir.list(followLinks: false)) {
          if (item is! File || !_partialName.hasMatch(p.basename(item.path))) {
            continue;
          }
          if (retired || (await item.lastModified()).isBefore(cutoff)) {
            await item.delete();
          }
        }
        if (await dir.list(followLinks: false).isEmpty) await dir.delete();
      }
    } on FileSystemException {
      // A busy cache file must never prevent pairing.
    }
  }
}

/// Compare the actual retained bytes to the current source, not just the
/// filename, length or modification date. No whole-file allocation.
Future<String?> _prefixDigest(File file, int length) async {
  // Stay inside the existing ready/heartbeat deadlines even on a slow
  // external drive. A partial digest must never authorize an offset.
  final clock = Stopwatch()..start();
  var checked = 0;
  final data = file.openRead(0, length).takeWhile((chunk) {
    if (clock.elapsed >= const Duration(seconds: 20)) return false;
    checked += chunk.length;
    return true;
  });
  final digest = await sha256.bind(data).first;
  return checked == length ? digest.toString() : null;
}

Future<File> _moveCompleted(File part, File reserved) async {
  try {
    return await part.rename(reserved.path);
  } on FileSystemException {
    if (part.parent.path == reserved.parent.path) rethrow;
    // Windows Downloads can be on another drive. Publish only a complete
    // copy and keep the exclusive destination reservation throughout.
    final local = File(
      p.join(reserved.parent.path, '.airsub-${_random(18)}.part'),
    );
    await local.create(exclusive: true);
    try {
      await part.copy(local.path);
      final saved = await local.rename(reserved.path);
      try {
        await part.delete();
      } on FileSystemException {
        // Reclaimed by the partial-file sweep.
      }
      return saved;
    } catch (_) {
      if (await local.exists()) await local.delete();
      rethrow;
    }
  }
}
