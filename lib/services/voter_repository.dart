import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:path/path.dart' as p;
import 'package:sqflite_sqlcipher/sqflite.dart' as cipher;
import 'package:sqflite_sqlcipher/sqlite_api.dart';

import '../models/column_config.dart';
import '../models/dataset_info.dart';
import '../models/dataset_meta.dart';
import '../models/voter.dart';
import '../models/ward_schema.dart';
import 'booths.dart';
import 'compact_queries.dart';
import 'key_derivation.dart';
import 'search_keys.dart';
import 'mobile_numbers.dart';

class DatasetOpenException implements Exception {
  DatasetOpenException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The file would not open with the given key. A wrong key and a damaged file
/// look the same to SQLCipher, so callers treat both as "invalid credentials".
class DatasetKeyException extends DatasetOpenException {
  DatasetKeyException() : super('The data file could not be unlocked.');
}

/// The file opens but is not in the ElecSarthi ward format.
class DatasetFormatException extends DatasetOpenException {
  DatasetFormatException(super.message);
}

/// Opens the database file read-only. [password] is the SQLCipher key text.
typedef DatabaseOpener = Future<Database> Function(String path,
    {String? password});

Future<Database> _openWithSqlCipher(String path, {String? password}) =>
    cipher.openDatabase(path,
        readOnly: true, singleInstance: false, password: password);

Future<Database> _openWritable(String path, {String? password}) =>
    cipher.openDatabase(path, singleInstance: false, password: password);

/// How the search text is matched.
class _Plan {
  const _Plan(this.idPrefix);

  /// Upper-case voter ID typed in full or in part: matched through the unique
  /// index (exact first); null = the normal word search.
  final String? idPrefix;
}

/// Reads voters from the one currently open ward file (read-only).
///
/// The file must follow the final ward format ([requiredVoterColumns]).
/// Column names used in SQL come from `PRAGMA table_info(voters)` and
/// `app_config`; values are always passed as `?` parameters, never spliced in.
class VoterRepository {
  VoterRepository({DatabaseOpener? opener}) : _opener = opener ?? defaultOpener;

  /// Used when no opener is given. Tests replace it with a plain-SQLite one;
  /// the app always uses SQLCipher.
  static DatabaseOpener defaultOpener = _openWithSqlCipher;

  /// Opens the file for the one-time [_buildIndexes]; tests replace it too.
  static DatabaseOpener writableOpener = _openWritable;

  final DatabaseOpener _opener;
  Database? _db;
  DatasetInfo? _dataset;
  DatasetMeta _meta = const DatasetMeta({});
  List<String> _tableColumns = [];
  List<ColumnConfig> _config = [];
  String? _titleColumn;
  String? _subtitleColumn;
  String? _familyColumn;
  String? _mobileColumn;
  final Map<String, bool> _idHits = {};

  final ValueNotifier<double?> _indexing = ValueNotifier(null);

  /// 0..1 while the search indexes are being made (first login), else null.
  ValueListenable<double?> get indexing => _indexing;

  /// Set when the file is in the compact format (a whole Vidhan Sabha AC); it
  /// then answers every query. Null = an ordinary ward file.
  CompactQueries? _compact;

  /// Size of the SQLite page cache in KB (negative cache_size = KB).
  static const cachePageKb = 24000;

  /// The column that identifies a voter (EPIC / voter ID).
  static const idColumn = 'voter_id';

  /// "Similar-sounding names" (the worker's setting). Only used when the file has the key
  /// columns, which the build adds (tools/search_keys.py).
  bool fuzzy = true;

  /// True when similar-sounding names are searched for this file.
  bool get fuzzyActive =>
      fuzzy &&
      (_compact != null ||
          (_tableColumns.contains(keyNameHi) &&
              _tableColumns.contains(keyNameEn)));

  /// True for a big (AC) file: the list is shown in numbered pages instead of
  /// one endless list.
  bool get paged => _compact != null;

  /// Filter key for "has a mobile number" (data or added on the device).
  static const hasMobileFilter = '__has_mobile';

  /// Filter key for the age group (an [AgeGroup.key]).
  static const ageGroupFilter = '__age_group';

  /// Gives the voter keys that have a number added on the device. Set by
  /// [MobileNumbers]; used by the "Has mobile number" filter.
  Future<Set<String>> Function()? addedKeysProvider;
  bool _addedDirty = true;
  List<String> _addedKeys = const [];

  /// Most added-number keys put into one query (SQLite allows 32,766 `?`).
  static const maxAddedKeysInQuery = 20000;

  /// Call when numbers were added or removed on the device.
  void markAddedChanged() => _addedDirty = true;

  bool get isOpen => _db != null && _db!.isOpen;
  DatasetInfo? get dataset => _dataset;
  DatasetMeta get meta => _meta;

  /// Real columns of `voters`.
  List<String> get tableColumns => List.unmodifiable(_tableColumns);

  /// Validated column config in display order.
  List<ColumnConfig> get config => List.unmodifiable(_config);

  /// Config of one column, or null.
  ColumnConfig? configOf(String column) {
    for (final c in _config) {
      if (c.columnName == column) return c;
    }
    return null;
  }

  /// True when [column] should appear on the detail screen (its `app_config`
  /// row says so; a column without a row is shown).
  bool inDetail(String column) => configOf(column)?.showInDetail ?? true;
  bool inList(String column) => configOf(column)?.showInList ?? false;

  /// Validated title column (shown bold in the list).
  String? get titleColumn => _titleColumn;

  /// The English name column shown under the title; may be null.
  String? get subtitleColumn => _subtitleColumn;

  /// Validated family column; null if the dataset has none.
  String? get familyColumn => _familyColumn;

  /// Validated column with the dataset's mobile numbers; or null.
  String? get mobileColumn => _mobileColumn;

  /// Column that identifies a voter across dataset versions (EPIC).
  String? get epicColumn => _tableColumns.contains(idColumn) ? idColumn : null;

  /// The stable key a device-added number is stored under: the voter ID, or
  /// (when the voter has none) the row number `r:<rowid>`.
  String voterKey(Voter voter) {
    final epic = voter.text(idColumn).trim();
    return epic.isNotEmpty ? epic : 'r:${voter.rowId}';
  }

  /// The dataset's own mobile number for [voter] (10 digits), or null.
  String? dataMobile(Voter voter) {
    final c = _mobileColumn;
    if (c == null) return null;
    return tryNormalizeMobile(voter.text(c));
  }

  List<ColumnConfig> get listColumns =>
      _config.where((c) => c.showInList).toList();
  List<ColumnConfig> get detailColumns =>
      _config.where((c) => c.showInDetail).toList();
  List<ColumnConfig> get searchableColumns =>
      _config.where((c) => c.searchable).toList();
  List<ColumnConfig> get filterableColumns =>
      _config.where((c) => c.filterable).toList();
  List<ColumnConfig> get printableColumns =>
      _config.where((c) => c.printable).toList();

  /// True when the file has a `slip_order` column (new files).
  bool get hasSlipOrder => _config.any((c) => c.slipOrder != null);

  /// The printable columns in slip order: the file's `slip_order` (0 = after
  /// the numbered ones, by `sort_order`), or for old files the fixed default
  /// order followed by anything else printable.
  List<ColumnConfig> get slipColumns {
    final cols = printableColumns;
    final withFileOrder = hasSlipOrder;
    int rank(ColumnConfig c) {
      if (withFileOrder) {
        final o = c.slipOrder ?? 0;
        return o > 0 ? o : 1 << 20;
      }
      final i = defaultSlipOrder.indexOf(c.columnName);
      return i >= 0 ? i + 1 : 1 << 20;
    }

    final pos = {for (var i = 0; i < cols.length; i++) cols[i]: i};
    return [...cols]..sort((a, b) {
        final c = rank(a).compareTo(rank(b));
        return c != 0 ? c : pos[a]!.compareTo(pos[b]!);
      });
  }

  /// Closes any open dataset, then opens the file at [path] read-only with the
  /// raw database [key] (null only in tests that use plain SQLite files).
  ///
  /// Throws [DatasetKeyException] when the file will not unlock and
  /// [DatasetOpenException] (a [DatasetFormatException] when the file is not in
  /// the ward format) when it unlocks but its content is unusable.
  ///
  /// A shipped file comes without its indexes (`strip_indexes` in
  /// tools/compact_db.py): they are made here once, inside the encrypted file.
  /// [onFileChanged] is called after that (the file is bigger now).
  Future<void> open(String path,
      {Uint8List? key, Future<void> Function()? onFileChanged}) async {
    await close();
    final password = key == null ? null : sqlCipherKeyText(key);
    Database db;
    try {
      db = await _opener(path, password: password);
    } on DatabaseException {
      throw DatasetKeyException();
    }
    try {
      // SQLCipher checks the key lazily: this first read is what fails.
      await db.rawQuery('SELECT count(*) FROM sqlite_master');
    } on DatabaseException {
      await db.close();
      throw DatasetKeyException();
    }
    final missing = await _missingIndexes(db);
    if (missing.isNotEmpty) {
      await db.close();
      final built = await _buildIndexes(path, password, missing);
      if (built) await onFileChanged?.call();
      try {
        db = await _opener(path, password: password);
      } on DatabaseException {
        throw DatasetOpenException('The data file could not be opened again.');
      }
    }
    try {
      // Keep the whole ward (about 15 MB for 27,000 voters) decrypted in memory
      // after the first scan, so later searches do not decrypt it all again.
      await db.rawQuery('PRAGMA cache_size = -$cachePageKb');
    } on DatabaseException {
      // only a speed-up
    }
    try {
      await _load(db);
    } catch (e) {
      await db.close();
      if (e is DatasetOpenException) rethrow;
      throw DatasetOpenException('Could not read the data file: $e');
    }
    _db = db;
    _dataset = DatasetInfo(
      id: _meta.datasetId.isNotEmpty ? _meta.datasetId : p.basename(path),
      name: _meta.datasetName.isNotEmpty ? _meta.datasetName : p.basename(path),
      electionType: _meta.electionType,
      version: _meta.datasetVersion,
    );
  }

  static final _createIndex = RegExp(
      r'^CREATE (?:UNIQUE )?INDEX (\w+)\s+ON \w+\s*\(', caseSensitive: false);

  /// The `build_indexes` statements of `app_meta` whose index is not there yet.
  static Future<List<String>> _missingIndexes(Database db) async {
    try {
      final rows = await db
          .rawQuery("SELECT value FROM app_meta WHERE key = 'build_indexes'");
      if (rows.isEmpty) return const [];
      final there = {
        for (final r in await db
            .rawQuery("SELECT name FROM sqlite_master WHERE type = 'index'"))
          '${r['name']}'
      };
      return [
        for (final sql in jsonDecode('${rows.first['value']}') as List)
          if (_createIndex.firstMatch('$sql') case final m?
              when !there.contains(m.group(1)))
            '$sql'
      ];
    } catch (_) {
      return const []; // no app_meta or a bad list: [_load] judges the file
    }
  }

  /// Makes the indexes in one transaction. Without them every search still works,
  /// only slowly, so a failure (phone full) does not stop the login; the next
  /// start tries again.
  Future<bool> _buildIndexes(
      String path, String? password, List<String> statements) async {
    Database? db;
    _indexing.value = 0;
    try {
      db = await writableOpener(path, password: password);
      await db.rawQuery('PRAGMA journal_mode = DELETE');
      await db.rawQuery('PRAGMA cache_size = -${CompactQueries.cacheKb}');
      await db.transaction((txn) async {
        for (var i = 0; i < statements.length; i++) {
          await txn.execute(statements[i]);
          _indexing.value = (i + 1) / statements.length;
        }
      });
      return true;
    } on DatabaseException {
      return false;
    } finally {
      await db?.close();
      _indexing.value = null;
    }
  }

  Future<void> close() async {
    final db = _db;
    _db = null;
    _dataset = null;
    _meta = const DatasetMeta({});
    _tableColumns = [];
    _config = [];
    _titleColumn = null;
    _subtitleColumn = null;
    _familyColumn = null;
    _mobileColumn = null;
    _compact = null;
    _idHits.clear();
    _addedDirty = true;
    _booths = null;
    if (db != null && db.isOpen) await db.close();
  }

  // -------------------------------------------------------------- loading

  /// What is wrong with a file's structure, or null when it matches the ward
  /// format. [tables] are the table names, [columns] the `voters` columns.
  static String? formatProblem(Set<String> tables, Set<String> columns,
      {Set<String>? configColumns}) {
    final missingTables = [
      for (final t in requiredTables)
        if (!tables.contains(t)) t
    ];
    if (missingTables.isNotEmpty) {
      return 'This data file is not in the ElecSarthi ward format. '
          'Missing tables: ${missingTables.join(', ')}.';
    }
    final missing = [
      for (final c in requiredVoterColumns)
        if (!columns.contains(c)) c
    ];
    if (missing.isNotEmpty) {
      return 'This data file is not in the ElecSarthi ward format. '
          'Missing columns in "voters": ${missing.join(', ')}.';
    }
    if (configColumns != null) {
      final missingCfg = [
        for (final c in requiredConfigColumns)
          if (!configColumns.contains(c)) c
      ];
      if (missingCfg.isNotEmpty) {
        return 'This data file is not in the ElecSarthi ward format. '
            'Missing columns in "app_config": ${missingCfg.join(', ')}.';
      }
    }
    return null;
  }

  Future<void> _load(Database db) async {
    final tables = {
      for (final r in await db
          .rawQuery("SELECT name FROM sqlite_master WHERE type IN ('table', 'view')"))
        '${r['name']}'
    };
    final info = tables.contains('voters')
        ? await db.rawQuery('PRAGMA table_info(voters)')
        : const <Map<String, Object?>>[];
    _tableColumns = [for (final r in info) r['name'] as String];
    final cfgInfo = tables.contains('app_config')
        ? await db.rawQuery('PRAGMA table_info(app_config)')
        : const <Map<String, Object?>>[];
    final problem = formatProblem(tables, _tableColumns.toSet(),
        configColumns: {for (final r in cfgInfo) r['name'] as String});
    if (problem != null) {
      _tableColumns = [];
      throw DatasetFormatException(problem);
    }

    _meta = DatasetMeta(await _readMeta(db));
    if (_meta.format.isNotEmpty) {
      if (!CompactQueries.formats.contains(_meta.format)) {
        _tableColumns = [];
        throw DatasetFormatException('This data file (${_meta.format}) needs a '
            'newer version of the app.');
      }
      _compact = await CompactQueries.open(db, _meta.values);
    }
    _config = await _readConfig(db);
    if (_config.isEmpty) {
      _tableColumns = [];
      throw DatasetFormatException(
          'This data file is not in the ElecSarthi ward format. '
          'The "app_config" table is empty.');
    }
    _titleColumn = _tableColumns.contains(_meta.titleColumn)
        ? _meta.titleColumn
        : 'name_hi';
    _subtitleColumn = _tableColumns.contains(_meta.subtitleColumn)
        ? _meta.subtitleColumn
        : 'name_en';
    _familyColumn = _tableColumns.contains(_meta.familyColumn)
        ? _meta.familyColumn
        : 'family_id';
    _mobileColumn =
        _tableColumns.contains(_meta.mobileColumn) ? _meta.mobileColumn : 'mobile';
    _idHits.clear();
    _addedDirty = true;
  }

  Future<Map<String, String>> _readMeta(Database db) async {
    final out = <String, String>{};
    try {
      for (final r in await db.rawQuery('SELECT key, value FROM app_meta')) {
        final k = r['key'];
        if (k != null) out['$k'] = '${r['value'] ?? ''}';
      }
    } on DatabaseException {
      // app_meta malformed: carry on with defaults.
    }
    return out;
  }

  Future<List<ColumnConfig>> _readConfig(Database db) async {
    final parsed = <ColumnConfig>[];
    final seen = <String>{};
    for (final r in await db.rawQuery('SELECT * FROM app_config')) {
      final name = '${r['column_name'] ?? ''}';
      if (!_tableColumns.contains(name) || !seen.add(name)) continue;
      final label = '${r['label'] ?? ''}'.trim();
      parsed.add(ColumnConfig(
        columnName: name,
        label: label.isEmpty ? name : label,
        slipLabel: '${r['slip_label'] ?? ''}'.trim(),
        slipLabelMt: '${r['slip_label_mt'] ?? ''}'.trim(),
        showInList: _flag(r['show_in_list']),
        showInDetail: _flag(r['show_in_detail']),
        searchable: _flag(r['searchable']),
        filterable: _flag(r['filterable']),
        printable: _flag(r['printable']),
        sortOrder: int.tryParse('${r['sort_order']}') ?? 1 << 30,
        slipOrder: r.containsKey('slip_order')
            ? int.tryParse('${r['slip_order']}')
            : null,
      ));
    }
    // List.sort is not stable, so tie-break on the original position.
    final order = {for (var i = 0; i < parsed.length; i++) parsed[i]: i};
    parsed.sort((a, b) {
      final c = a.sortOrder.compareTo(b.sortOrder);
      return c != 0 ? c : order[a]!.compareTo(order[b]!);
    });
    return parsed;
  }

  static bool _flag(Object? v) =>
      v == 1 || v == true || v == '1' || v == 1.0;

  // -------------------------------------------------------------- queries

  Database get _open {
    final db = _db;
    if (db == null || !db.isOpen) {
      throw StateError('No dataset is open.');
    }
    return db;
  }

  static String _q(String identifier) =>
      '"${identifier.replaceAll('"', '""')}"';

  static String _escapeLike(String s) => s
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');

  /// A voter ID typed in full or in part: 2-4 letters, then digits.
  /// Sorts after every character: the end of a "starts with" range.
  static final _maxChar = String.fromCharCode(0xFFFF);
  static final _idLike = RegExp(r'^[A-Za-z]{2,4}[0-9]{3,}$');
  static final _houseLike = RegExp(r'^[0-9]{1,5}$');

  /// Decides how [query] is matched. A voter-ID-looking query that hits the
  /// unique index is answered from the index alone (fast, exact match first);
  /// anything else is the word search. The decision is remembered per text.
  Future<_Plan> _plan(String query) async {
    final q = query.trim();
    if (!_idLike.hasMatch(q) || !_tableColumns.contains(idColumn)) {
      return const _Plan(null);
    }
    final up = q.toUpperCase();
    var hit = _idHits[up];
    if (hit == null) {
      final n = cipher.Sqflite.firstIntValue(await _open.rawQuery(
              'SELECT COUNT(*) FROM (SELECT 1 FROM voters WHERE ${_q(idColumn)} >= ? '
              'AND ${_q(idColumn)} < ? LIMIT 1)',
              [up, '$up$_maxChar'])) ??
          0;
      hit = n > 0;
      _idHits[up] = hit;
    }
    return _Plan(hit ? up : null);
  }

  /// WHERE clause: every word of [query] must be found in the searchable
  /// columns; every filter must match. Filters on unknown columns and empty
  /// filter values are ignored. [excludeColumn]'s filter is skipped.
  ///
  /// Words: a number of up to 5 digits is a house number (exact, or followed by
  /// a letter or "/": 12, 12A, 12/3); any other word is found anywhere in the
  /// searchable columns (case-insensitive for English).
  ({String where, List<Object?> args, String? rank, List<Object?> rankArgs})
      _where(
    String query,
    Map<String, Object?> filters,
    _Plan plan, {
    String? excludeColumn,
    String? query2,
  }) {
    final clauses = <String>[];
    final args = <Object?>[];
    final exact = <String>[];
    final exactArgs = <Object?>[];
    final similar = query2 != null && fuzzyActive;

    final id = plan.idPrefix;
    if (query2 != null) {
      // Two search boxes: box 1 = names, box 2 = house no / relative / voter ID.
      _addWords(query, [
        for (final c in nameBoxColumns)
          if (_tableColumns.contains(c)) c
      ], clauses, args,
          house: false,
          keyHi: similar ? keyNameHi : null,
          keyEn: similar ? keyNameEn : null,
          exact: exact,
          exactArgs: exactArgs);
      if (id != null) {
        clauses.add('(${_q(idColumn)} >= ? AND ${_q(idColumn)} < ?)');
        args.addAll([id, '$id$_maxChar']);
      } else {
        _addWords(query2, [
          for (final c in detailBoxColumns)
            if (_tableColumns.contains(c)) c
        ], clauses, args,
            house: _tableColumns.contains('house_no'),
            serial: _tableColumns.contains('serial_no'),
            keyHi: similar ? keyRelHi : null,
            keyEn: similar ? keyRelEn : null,
            exact: exact,
            exactArgs: exactArgs);
      }
    } else if (id != null) {
      clauses.add('(${_q(idColumn)} >= ? AND ${_q(idColumn)} < ?)');
      args.addAll([id, '$id$_maxChar']);
    } else {
      final cols = [for (final c in searchableColumns) c.columnName];
      _addWords(query, cols, clauses, args, house: cols.contains('house_no'));
    }

    filters.forEach((col, value) {
      if (col == hasMobileFilter) {
        if (value == true) {
          final c = _hasMobileClause();
          clauses.add(c.sql);
          args.addAll(c.args);
        }
        return;
      }
      if (col == ageGroupFilter) {
        final g = ageGroupByKey(value);
        if (g == null) return;
        if (g.max == null) {
          clauses.add('age >= ?');
          args.add(g.min);
        } else {
          clauses.add('age BETWEEN ? AND ?');
          args.addAll([g.min, g.max]);
        }
        return;
      }
      if (col == excludeColumn || !_tableColumns.contains(col)) return;
      if (value == null || (value is String && value.isEmpty)) return;
      clauses.add('${_q(col)} = ?');
      args.add(value);
    });

    return (
      where: clauses.isEmpty ? '' : 'WHERE ${clauses.join(' AND ')}',
      args: args,
      rank: exact.isEmpty ? null : exact.join(' AND '),
      rankArgs: exactArgs,
    );
  }

  /// Columns of search box 1 ("नाम / Name") and box 2 ("मकान नं. / पिता का नाम /
  /// EPIC").
  static const nameBoxColumns = ['name_hi', 'name_en'];
  static const detailBoxColumns = [
    'house_no',
    'relative_name_hi',
    'relative_name_en',
    'voter_id',
  ];

  /// ANDs every word of [text]: a number of up to 5 digits is a house number
  /// (when [house]), any other word is found anywhere in [cols].
  ///
  /// With [keyHi] / [keyEn] (the sound-alike key columns of these words) a word is
  /// also found when it only SOUNDS like the stored one. [exact] / [exactArgs]
  /// collect the plain "contains" test of every such word: a row that passes all of
  /// them is an exact match, the others are "similar" and sort below.
  /// [serial]: a number also matches the voter's serial number.
  void _addWords(
      String text, List<String> cols, List<String> clauses, List<Object?> args,
      {required bool house,
      bool serial = false,
      String? keyHi,
      String? keyEn,
      List<String>? exact,
      List<Object?>? exactArgs}) {
    for (final w in searchWords(text)) {
      if (house && _houseLike.hasMatch(w)) {
        if (serial) {
          clauses.add("(house_no = ? OR house_no GLOB ? OR serial_no = ?)");
          args.addAll([w, '$w[^0-9]*', int.parse(w)]);
        } else {
          clauses.add("(house_no = ? OR house_no GLOB ?)");
          args.addAll([w, '$w[^0-9]*']);
        }
        continue;
      }
      final where = _columnsFor(w, cols);
      if (where.isEmpty) continue;
      final e =
          '(${where.map((c) => "${_q(c)} LIKE ? ESCAPE '\\'").join(' OR ')})';
      final eArgs = List<Object?>.filled(where.length, '%${_escapeLike(w)}%');
      final keyCol = hasIndic(w) ? keyHi : keyEn;
      final key = keyCol == null ? '' : keyForWord(w);
      if (keyCol != null && key.length >= minSimilarKeyLength(w)) {
        clauses.add("($e OR ${_q(keyCol)} LIKE ? ESCAPE '\\')");
        args.addAll([...eArgs, '%${_escapeLike(key)}%']);
        exact?.add(e);
        exactArgs?.addAll(eArgs);
      } else {
        clauses.add(e);
        args.addAll(eArgs);
      }
    }
  }

  /// The searchable columns a [word] can match: a word with Latin letters or
  /// digits cannot be in a mother tongue (`*_hi`) column and a Hindi / Punjabi word cannot be
  /// in an English one, so each word scans half of the columns.
  static List<String> _columnsFor(String word, List<String> searchable) {
    final latin = word.runes.every((r) => r < 0x0900);
    final pick = [
      for (final c in searchable)
        if (latin ? !c.endsWith('_hi') : !(c.endsWith('_en') || c == 'house_no' || c == 'voter_id')) c
    ];
    return pick.isEmpty ? searchable : pick;
  }

  /// SQL for "has a mobile number": the data column looks like a number, or the
  /// voter's key is one of the numbers added on the device ([_addedKeys]).
  ({String sql, List<Object?> args}) _hasMobileClause() {
    final e = _q(idColumn);
    final key = "(CASE WHEN $e IS NOT NULL AND trim($e) != '' THEN trim($e) "
        "ELSE 'r:' || rowid END)";
    final m = _mobileColumn == null ? null : _q(_mobileColumn!);
    final parts = <String>[
      if (m != null)
        "($m IS NOT NULL AND length(trim($m)) >= 10 AND trim($m) GLOB '*[0-9]*')",
      if (_addedKeys.isNotEmpty)
        '$key IN (${List.filled(_addedKeys.length, '?').join(',')})',
    ];
    return (
      sql: parts.isEmpty ? '0' : '(${parts.join(' OR ')})',
      args: [..._addedKeys],
    );
  }

  /// Reads the keys of numbers added on the device when that filter is on and
  /// numbers changed since last time. (A read-only database cannot take a temp
  /// table, so the keys travel as query parameters.)
  Future<void> _syncAdded(Map<String, Object?> filters) async {
    if (filters[hasMobileFilter] != true || !_addedDirty) return;
    final keys = (await addedKeysProvider?.call() ?? <String>{}).toList()..sort();
    _addedKeys = keys.length > maxAddedKeysInQuery
        ? keys.sublist(0, maxAddedKeysInQuery)
        : keys;
    _addedDirty = false;
  }

  CompactSearch _compactSearch(
          String query, String? query2, Map<String, Object?> filters) =>
      CompactSearch(
          query: query,
          query2: query2 ?? '',
          filters: filters,
          fuzzy: fuzzy,
          addedKeys: _addedKeys);

  /// One page of matches in the order the data was prepared in (part, serial);
  /// a voter ID typed in full comes first.
  ///
  /// [query2] switches on the two-box search ([nameBoxColumns],
  /// [detailBoxColumns]): [query] is the name box and [query2] the other one.
  /// Without it [query] searches every searchable column.
  Future<List<Voter>> search({
    String query = '',
    String? query2,
    Map<String, Object?> filters = const {},
    int limit = 50,
    int offset = 0,
  }) async {
    await _syncAdded(filters);
    final compact = _compact;
    if (compact != null) {
      return compact.search(_compactSearch(query, query2, filters),
          limit < 1 ? 1 : limit, offset < 0 ? 0 : offset);
    }
    final plan = await _plan(query2 ?? query);
    final w = _where(query, filters, plan, query2: query2);
    final id = plan.idPrefix;
    final order = [
      if (id != null) '(${_q(idColumn)} = ?) DESC',
      if (w.rank != null) '__ex DESC', // exact matches first, similar-sounding below
      'rowid',
    ];
    final rows = await _open.rawQuery(
      'SELECT rowid AS __rid, ${w.rank == null ? '' : '(${w.rank}) AS __ex, '}* '
      'FROM voters ${w.where} ORDER BY ${order.join(', ')} LIMIT ? OFFSET ?',
      [
        ...w.rankArgs,
        ...w.args,
        ?id,
        limit < 1 ? 1 : limit,
        offset < 0 ? 0 : offset
      ],
    );
    return rows.map(_toVoter).toList();
  }

  /// Total number of matches (same query/filters as [search]).
  Future<int> count({
    String query = '',
    String? query2,
    Map<String, Object?> filters = const {},
  }) async {
    await _syncAdded(filters);
    final compact = _compact;
    if (compact != null) {
      return compact.count(_compactSearch(query, query2, filters));
    }
    final w =
        _where(query, filters, await _plan(query2 ?? query), query2: query2);
    return cipher.Sqflite.firstIntValue(await _open
            .rawQuery('SELECT COUNT(*) FROM voters ${w.where}', w.args)) ??
        0;
  }

  /// Distinct non-empty values of [column] for a filter dropdown. Honours the
  /// search text and the other active [filters], but not [column]'s own filter
  /// (so the user can still change it). Unknown column → empty list.
  Future<List<Object>> distinctValues(
    String column, {
    String query = '',
    String? query2,
    Map<String, Object?> filters = const {},
  }) async =>
      [
        for (final o in await filterOptions(column,
            query: query, query2: query2, filters: filters))
          o.value
      ];

  /// Like [distinctValues] with the text to show: the booth (`ps_no`) comes with
  /// its polling station name, sections are in natural order (1, 2, ... 10).
  Future<List<FilterOption>> filterOptions(
    String column, {
    String query = '',
    String? query2,
    Map<String, Object?> filters = const {},
  }) async {
    if (!_tableColumns.contains(column)) return [];
    await _syncAdded(filters);
    final compact = _compact;
    if (compact != null) {
      return _naturalOrder(await compact.options(
          column, _compactSearch(query, query2, filters)));
    }
    final w = _where(query, filters, await _plan(query2 ?? query),
        excludeColumn: column, query2: query2);
    final c = _q(column);
    final extra = "$c IS NOT NULL AND $c != ''";
    final where = w.where.isEmpty ? 'WHERE $extra' : '${w.where} AND $extra';
    final withName =
        column == 'ps_no' && _tableColumns.contains('polling_station');
    final rows = await _open.rawQuery(
        withName
            ? 'SELECT $c AS v, MIN(polling_station) AS n FROM voters $where '
                'GROUP BY $c ORDER BY $c'
            : 'SELECT DISTINCT $c AS v FROM voters $where ORDER BY v',
        w.args);
    final out = [
      for (final r in rows)
        FilterOption(
            r['v']!,
            withName && '${r['n'] ?? ''}'.trim().isNotEmpty
                ? '${r['v']} — ${r['n']}'.trim()
                : '${r['v']}')
    ];
    return _naturalOrder(out);
  }

  static List<FilterOption> _naturalOrder(List<FilterOption> out) {
    if (out.any((o) => o.value is String)) {
      out.sort((a, b) => naturalCompare('${a.value}', '${b.value}'));
    }
    return out;
  }

  /// Compares texts that start with a number as numbers ("2-x" < "10-x").
  static int naturalCompare(String a, String b) {
    final ma = RegExp(r'^\s*(\d+)').firstMatch(a);
    final mb = RegExp(r'^\s*(\d+)').firstMatch(b);
    if (ma != null && mb != null) {
      final c = int.parse(ma.group(1)!).compareTo(int.parse(mb.group(1)!));
      if (c != 0) return c;
    }
    return a.compareTo(b);
  }

  /// Number of voters with [familyId].
  Future<int> familyCount(String familyId) async {
    final fam = _familyColumn;
    if (fam == null || familyId.isEmpty) return 0;
    final compact = _compact;
    if (compact != null) return compact.familyCount(familyId);
    return cipher.Sqflite.firstIntValue(await _open.rawQuery(
            'SELECT COUNT(*) FROM voters WHERE ${_q(fam)} = ?', [familyId])) ??
        0;
  }

  /// One page of the voters sharing [familyId] (large households are paged).
  Future<List<Voter>> familyPage(String familyId,
      {int limit = 50, int offset = 0}) async {
    final fam = _familyColumn;
    if (fam == null || familyId.isEmpty) return [];
    final compact = _compact;
    if (compact != null) {
      return compact.family(familyId,
          limit: limit < 1 ? 1 : limit, offset: offset < 0 ? 0 : offset);
    }
    final rows = await _open.rawQuery(
        'SELECT rowid AS __rid, * FROM voters WHERE ${_q(fam)} = ? '
        'ORDER BY rowid LIMIT ? OFFSET ?',
        [familyId, limit < 1 ? 1 : limit, offset < 0 ? 0 : offset]);
    return rows.map(_toVoter).toList();
  }

  /// All voters sharing [familyId] in the family column, in insert order.
  Future<List<Voter>> familyMembers(String familyId) async {
    final fam = _familyColumn;
    if (fam == null || familyId.isEmpty) return [];
    final compact = _compact;
    if (compact != null) return compact.family(familyId);
    final rows = await _open.rawQuery(
        'SELECT rowid AS __rid, * FROM voters WHERE ${_q(fam)} = ? ORDER BY rowid',
        [familyId]);
    return rows.map(_toVoter).toList();
  }

  /// Family of [voter] (including the voter); just the voter if it has none.
  Future<List<Voter>> familyOf(Voter voter) async {
    final fam = _familyColumn;
    if (fam == null) return [voter];
    final id = voter.text(fam);
    if (id.isEmpty) return [voter];
    return familyMembers(id);
  }

  // -------------------------------------------------- voted marks, booths

  /// Changes when a voter can have another row number than before (the build writes `rows_id`).
  /// Two phones with the same text have the same voters in the same rows.
  String get dataFingerprint {
    final id = (_meta.values['rows_id'] ?? '').trim();
    return id.isNotEmpty
        ? id
        : [
            _meta.datasetVersion,
            _meta.voterCount,
            _meta.values['created_on'] ?? ''
          ].join('|');
  }

  /// The voters with one of these voter IDs (an ID can be there more than once).
  Future<List<Voter>> votersById(List<String> voterIds) async {
    final out = <Voter>[];
    for (var i = 0; i < voterIds.length; i += 400) {
      final ids = voterIds.sublist(i, i + 400 > voterIds.length ? voterIds.length : i + 400);
      final marks = List.filled(ids.length, '?').join(',');
      final rows = await _open.rawQuery(
          _compact == null
              ? 'SELECT rowid AS __rid, * FROM voters WHERE voter_id IN ($marks) ORDER BY rowid'
              : 'SELECT id AS __rid, * FROM voters WHERE id IN '
                  '(SELECT id FROM v WHERE voter_id IN ($marks)) ORDER BY id',
          ids);
      out.addAll(rows.map(_toVoter));
    }
    return out;
  }

  /// The voters at this place of the roll.
  Future<List<Voter>> votersAt(String part, String serial) async {
    final p = int.tryParse(part), s = int.tryParse(serial);
    if (p == null || s == null) return [];
    final rows = await _open.rawQuery(
        _compact == null
            ? 'SELECT rowid AS __rid, * FROM voters WHERE part_no = ? AND serial_no = ?'
            : 'SELECT id AS __rid, * FROM voters WHERE id IN (SELECT id FROM v WHERE '
                'place IN (SELECT id FROM p WHERE part_no = ?) AND serial_no = ? '
                'AND id BETWEEN (SELECT min(first_id) FROM p WHERE part_no = ?) '
                'AND (SELECT max(last_id) FROM p WHERE part_no = ?))',
        _compact == null ? [p, s] : [p, s, p, p]);
    return rows.map(_toVoter).toList();
  }

  Future<BoothIndex>? _booths;

  /// The booths with their voters; computed once and kept while the data is open.
  Future<BoothIndex> boothIndex() {
    final db = _open;
    return _booths ??= _readBooths(db).onError((Object e, StackTrace s) {
      _booths = null; // try again next time
      Error.throwWithStackTrace(e, s);
    });
  }

  Future<BoothIndex> _readBooths(Database db) async {
    int? number(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}'.trim());
    final compact = _compact != null;
    final names = {
      for (final r in await db.rawQuery('SELECT ps_no, min(polling_station) AS name '
          'FROM ${compact ? 'p' : 'voters'} GROUP BY ps_no'))
        number(r['ps_no']): '${r['name'] ?? ''}'.trim()
    };
    if (compact) {
      // The list of places knows its first and last row. When the booths do not overlap (rows are
      // in part order, so nearly always) the voters themselves need not be read at all.
      final ranges = await db.rawQuery('SELECT ps_no, min(first_id) AS a, max(last_id) AS b '
          'FROM p WHERE first_id IS NOT NULL GROUP BY ps_no ORDER BY a');
      final runs = <({int first, int? number, int voters})>[];
      var last = 0;
      for (final r in ranges) {
        final a = (r['a'] as num).toInt(), b = (r['b'] as num).toInt();
        if (a != last + 1) break; // overlaps (or a gap): count voter by voter
        runs.add((first: a, number: number(r['ps_no']), voters: b - a + 1));
        last = b;
      }
      if (runs.isNotEmpty && runs.length == ranges.length) {
        return BoothIndex.of(runs, names, last);
      }
    }
    // Every row where the booth changes, in one pass over the voters.
    final source = compact
        ? 'SELECT v.id AS id, p.ps_no AS b FROM v CROSS JOIN p ON p.id = v.place'
        : 'SELECT rowid AS id, ps_no AS b FROM voters';
    final changes = await db.rawQuery('SELECT id, b, n FROM (SELECT id, b, '
        'lag(b, 1, -1) OVER w AS before, row_number() OVER w AS n '
        'FROM ($source) WINDOW w AS (ORDER BY id)) WHERE b IS NOT before');
    final size = (await db.rawQuery('SELECT count(*) AS n, max(${compact ? 'id' : 'rowid'}) AS last '
            'FROM ${compact ? 'v' : 'voters'}'))
        .first;
    final total = (size['n'] as num?)?.toInt() ?? 0;
    return BoothIndex.of([
      for (final (i, r) in changes.indexed)
        (
          first: (r['id'] as num).toInt(),
          number: number(r['b']),
          voters: (i + 1 < changes.length ? (changes[i + 1]['n'] as num).toInt() : total + 1) -
              (r['n'] as num).toInt(),
        )
    ], names, (size['last'] as num?)?.toInt() ?? 0);
  }

  Voter _toVoter(Map<String, Object?> row) {
    final values = Map<String, Object?>.of(row)
      ..remove('__rid')
      ..remove('__ex');
    return Voter((row['__rid'] as num).toInt(), values,
        similar: row.containsKey('__ex') && row['__ex'] == 0);
  }
}
