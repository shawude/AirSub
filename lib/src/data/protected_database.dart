part of 'library.dart';

/// Sembast encodes the complete record (including store and record names).
/// Only its format header and the lengths of the encrypted lines stay visible.
class _RecordCodec extends Codec<Object?, String> {
  const _RecordCodec(this.vault);
  final LocalVault vault;

  @override
  Converter<Object?, String> get encoder => _RecordEncoder(vault);
  @override
  Converter<String, Object?> get decoder => _RecordDecoder(vault);
}

class _RecordEncoder extends Converter<Object?, String> {
  const _RecordEncoder(this.vault);
  final LocalVault vault;
  @override
  String convert(Object? input) =>
      base64Encode(vault.sealJson(input, 'history.record'));
}

class _RecordDecoder extends Converter<String, Object?> {
  const _RecordDecoder(this.vault);
  final LocalVault vault;
  @override
  Object? convert(String input) =>
      vault.readJson(base64Decode(input), 'history.record');
}

Future<Library> _openCiphertext(File file, LocalVault vault) async {
  final exists = await file.exists();
  if (exists) {
    // Reject an empty file or an unexpected raw record before Sembast's
    // compatibility reader can interpret it. No automatic repair/reset.
    var header = false;
    await for (final line
        in file
            .openRead()
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      if (!header) {
        header = true;
        continue;
      }
      if (line.isEmpty || line.trimLeft().startsWith('{')) {
        throw const VaultUnavailable();
      }
    }
    if (!header) throw const VaultUnavailable();
  }
  return Library._(
    await databaseFactoryIo.openDatabase(
      file.path,
      mode: exists ? DatabaseMode.existing : DatabaseMode.create,
      codec: SembastCodec(
        signature: 'airsub-aes256gcm-v1',
        codec: _RecordCodec(vault),
      ),
    ),
  );
}

/// Only the local trial build gets a cutoff. Normal builds preserve all
/// legacy records. The cutoff never applies to an encrypted database.
Future<Library> _openProtected(
  Directory home,
  LocalVault vault,
  DateTime? cutoff,
) async {
  final dbFile = File(p.join(home.path, LocalVault.databaseName));
  final legacy = File(p.join(home.path, 'history.db'));
  if (!await legacy.exists()) return _openCiphertext(dbFile, vault);
  if (await FileSystemEntity.type(legacy.path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw const VaultUnavailable();
  }
  final migration = stringMapStoreFactory.store('storage').record('import');
  final fingerprint = (await sha256.bind(legacy.openRead()).first).toString();

  if (!await dbFile.exists()) {
    final previous = Library._(
      await databaseFactoryIo.openDatabase(
        legacy.path,
        mode: DatabaseMode.readOnly,
      ),
    );
    final Map<String, Object?> settings;
    final List<Entry> entries;
    final List<Receipt> receipts;
    try {
      settings = Map.of(await previous.prefs());
      entries = await previous.read();
      receipts = await previous.pendingReceipts();
    } finally {
      await previous.close();
    }
    if (cutoff != null) {
      entries.removeWhere((m) => !m.storedAt.isAfter(cutoff));
      receipts.removeWhere((r) => !r.at.isAfter(cutoff));
      settings.remove('draft');
      settings.remove('drafts');
      // Retire unreferenced app-owned media from the same trial period.
      // Startup performs the sweep before restoring the network service.
      settings['lastClearAt'] = cutoff.millisecondsSinceEpoch;
      settings['sweepPending'] = true;
    }
    final pending = File(
      p.join(home.path, '${LocalVault.databaseName}.${newId()}.building'),
    );
    try {
      final next = await _openCiphertext(pending, vault);
      try {
        await next.db.transaction((tx) async {
          await next._prefs.put(tx, settings);
          for (final m in entries) {
            await next._entries.record(m.id).put(tx, m.toMap());
          }
          for (final r in receipts) {
            await next._receipts.record(r.id).put(tx, r.toMap());
          }
          await migration.put(tx, {'source': fingerprint});
        });
      } finally {
        await next.close();
      }

      final checked = await _openCiphertext(pending, vault);
      try {
        final saved = await checked.read();
        final events = await checked.pendingReceipts();
        if (jsonEncode(await checked.prefs()) != jsonEncode(settings) ||
            saved.length != entries.length ||
            events.length != receipts.length) {
          throw const VaultUnavailable();
        }
        final byId = {for (final item in entries) item.id: item};
        for (final m in saved) {
          if (jsonEncode(m.toMap()) != jsonEncode(byId[m.id]?.toMap())) {
            throw const VaultUnavailable();
          }
        }
        final byReceipt = {for (final event in receipts) event.id: event};
        for (final r in events) {
          if (jsonEncode(r.toMap()) != jsonEncode(byReceipt[r.id]?.toMap())) {
            throw const VaultUnavailable();
          }
        }
      } finally {
        await checked.close();
      }
      if (await dbFile.exists() ||
          (await sha256.bind(legacy.openRead()).first).toString() !=
              fingerprint) {
        throw const VaultUnavailable();
      }
      await pending.rename(dbFile.path);
    } finally {
      if (await pending.exists()) await pending.delete();
    }
  }

  // A crash between publish and retirement can be retried safely. Never
  // delete a second, unrelated database written by a downgraded client.
  final current = await _openCiphertext(dbFile, vault);
  try {
    if ((await migration.get(current.db))?['source'] != fingerprint) {
      throw const VaultUnavailable();
    }
    await legacy.delete();
    await migration.delete(current.db);
    return current;
  } catch (_) {
    await current.close();
    rethrow;
  }
}
