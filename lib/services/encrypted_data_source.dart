import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/customer_config.dart';
import 'asset_copier.dart';

/// Where the customer's ENCRYPTED database lives on the phone.
///
/// The file is only ever the encrypted one, copied byte for byte out of the APK.
/// It is never decrypted to disk: SQLCipher decrypts pages in memory only.
abstract class EncryptedDataSource {
  /// Makes sure the stored copy belongs to THIS APK (right dataset, version and
  /// salt), copying it out of the APK on first launch or after an update.
  /// Returns true when a copy was made. [onProgress] gets (copied, total);
  /// total is -1 when unknown.
  Future<bool> ensureInstalled({CopyProgress? onProgress});

  /// Path of the installed encrypted database, or null when it is not there.
  Future<String?> encryptedPath();

  /// The app itself changed the stored file (it made the search indexes in it):
  /// remember the new size, or the next start would copy the file again.
  Future<void> fileChanged();

  /// Deletes the stored copy (the validity of this APK ran out).
  Future<void> wipe();

  /// While true [ensureInstalled] copies nothing (the validity ran out: this install must never
  /// copy the data out of the APK again).
  bool copyLocked = false;
}

/// What the stored copy was made from. Nothing secret: the salt is public.
class InstalledMarker {
  const InstalledMarker(this.datasetId, this.version, this.saltHex, this.size);
  final String datasetId;
  final int version;
  final String saltHex;
  final int size;

  String toJson() => jsonEncode({
        'dataset_id': datasetId,
        'dataset_version': version,
        'salt': saltHex,
        'size': size,
      });

  static InstalledMarker? tryParse(String source) {
    try {
      final j = jsonDecode(source);
      if (j is! Map) return null;
      final id = j['dataset_id'], v = j['dataset_version'];
      final salt = j['salt'], size = j['size'];
      if (id is! String || v is! int || salt is! String || size is! int) {
        return null;
      }
      return InstalledMarker(id, v, salt, size);
    } catch (_) {
      return null;
    }
  }
}

class AppStorageDataSource extends EncryptedDataSource {
  AppStorageDataSource(this._directory, this._customer, this._copier);

  /// Path of the encrypted database inside the APK's assets.
  static const assetKey = 'assets/bundled/dataset.enc';
  static const fileName = 'dataset.enc';
  static const markerName = 'dataset.enc.info';

  /// App-private folder (`getApplicationSupportDirectory`).
  final Directory _directory;
  final CustomerConfig _customer;
  final AssetCopier _copier;

  static Future<AppStorageDataSource> create(
          CustomerConfig customer, AssetCopier copier) async =>
      AppStorageDataSource(
          await getApplicationSupportDirectory(), customer, copier);

  File get file => File(p.join(_directory.path, fileName));
  File get _marker => File(p.join(_directory.path, markerName));
  File get _partial => File('${file.path}.part');

  /// SQLite's journal: only there when making the indexes was interrupted.
  File get _journal => File('${file.path}-journal');

  /// True when the stored copy matches this APK exactly.
  /// A different dataset_id, a newer OR older dataset_version (an APK can be
  /// installed over a newer one), a different salt (rebuilt APK) or a file with
  /// the wrong size all mean: copy again. So does a half-made index.
  Future<bool> _isCurrent() async {
    if (!await file.exists() || !await _marker.exists()) return false;
    if (await _journal.exists()) return false;
    final m = InstalledMarker.tryParse(await _marker.readAsString());
    if (m == null) return false;
    return m.datasetId == _customer.datasetId &&
        m.version == _customer.datasetVersion &&
        m.saltHex == _customer.saltHex &&
        m.size == await file.length();
  }

  @override
  Future<String?> encryptedPath() async =>
      await _isCurrent() ? file.path : null;

  @override
  Future<void> wipe() async {
    for (final f in [file, _marker, _partial, _journal]) {
      if (await f.exists()) await f.delete();
    }
  }

  @override
  Future<bool> ensureInstalled({CopyProgress? onProgress}) async {
    if (copyLocked) return false;
    await _directory.create(recursive: true);
    if (await _partial.exists()) await _partial.delete(); // interrupted earlier
    if (await _isCurrent()) return false;

    // Forget the old copy first so a crash half-way can never look finished.
    if (await _marker.exists()) await _marker.delete();
    // A journal must never be applied to the new copy.
    if (await _journal.exists()) await _journal.delete();
    final int size;
    try {
      size = await _copier.copy(
          asset: assetKey, destPath: file.path, onProgress: onProgress);
    } catch (_) {
      if (await _partial.exists()) await _partial.delete();
      rethrow;
    }
    final stored = await file.length();
    if (stored != size) {
      await file.delete();
      throw AssetCopyException('The copied data file is incomplete.');
    }
    await _writeMarker(stored);
    return true;
  }

  @override
  Future<void> fileChanged() async => _writeMarker(await file.length());

  Future<void> _writeMarker(int size) => _marker.writeAsString(
      InstalledMarker(_customer.datasetId, _customer.datasetVersion,
              _customer.saltHex, size)
          .toJson(),
      flush: true);
}
