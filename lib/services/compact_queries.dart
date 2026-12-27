import 'package:sqflite_sqlcipher/sqlite_api.dart';

import '../models/voter.dart';
import '../models/ward_schema.dart';
import 'search_keys.dart';
import 'voter_repository.dart';

/// A search, already split off from the screen: what [CompactQueries] answers.
class CompactSearch {
  const CompactSearch({
    required this.query,
    required this.query2,
    required this.filters,
    required this.fuzzy,
    required this.addedKeys,
  });

  /// Box 1 (name) and box 2 (house no / relative / voter ID).
  final String query;
  final String query2;
  final Map<String, Object?> filters;
  final bool fuzzy;

  /// Voter keys with a number added on the device ("has phone" filter).
  final List<String> addedKeys;
}

class _Where {
  final clauses = <String>[];
  final args = <Object?>[];

  /// The "really contains the word" test; false = only sounds alike.
  final exact = <String>[];
  final exactArgs = <Object?>[];
  String? idPrefix;

  String get sql => clauses.isEmpty ? '' : 'WHERE ${clauses.join(' AND ')}';
}

/// Searches a file in the compact format (`tools/compact_db.py`): one Vidhan
/// Sabha constituency with up to 8-10 lakh voters.
///
/// Gives the SAME results in the same order as the ward searches of
/// [VoterRepository], but looks words up in the small lists of different names
/// (`n`) and house numbers (`h`) and follows an index to the voters, instead of
/// reading every voter. Table and index names must match `tools/compact_db.py`.
class CompactQueries {
  CompactQueries._(
      this._db, this._total, this._familySpan, this._namesUpper, this._prefixes);

  /// `app_meta` `format` values this app can read: with its indexes, and as it
  /// is shipped (the app makes them, see [VoterRepository.open]).
  static const formats = {'compact-1', 'compact-2'};

  /// Page cache in KB: most of the lists and indexes stay decrypted in memory.
  static const cacheKb = 48000;

  /// Matching voter ids read at once (200 pages of 25). Turning pages inside a
  /// block does not search again.
  static const blockSize = 5000;

  /// Same text as `STD_EPIC_GLOB` in compact_db.py (the partial index needs it).
  static const _stdEpic =
      '[A-Z][A-Z][A-Z][0-9][0-9][0-9][0-9][0-9][0-9][0-9]';

  static const _placeColumns = {
    'ward_no', 'part_no', 'ps_no', 'polling_station', 'section', 'town',
    'police_station', 'tehsil', 'district', 'pin_code', //
  };

  static final _maxChar = String.fromCharCode(0xFFFF);
  static final _idLike = RegExp(r'^[A-Za-z]{2,4}[0-9]{3,}$');
  static final _houseLike = RegExp(r'^[0-9]{1,5}$');
  static final _epicPart = RegExp(r'^([A-Z]{0,3})([0-9]{0,7})$');
  static final _latinLetter = RegExp('[A-Za-z]');

  final Database _db;
  final int _total;
  final int _familySpan;
  final bool _namesUpper;

  /// The first three letters of the voter IDs in this file.
  final List<String> _prefixes;

  /// Family id text -> number of its first voter, for the voters shown so far.
  final Map<String, int> _families = {};

  String? _blockKey;
  int _blockStart = 0;
  List<int> _block = const [];

  static Future<CompactQueries> open(
      Database db, Map<String, String> meta) async {
    try {
      await db.rawQuery('PRAGMA cache_size = -$cacheKb');
    } on DatabaseException {
      // only a speed-up
    }
    final total = await db.rawQuery('SELECT max(id) AS n FROM v');
    final prefixes = await db.rawQuery('SELECT pfx FROM epfx ORDER BY pfx');
    return CompactQueries._(
      db,
      (total.first['n'] as num?)?.toInt() ?? 0,
      int.tryParse(meta['family_span'] ?? '') ?? 1 << 30,
      meta['names_upper'] == '1',
      [for (final r in prefixes) '${r['pfx']}'],
    );
  }

  // ------------------------------------------------------------- WHERE

  static List<String> _words(String text) =>
      text.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();

  static bool _ascii(String w) => w.runes.every((r) => r < 0x80);
  static bool _latin(String w) => w.runes.every((r) => r < 0x0900);

  static String _like(String s) =>
      '%${s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_')}%';

  /// "The name contains [w]" on the name list `n`. `instr` is several times
  /// faster than LIKE; it is used where upper/lower case cannot matter.
  (String, Object) _nameTest(String w) {
    if (!_latin(w)) {
      return _latinLetter.hasMatch(w)
          ? ("hi LIKE ? ESCAPE '\\'", _like(w))
          : ('instr(hi, ?) > 0', w);
    }
    return _namesUpper && _ascii(w)
        ? ('instr(en, ?) > 0', w.toUpperCase())
        : ("en LIKE ? ESCAPE '\\'", _like(w));
  }

  /// The sound-alike test of [w] on `n`, or null when the word is too short.
  static (String, Object)? _soundTest(String w) {
    final key = keyForWord(w);
    if (key.length < minSimilarKeyLength(w)) return null;
    return ('instr(${hasDevanagari(w) ? 'kh' : 'ke'}, ?) > 0', key);
  }

  /// Every word of [words] is in the name ([column] `name`) or the relative's
  /// name (`rel`).
  void _addNames(_Where out, String column, List<String> words, bool fuzzy) {
    if (words.isEmpty) return;
    final all = <String>[], exact = <String>[];
    final allArgs = <Object?>[], exactArgs = <Object?>[];
    for (final w in words) {
      final (test, arg) = _nameTest(w);
      final sound = fuzzy ? _soundTest(w) : null;
      if (sound == null) {
        all.add(test);
        allArgs.add(arg);
      } else {
        all.add('($test OR ${sound.$1})');
        allArgs.addAll([arg, sound.$2]);
        exact.add(test);
        exactArgs.add(arg);
      }
    }
    out.clauses
        .add('v.$column IN (SELECT id FROM n WHERE ${all.join(' AND ')})');
    out.args.addAll(allArgs);
    if (exact.isNotEmpty) {
      out.exact
          .add('v.$column IN (SELECT id FROM n WHERE ${exact.join(' AND ')})');
      out.exactArgs.addAll(exactArgs);
    }
  }

  /// "The voter ID contains [w]", as index ranges where possible. Ordinary IDs
  /// are 3 letters + 7 digits; the few others have their own small index.
  (List<String>, List<Object?>) _epicTests(String w) {
    final tests = <String>[];
    final args = <Object?>[];
    final up = w.toUpperCase();
    final m = _epicPart.firstMatch(up);
    if (m != null) {
      final letters = m.group(1)!, digits = m.group(2)!;
      if (letters.isEmpty && digits.length == 7 && _prefixes.length <= 500) {
        if (_prefixes.isNotEmpty) {
          tests.add(
              'v.voter_id IN (${List.filled(_prefixes.length, '?').join(',')})');
          args.addAll([for (final p in _prefixes) '$p$digits']);
        }
      } else {
        final hits = [
          for (final p in _prefixes)
            if (digits.isEmpty ? p.contains(letters) : p.endsWith(letters)) p
        ];
        if (letters.isEmpty || hits.length > 40) {
          tests.add('instr(v.voter_id, ?) > 0');
          args.add(up);
        } else {
          for (final p in hits) {
            tests.add('(v.voter_id >= ? AND v.voter_id < ?)');
            args.addAll(['$p$digits', '$p$digits$_maxChar']);
          }
        }
      }
    }
    tests.add("v.id IN (SELECT id FROM v WHERE voter_id NOT GLOB '$_stdEpic' "
        "AND voter_id LIKE ? ESCAPE '\\')");
    args.add(_like(w));
    return (tests, args);
  }

  Future<_Where> _where(CompactSearch s, {String? excludeColumn}) async {
    final out = _Where();
    _addNames(out, 'name', _words(s.query), s.fuzzy);

    final id = s.query2.trim().toUpperCase();
    if (_idLike.hasMatch(id)) {
      final hit = await _db.rawQuery(
          'SELECT 1 FROM v WHERE voter_id >= ? AND voter_id < ? LIMIT 1',
          [id, '$id$_maxChar']);
      if (hit.isNotEmpty) out.idPrefix = id;
    }
    if (out.idPrefix != null) {
      out.clauses.add('(v.voter_id >= ? AND v.voter_id < ?)');
      out.args.addAll([id, '$id$_maxChar']);
    } else {
      final relatives = <String>[];
      for (final w in _words(s.query2)) {
        if (_houseLike.hasMatch(w)) {
          // house 12 = 12, 12A, 12/3 (not 112), or serial number 12
          out.clauses.add('(v.house IN (SELECT id FROM h WHERE no = ? '
              'OR no GLOB ?) OR v.serial_no = ?)');
          out.args.addAll([w, '$w[^0-9]*', int.parse(w)]);
        } else if (!_latin(w)) {
          relatives.add(w); // a Hindi word can only be the relative's name
        } else {
          final (test, arg) = _nameTest(w);
          final sound = s.fuzzy ? _soundTest(w) : null;
          final (epic, epicArgs) = _epicTests(w);
          final rest = [
            "v.house IN (SELECT id FROM h WHERE no LIKE ? ESCAPE '\\')",
            ...epic
          ].join(' OR ');
          final restArgs = [_like(w), ...epicArgs];
          final exact = '(v.rel IN (SELECT id FROM n WHERE $test) OR $rest)';
          if (sound == null) {
            out.clauses.add(exact);
            out.args.addAll([arg, ...restArgs]);
          } else {
            out.clauses.add('(v.rel IN (SELECT id FROM n WHERE $test '
                'OR ${sound.$1}) OR $rest)');
            out.args.addAll([arg, sound.$2, ...restArgs]);
            out.exact.add(exact);
            out.exactArgs.addAll([arg, ...restArgs]);
          }
        }
      }
      _addNames(out, 'rel', relatives, s.fuzzy);
    }

    final place = <String>[];
    final placeArgs = <Object?>[];
    s.filters.forEach((col, value) {
      if (value == null || value == '' || col == excludeColumn) return;
      if (col == VoterRepository.hasMobileFilter) {
        if (value == true) _addHasMobile(out, s.addedKeys);
      } else if (col == VoterRepository.ageGroupFilter) {
        final g = ageGroupByKey(value);
        if (g == null) return;
        out.clauses.add(g.max == null ? 'v.age >= ?' : 'v.age BETWEEN ? AND ?');
        out.args.addAll([g.min, if (g.max != null) g.max]);
      } else if (col == 'gender') {
        out.clauses.add('v.sex IN (SELECT id FROM g WHERE hi = ?)');
        out.args.add(value);
      } else if (_placeColumns.contains(col)) {
        place.add('$col = ?');
        placeArgs.add(value);
      } else if (requiredVoterColumns.contains(col)) {
        out.clauses.add('v.id IN (SELECT id FROM voters WHERE $col = ?)');
        out.args.add(value);
      }
    });
    if (place.isNotEmpty) {
      // Voters are stored part by part: only that stretch of the file is read.
      final w = place.join(' AND ');
      out.clauses.add('v.id BETWEEN (SELECT min(first_id) FROM p WHERE $w) '
          'AND (SELECT max(last_id) FROM p WHERE $w)');
      out.clauses.add('v.place IN (SELECT id FROM p WHERE $w)');
      out.args.addAll([...placeArgs, ...placeArgs, ...placeArgs]);
    }
    return out;
  }

  static void _addHasMobile(_Where out, List<String> addedKeys) {
    final ids = <String>[];
    final rows = <int>[];
    for (final k in addedKeys) {
      final row = k.startsWith('r:') ? int.tryParse(k.substring(2)) : null;
      if (row == null) {
        ids.add(k);
      } else {
        rows.add(row);
      }
    }
    out.clauses.add('(${[
      '(v.mobile IS NOT NULL AND length(trim(v.mobile)) >= 10 '
          "AND trim(v.mobile) GLOB '*[0-9]*')",
      if (ids.isNotEmpty)
        'v.voter_id IN (${List.filled(ids.length, '?').join(',')})',
      if (rows.isNotEmpty)
        "(v.voter_id = '' AND v.id IN (${rows.join(',')}))",
    ].join(' OR ')})');
    out.args.addAll(ids);
  }

  // ------------------------------------------------------------ results

  static String _key(CompactSearch s) {
    final f = [for (final e in s.filters.entries) '${e.key}=${e.value}']..sort();
    return [
      s.query.trim(),
      s.query2.trim(),
      '${s.fuzzy}',
      ...f,
      if (s.filters[VoterRepository.hasMobileFilter] == true) ...s.addedKeys,
    ].join('\u0001');
  }

  /// Ids of matches [start] ... [start] + [blockSize]; negative = only
  /// sounds alike.
  Future<List<int>> _ids(CompactSearch s, int start) async {
    final w = await _where(s);
    if (w.clauses.isEmpty) {
      // everybody: the ids are simply 1, 2, 3 ...
      return [
        for (var i = start + 1; i <= _total && i <= start + blockSize; i++) i
      ];
    }
    final rank = w.exact.isEmpty ? '1' : '(${w.exact.join(' AND ')})';
    final order = [
      if (w.idPrefix != null) '(v.voter_id = ?) DESC',
      if (w.exact.isNotEmpty) 'x DESC',
      'v.id',
    ].join(', ');
    final rows = await _db.rawQuery(
      'SELECT group_concat(CASE WHEN x THEN id ELSE -id END) AS ids FROM '
      '(SELECT v.id AS id, $rank AS x FROM v ${w.sql} '
      'ORDER BY $order LIMIT ? OFFSET ?)',
      [...w.exactArgs, ...w.args, ?w.idPrefix, blockSize, start],
    );
    final text = '${rows.first['ids'] ?? ''}';
    return text.isEmpty
        ? const []
        : [for (final x in text.split(',')) int.parse(x)];
  }

  Future<List<Voter>> search(CompactSearch s, int limit, int offset) async {
    final key = _key(s);
    final start = offset - offset % blockSize;
    final List<int> block;
    if (key == _blockKey && start == _blockStart) {
      block = _block;
    } else {
      block = await _ids(s, start);
      _blockKey = key;
      _blockStart = start;
      _block = block;
    }
    final page = block.skip(offset - start).take(limit).toList();
    final missing = limit - page.length;
    if (missing > 0 && page.isNotEmpty && block.length == blockSize) {
      // a page across two blocks
      page.addAll((await _ids(s, start + blockSize)).take(missing));
    }
    return _voters(page);
  }

  Future<int> count(CompactSearch s) async {
    if (_blockKey == _key(s) &&
        _block.length < blockSize &&
        (_blockStart == 0 || _block.isNotEmpty)) {
      return _blockStart + _block.length; // the block holds the last match
    }
    final w = await _where(s);
    if (w.clauses.isEmpty) return _total;
    final rows =
        await _db.rawQuery('SELECT COUNT(*) AS n FROM v ${w.sql}', w.args);
    return (rows.first['n'] as num).toInt();
  }

  /// The full rows of [ids], in that order.
  Future<List<Voter>> _voters(List<int> ids) async {
    if (ids.isEmpty) return [];
    final rows = await _db.rawQuery(
        'SELECT voters.*, (SELECT v.family FROM v WHERE v.id = voters.id) '
        'AS __family FROM voters '
        'WHERE id IN (${ids.map((i) => i.abs()).join(',')})');
    final byId = {for (final r in rows) (r['id'] as num).toInt(): r};
    return [
      for (final i in ids)
        if (byId[i.abs()] case final row?) _voter(row, similar: i < 0)
    ];
  }

  Voter _voter(Map<String, Object?> row, {bool similar = false}) {
    final values = Map<String, Object?>.of(row);
    final family = values.remove('__family');
    if (family is num) _families['${values['family_id']}'] = family.toInt();
    return Voter((values['id'] as num).toInt(), values, similar: similar);
  }

  /// Values of a filter with the text to show (see
  /// [VoterRepository.filterOptions]).
  Future<List<FilterOption>> options(String column, CompactSearch s) async {
    final w = await _where(s, excludeColumn: column);
    final String from, col;
    if (_placeColumns.contains(column) || column == 'gender') {
      final list = column == 'gender' ? 'g' : 'p';
      final link = column == 'gender' ? 'sex' : 'place';
      col = column == 'gender' ? 'hi' : column;
      from = w.clauses.isEmpty
          ? '$list WHERE 1'
          : '$list WHERE id IN (SELECT v.$link FROM v ${w.sql})';
    } else if (requiredVoterColumns.contains(column)) {
      col = column;
      from = 'voters WHERE id IN (SELECT v.id FROM v ${w.sql})';
    } else {
      return [];
    }
    final name = column == 'ps_no' ? 'min(polling_station)' : 'NULL';
    final rows = await _db.rawQuery(
        "SELECT $col AS v, $name AS n FROM $from AND $col IS NOT NULL "
        "AND $col != '' GROUP BY $col ORDER BY $col",
        w.args);
    return [
      for (final r in rows)
        FilterOption(
            r['v']!,
            '${r['n'] ?? ''}'.trim().isEmpty
                ? '${r['v']}'
                : '${r['v']} — ${r['n']}'.trim())
    ];
  }

  // ------------------------------------------------------------- family

  /// The number of the family's first voter; members are stored close after it.
  Future<int?> _familyRef(String familyId) async {
    final known = _families[familyId];
    if (known != null) return known;
    final rows = await _db.rawQuery(
        'SELECT family FROM v WHERE id = '
        '(SELECT id FROM voters WHERE family_id = ? LIMIT 1)',
        [familyId]);
    return rows.isEmpty ? null : (rows.first['family'] as num?)?.toInt();
  }

  static const _familyWhere = 'family = ? AND id BETWEEN ? AND ?';

  Future<int> familyCount(String familyId) async {
    final f = await _familyRef(familyId);
    if (f == null) return 0;
    final rows = await _db.rawQuery(
        'SELECT COUNT(*) AS n FROM v WHERE $_familyWhere',
        [f, f, f + _familySpan]);
    return (rows.first['n'] as num).toInt();
  }

  /// Members in data order; [limit] null = all of them.
  Future<List<Voter>> family(String familyId, {int? limit, int offset = 0}) async {
    final f = await _familyRef(familyId);
    if (f == null) return [];
    final rows = await _db.rawQuery(
        'SELECT id FROM v WHERE $_familyWhere ORDER BY id LIMIT ? OFFSET ?',
        [f, f, f + _familySpan, limit ?? -1, offset]);
    return _voters([for (final r in rows) (r['id'] as num).toInt()]);
  }
}
