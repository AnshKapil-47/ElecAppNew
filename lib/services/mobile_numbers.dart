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

/// A "Voted" mark as it is stored. [rowId] is the voter's row in the current data (null: this
/// voter is not in it any more); the rest finds the voter again in a later data version.
class VotedMark {
  const VotedMark(
      {required this.rowId,
      required this.voterId,
      required this.part,
      required this.serial,
      required this.name,
      required this.markedAt});
  final int? rowId;
  final String voterId;
  final String part;
  final String serial;
  final String name;

  /// Milliseconds since 1970.
  final int markedAt;

  VotedMark withRow(int? row) => VotedMark(
      rowId: row,
      voterId: voterId,
      part: part,
      serial: serial,
      name: name,
      markedAt: markedAt);
}

/// The marks of another phone, added from its report.
class PhoneReport {
  const PhoneReport(
      {required this.phoneId,
      required this.name,
      required this.createdAt,
      required this.dataId,
      required this.count,
      required this.marks});
  final String phoneId;

  /// The worker's name.
  final String name;

  /// When the worker made the report (ms since 1970).
  final int createdAt;

  /// Fingerprint of the data the row numbers belong to.
  final String dataId;
  final int count;

  /// The packed row numbers (see vote_report.dart).
  final Uint8List marks;
}

/// Where numbers added on the device, the "Voted" marks and other phones' reports live. Encrypted, separate from the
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

  /// Erases everything (numbers, WhatsApp markers, "Voted" marks, reports): the validity ran out.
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

  /// Small texts kept with the marks (data fingerprint, worker name, phone id ...).
  Future<String?> getInfo(String key);
  Future<void> setInfo(String key, String value);

  /// Rows marked as voted in the current data.
  Future<Set<int>> votedRows();

  /// Every mark, also those without a row.
  Future<List<VotedMark>> votedMarks();
  Future<void> addVoted(List<VotedMark> marks);
  Future<void> removeVoted(Iterable<int> rowIds);

  /// Replaces all marks and saves [info] (key, value) in the same step.
  Future<void> replaceVoted(List<VotedMark> marks, (String, String) info);

  Future<List<PhoneReport>> reports();
  Future<void> putReport(PhoneReport report);
  Future<void> removeReport(String phoneId);
}

class MemoryNumberStore implements NumberStore {
  final Map<String, String> values = {};
  String? datasetId;
  bool _open = false;

  @override
  bool get isOpen => _open;
  @override
  Future<void> open({required Uint8List key, required String datasetId}) async {
    if (this.datasetId != null && this.datasetId != datasetId) await deleteAll();
    this.datasetId = datasetId;
    _open = true;
  }

  @override
  Future<void> close() async => _open = false;
  @override
  Future<void> deleteAll() async {
    values.clear();
    chats.clear();
    info.clear();
    marks.clear();
    phoneReports.clear();
    datasetId = null;
    _open = false;
  }

  @override
  Future<void> wipeIfOtherDataset(String datasetId) async {
    if (this.datasetId != null && this.datasetId != datasetId) {
      await deleteAll();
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

  final Map<String, String> info = {};
  List<VotedMark> marks = [];
  final Map<String, PhoneReport> phoneReports = {};

  @override
  Future<String?> getInfo(String key) async => info[key];
  @override
  Future<void> setInfo(String key, String value) async => info[key] = value;
  @override
  Future<Set<int>> votedRows() async => {for (final m in marks) ?m.rowId};
  @override
  Future<List<VotedMark>> votedMarks() async => List.of(marks);
  @override
  Future<void> addVoted(List<VotedMark> marks) async {
    final rows = {for (final m in marks) m.rowId};
    this.marks = [
      for (final m in this.marks)
        if (!rows.contains(m.rowId)) m,
      ...marks
    ];
  }

  @override
  Future<void> removeVoted(Iterable<int> rowIds) async {
    final rows = rowIds.toSet();
    marks = [
      for (final m in marks)
        if (!rows.contains(m.rowId)) m
    ];
  }

  @override
  Future<void> replaceVoted(List<VotedMark> marks, (String, String) info) async {
    this.marks = List.of(marks);
    this.info[info.$1] = info.$2;
  }

  @override
  Future<List<PhoneReport>> reports() async => phoneReports.values.toList();
  @override
  Future<void> putReport(PhoneReport report) async =>
      phoneReports[report.phoneId] = report;
  @override
  Future<void> removeReport(String phoneId) async => phoneReports.remove(phoneId);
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

  /// The open store; null = [key] does not unlock the file, or it belongs to another dataset.
  /// Any other problem (phone full ...) is thrown: the file must not be erased for that.
  Future<Database?> _tryOpen(Uint8List key, String datasetId) async {
    Database? db;
    try {
      db = await _opener(_path, password: sqlCipherKeyText(key));
      await db.rawQuery('SELECT count(*) FROM sqlite_master'); // proves the key
    } on DatabaseException {
      await db?.close();
      return null;
    }
    try {
      await db.execute('CREATE TABLE IF NOT EXISTS numbers ('
          'voter_key TEXT PRIMARY KEY, mobile TEXT NOT NULL)');
      await db.execute(
          'CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT)');
      await db.execute(
          'CREATE TABLE IF NOT EXISTS chats (mobile TEXT PRIMARY KEY)');
      await db.execute('CREATE TABLE IF NOT EXISTS voted ('
          'id INTEGER PRIMARY KEY, row_id INTEGER UNIQUE, voter_id TEXT, part_no TEXT, '
          'serial_no TEXT, name TEXT, marked_at INTEGER)');
      await db.execute('CREATE TABLE IF NOT EXISTS reports ('
          'phone_id TEXT PRIMARY KEY, name TEXT, created_at INTEGER, data_id TEXT, '
          'count INTEGER, marks BLOB)');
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
      await db.close();
      rethrow;
    }
  }

  @override
  Future<void> open({required Uint8List key, required String datasetId}) async {
    await close();
    await _directory.create(recursive: true);
    final saved = await _markerDataset();
    if (saved != null && saved != datasetId) await _deleteFiles();
    var db = await _tryOpen(key, datasetId) ?? await _tryOpen(key, datasetId);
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

  @override
  Future<String?> getInfo(String key) async {
    final r = await _d.rawQuery('SELECT v FROM meta WHERE k = ?', [key]);
    return r.isEmpty ? null : r.first['v'] as String?;
  }

  static Future<void> _putInfo(DatabaseExecutor db, String key, String value) =>
      db.rawInsert('INSERT OR REPLACE INTO meta (k, v) VALUES (?, ?)', [key, value]);

  @override
  Future<void> setInfo(String key, String value) => _putInfo(_d, key, value);

  @override
  Future<Set<int>> votedRows() async {
    // one text instead of a row per voter: much faster for thousands of marks
    final r = await _d.rawQuery('SELECT group_concat(row_id) AS ids FROM voted');
    final text = '${r.first['ids'] ?? ''}';
    return text.isEmpty ? {} : {for (final x in text.split(',')) int.parse(x)};
  }

  @override
  Future<List<VotedMark>> votedMarks() async => [
        for (final r in await _d.rawQuery('SELECT * FROM voted ORDER BY id'))
          VotedMark(
              rowId: (r['row_id'] as num?)?.toInt(),
              voterId: '${r['voter_id'] ?? ''}',
              part: '${r['part_no'] ?? ''}',
              serial: '${r['serial_no'] ?? ''}',
              name: '${r['name'] ?? ''}',
              markedAt: (r['marked_at'] as num?)?.toInt() ?? 0)
      ];

  static void _insertVoted(Batch b, List<VotedMark> marks) {
    for (final m in marks) {
      b.rawInsert(
          'INSERT OR REPLACE INTO voted '
          '(row_id, voter_id, part_no, serial_no, name, marked_at) VALUES (?,?,?,?,?,?)',
          [m.rowId, m.voterId, m.part, m.serial, m.name, m.markedAt]);
    }
  }

  @override
  Future<void> addVoted(List<VotedMark> marks) => _d.transaction((t) async {
        final b = t.batch();
        _insertVoted(b, marks);
        await b.commit(noResult: true);
      });

  @override
  Future<void> removeVoted(Iterable<int> rowIds) => _d.transaction((t) async {
        final b = t.batch();
        for (final id in rowIds) {
          b.rawDelete('DELETE FROM voted WHERE row_id = ?', [id]);
        }
        await b.commit(noResult: true);
      });

  @override
  Future<void> replaceVoted(List<VotedMark> marks, (String, String) info) =>
      _d.transaction((t) async {
        final b = t.batch()..rawDelete('DELETE FROM voted');
        _insertVoted(b, marks);
        await b.commit(noResult: true);
        await _putInfo(t, info.$1, info.$2);
      });

  @override
  Future<List<PhoneReport>> reports() async => [
        for (final r in await _d
            .rawQuery('SELECT * FROM reports ORDER BY name COLLATE NOCASE, phone_id'))
          PhoneReport(
              phoneId: '${r['phone_id']}',
              name: '${r['name'] ?? ''}',
              createdAt: (r['created_at'] as num?)?.toInt() ?? 0,
              dataId: '${r['data_id'] ?? ''}',
              count: (r['count'] as num?)?.toInt() ?? 0,
              marks: r['marks'] as Uint8List? ?? Uint8List(0))
      ];

  @override
  Future<void> putReport(PhoneReport r) => _d.rawInsert(
      'INSERT OR REPLACE INTO reports '
      '(phone_id, name, created_at, data_id, count, marks) VALUES (?,?,?,?,?,?)',
      [r.phoneId, r.name, r.createdAt, r.dataId, r.count, r.marks]);

  @override
  Future<void> removeReport(String phoneId) =>
      _d.rawDelete('DELETE FROM reports WHERE phone_id = ?', [phoneId]);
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
