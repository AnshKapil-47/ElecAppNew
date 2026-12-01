import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' as cipher;
import 'package:sqflite_sqlcipher/sqlite_api.dart';

import '../models/voter.dart';
import 'key_derivation.dart';
import 'voter_repository.dart';

/// Normalises [raw] like the login does ([normalizeMobile]); null when it is
/// not a 10-digit number. A trailing ".0" (spreadsheet numbers) is dropped.
String? tryNormalizeMobile(String raw) {
  try {
    return normalizeMobile(raw.trim().replaceAll(RegExp(r'\.0+$'), ''));
  } on InvalidMobileException {
    return null;
  }
}

/// Validation for the add/edit dialog: the login rules plus "an Indian mobile
/// number starts with 6, 7, 8 or 9". Returns the 10 digits, or null.
String? parseEnteredMobile(String raw) {
  final n = tryNormalizeMobile(raw);
  if (n == null || !RegExp(r'^[6-9]').hasMatch(n)) return null;
  return n;
}

/// The mobile number of one voter and where it came from.
class MobileInfo {
  const MobileInfo(this.number, {this.added = false, this.inData = false});
  static const none = MobileInfo(null);

  /// 10 digits, or null.
  final String? number;

  /// Added (or changed) on this device; overrides the data number.
  final bool added;

  /// The dataset has its own number for this voter (shown or overridden).
  final bool inData;

  bool get hasNumber => number != null;
}

/// A salt for the numbers store that stays the same across APK rebuilds of one
/// customer (the main data salt changes with every build, which would lock the
/// numbers away after an update). Public, nothing secret.
Future<String> numbersSaltHex(String datasetId) async {
  final h = await Sha256().hash(utf8.encode('elecsarthi-numbers|$datasetId'));
  return hexEncode(h.bytes.sublist(0, 16));
}

/// Where numbers added on the device live. Encrypted, separate from the
/// read-only voter data. Opened after login, closed on logout.
abstract class NumberStore {
  bool get isOpen;

  /// Opens (creating if needed) the store for [datasetId] with [key]. A store
  /// that belongs to another dataset, or that [key] cannot unlock, is erased.
  Future<void> open({required Uint8List key, required String datasetId});
  Future<void> close();

  /// Erases the store when it was made for another dataset (a different
  /// customer's APK was installed over this one). Needs no key.
  Future<void> wipeIfOtherDataset(String datasetId);

  /// Erases everything (numbers and WhatsApp markers): the validity ran out.
  Future<void> deleteAll();

  Future<String?> get(String voterKey);
  Future<Map<String, String>> getMany(Iterable<String> voterKeys);
  Future<Set<String>> allKeys();
  Future<void> put(String voterKey, String mobile);
  Future<void> remove(String voterKey);

  /// Remembers that the WhatsApp chat of [mobile] was opened from this app
  /// (so the "Send slip image" shortcut, which needs an existing chat, shows).
  Future<void> markChatOpened(String mobile);
  Future<bool> chatOpened(String mobile);
}

class MemoryNumberStore implements NumberStore {
  final Map<String, String> values = {};
  String? datasetId;
  bool _open = false;

  @override
  bool get isOpen => _open;
  @override
  Future<void> open({required Uint8List key, required String datasetId}) async {
    if (this.datasetId != null && this.datasetId != datasetId) values.clear();
    this.datasetId = datasetId;
    _open = true;
  }

  @override
  Future<void> close() async => _open = false;
  @override
  Future<void> deleteAll() async {
    values.clear();
    chats.clear();
    datasetId = null;
    _open = false;
  }

  @override
  Future<void> wipeIfOtherDataset(String datasetId) async {
    if (this.datasetId != null && this.datasetId != datasetId) {
      values.clear();
      this.datasetId = null;
    }
  }

  @override
  Future<String?> get(String voterKey) async => values[voterKey];
  @override
  Future<Map<String, String>> getMany(Iterable<String> voterKeys) async => {
        for (final k in voterKeys)
          if (values.containsKey(k)) k: values[k]!
      };
  @override
  Future<Set<String>> allKeys() async => values.keys.toSet();
  @override
  Future<void> put(String voterKey, String mobile) async =>
      values[voterKey] = mobile;
  @override
  Future<void> remove(String voterKey) async => values.remove(voterKey);

  final Set<String> chats = {};
  @override
  Future<void> markChatOpened(String mobile) async => chats.add(mobile);
  @override
  Future<bool> chatOpened(String mobile) async => chats.contains(mobile);
}

typedef NumberDbOpener = Future<Database> Function(String path,
    {String? password});

Future<Database> _openCipher(String path, {String? password}) =>
    cipher.openDatabase(path, password: password, singleInstance: false);

/// The real store: a small SQLCipher file in app-private storage.
class SqlNumberStore implements NumberStore {
  SqlNumberStore(this._directory, {NumberDbOpener? opener})
      : _opener = opener ?? _openCipher;

  static Future<SqlNumberStore> create() async =>
      SqlNumberStore(await getApplicationSupportDirectory());

  static const fileName = 'mobile_numbers.db';
  static const markerName = 'mobile_numbers.info';

  final Directory _directory;
  final NumberDbOpener _opener;
  Database? _db;

  String get _path => p.join(_directory.path, fileName);
  File get _marker => File(p.join(_directory.path, markerName));

  @override
  bool get isOpen => _db != null && _db!.isOpen;

  Database get _d {
    final db = _db;
    if (db == null || !db.isOpen) throw StateError('The numbers store is closed.');
    return db;
  }

  Future<void> _deleteFiles() async {
    for (final suffix in ['', '-journal', '-wal', '-shm']) {
      final f = File('$_path$suffix');
      if (await f.exists()) await f.delete();
    }
  }

  Future<String?> _markerDataset() async {
    try {
      if (!await _marker.exists()) return null;
      final j = jsonDecode(await _marker.readAsString());
      return j is Map ? j['dataset_id'] as String? : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> deleteAll() async {
    await close();
    await _deleteFiles();
    if (await _marker.exists()) await _marker.delete();
  }

  @override
  Future<void> wipeIfOtherDataset(String datasetId) async {
    await close();
    final saved = await _markerDataset();
    if (saved != null && saved != datasetId) {
      await _deleteFiles();
      if (await _marker.exists()) await _marker.delete();
    }
  }

  Future<Database?> _tryOpen(Uint8List key, String datasetId) async {
    Database? db;
    try {
      db = await _opener(_path, password: sqlCipherKeyText(key));
      await db.execute('CREATE TABLE IF NOT EXISTS numbers ('
          'voter_key TEXT PRIMARY KEY, mobile TEXT NOT NULL)');
      await db.execute(
          'CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT)');
      await db.execute(
          'CREATE TABLE IF NOT EXISTS chats (mobile TEXT PRIMARY KEY)');
      final rows =
          await db.rawQuery("SELECT v FROM meta WHERE k = 'dataset_id'");
      final stored = rows.isEmpty ? null : rows.first['v'] as String?;
      if (stored != null && stored != datasetId) {
        await db.close();
        return null;
      }
      if (stored == null) {
        await db.insert('meta', {'k': 'dataset_id', 'v': datasetId});
      }
      return db;
    } on DatabaseException {
      await db?.close();
      return null;
    }
  }

  @override
  Future<void> open({required Uint8List key, required String datasetId}) async {
    await close();
    await _directory.create(recursive: true);
    final saved = await _markerDataset();
    if (saved != null && saved != datasetId) await _deleteFiles();
    var db = await _tryOpen(key, datasetId);
    if (db == null) {
      // Unreadable with this key (password changed, damaged) or made for
      // another dataset: start empty rather than keep stale or locked data.
      await _deleteFiles();
      db = await _tryOpen(key, datasetId);
      if (db == null) throw StateError('Could not create the numbers store.');
    }
    _db = db;
    await _marker.writeAsString(jsonEncode({'dataset_id': datasetId}));
  }

  @override
  Future<void> close() async {
    final db = _db;
    _db = null;
    if (db != null && db.isOpen) await db.close();
  }

  @override
  Future<String?> get(String voterKey) async {
    final r = await _d.rawQuery(
        'SELECT mobile FROM numbers WHERE voter_key = ?', [voterKey]);
    return r.isEmpty ? null : r.first['mobile'] as String?;
  }

  @override
  Future<Map<String, String>> getMany(Iterable<String> voterKeys) async {
    final keys = voterKeys.toList();
    final out = <String, String>{};
    for (var i = 0; i < keys.length; i += 400) {
      final chunk = keys.sublist(i, i + 400 > keys.length ? keys.length : i + 400);
      final r = await _d.rawQuery(
          'SELECT voter_key, mobile FROM numbers WHERE voter_key IN '
          '(${List.filled(chunk.length, '?').join(',')})',
          chunk);
      for (final row in r) {
        out['${row['voter_key']}'] = '${row['mobile']}';
      }
    }
    return out;
  }

  @override
  Future<Set<String>> allKeys() async => {
        for (final r in await _d.rawQuery('SELECT voter_key FROM numbers'))
          '${r['voter_key']}'
      };

  @override
  Future<void> put(String voterKey, String mobile) async {
    await _d.rawInsert(
        'INSERT OR REPLACE INTO numbers (voter_key, mobile) VALUES (?, ?)',
        [voterKey, mobile]);
  }

  @override
  Future<void> remove(String voterKey) async {
    await _d.rawDelete('DELETE FROM numbers WHERE voter_key = ?', [voterKey]);
  }

  @override
  Future<void> markChatOpened(String mobile) async {
    await _d.rawInsert('INSERT OR IGNORE INTO chats (mobile) VALUES (?)', [mobile]);
  }

  @override
  Future<bool> chatOpened(String mobile) async =>
      (await _d.rawQuery('SELECT 1 FROM chats WHERE mobile = ?', [mobile]))
          .isNotEmpty;
}

/// Mobile numbers of voters: the dataset's own column plus the numbers the
/// worker added on this device (which win).
class MobileNumbers {
  MobileNumbers(this.repository, this.store) {
    repository.addedKeysProvider = () async =>
        store.isOpen ? store.allKeys() : <String>{};
  }

  final VoterRepository repository;
  final NumberStore store;

  /// True when numbers can be added (the store is open: logged in).
  bool get canEdit => store.isOpen;

  Future<MobileInfo> lookup(Voter voter) async =>
      (await lookupAll([voter]))[voter.rowId] ?? MobileInfo.none;

  /// Info for every voter in [voters], by rowId.
  Future<Map<int, MobileInfo>> lookupAll(List<Voter> voters) async {
    final keys = {for (final v in voters) v.rowId: repository.voterKey(v)};
    final added = store.isOpen
        ? await store.getMany(keys.values.toSet())
        : const <String, String>{};
    return {
      for (final v in voters) v.rowId: _info(v, added[keys[v.rowId]])
    };
  }

  MobileInfo _info(Voter v, String? addedNumber) {
    final data = repository.dataMobile(v);
    final mine = addedNumber == null ? null : tryNormalizeMobile(addedNumber);
    if (mine != null) return MobileInfo(mine, added: true, inData: data != null);
    return MobileInfo(data, inData: data != null);
  }

  /// Saves [raw] for [voter]. Throws [InvalidMobileException] when it is not a
  /// valid 10-digit Indian mobile number.
  Future<MobileInfo> save(Voter voter, String raw) async {
    final n = parseEnteredMobile(raw);
    if (n == null) throw const InvalidMobileException();
    await store.put(repository.voterKey(voter), n);
    repository.markAddedChanged();
    return MobileInfo(n, added: true, inData: repository.dataMobile(voter) != null);
  }

  /// The chat of [mobile10] was opened from this app (no-op when the store is
  /// closed).
  Future<void> markChatOpened(String mobile10) async {
    if (store.isOpen) await store.markChatOpened(mobile10);
  }

  Future<bool> chatOpened(String mobile10) async =>
      store.isOpen && await store.chatOpened(mobile10);

  /// Removes the number added on this device (the data number, if any, shows again).
  Future<MobileInfo> remove(Voter voter) async {
    await store.remove(repository.voterKey(voter));
    repository.markAddedChanged();
    return lookup(voter);
  }
}
