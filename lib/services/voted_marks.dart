import 'dart:math';

import 'package:flutter/foundation.dart';

import '../models/voter.dart';
import 'booths.dart';
import 'mobile_numbers.dart';
import 'vote_report.dart';
import 'voter_repository.dart';

/// Who has voted, as marked by the worker on THIS phone.
///
/// The row numbers of the marked voters are kept in memory, so every screen can ask
/// [isMarked] while it draws; they listen to this object and show a change at once. The marks are
/// saved in the encrypted numbers store (never in the read-only voter data) and survive logout,
/// restart and a new APK. When the data has other row numbers than before, every mark is matched
/// again by voter ID.
///
/// It also keeps the reports of other phones, for the booth results.
class VotedMarks extends ChangeNotifier {
  VotedMarks(this.repository, this.store);

  final VoterRepository repository;
  final NumberStore store;

  static const _dataKey = 'voted_data';
  static const _phoneKey = 'phone_id';
  static const _workerKey = 'worker_name';

  Set<int> _rows = {};
  bool _ready = false;
  Uint8List? _key;
  List<PhoneReport> _reports = const [];

  /// True when marks can be read and changed (logged in, store open).
  bool get ready => _ready && store.isOpen;

  int get count => _rows.length;
  bool isMarked(Voter v) => _rows.contains(v.rowId);
  int countOf(List<Voter> voters) => voters.where(isMarked).length;

  /// Reads the marks after login. [key] = the key of the numbers store.
  Future<void> load(Uint8List key) async {
    clear();
    final data = repository.dataFingerprint;
    final saved = await store.getInfo(_dataKey);
    if (saved != data) {
      final marks = await store.votedMarks();
      await store.replaceVoted(await _rematch(marks), (_dataKey, data));
    }
    _rows = await store.votedRows();
    _reports = await store.reports();
    _key = key;
    _ready = true;
    notifyListeners();
  }

  /// Forgets everything in memory (logout). The saved marks stay.
  void clear() {
    _rows = {};
    _reports = const [];
    _key = null;
    _ready = false;
    notifyListeners();
  }

  // ---------------------------------------------------- reports, booth results

  /// The reports of other phones that were added here, by worker name.
  List<PhoneReport> get reports => _reports;

  /// False for a report made with another version of the voter data: its row numbers mean other
  /// voters, so it is listed but not counted.
  bool isCurrent(PhoneReport r) => r.dataId == repository.dataFingerprint;

  /// Marked voters per booth over this phone and every current report, each voter once.
  Future<({BoothIndex index, List<int> perBooth, int total})> results() async {
    final index = await repository.boothIndex();
    final c = index.count([
      _rows,
      for (final r in _reports)
        if (isCurrent(r)) unpackRows(r.marks)
    ]);
    return (index: index, perBooth: c.perBooth, total: c.total);
  }

  /// The name this phone's worker gave for the reports, or null.
  Future<String?> workerName() => store.getInfo(_workerKey);
  Future<void> setWorkerName(String name) => store.setInfo(_workerKey, name);

  Future<String> _phoneId() async {
    final saved = await store.getInfo(_phoneKey);
    if (saved != null) return saved;
    final random = Random.secure();
    final id = [
      for (var i = 0; i < 8; i++) random.nextInt(256).toRadixString(16).padLeft(2, '0')
    ].join();
    await store.setInfo(_phoneKey, id);
    return id;
  }

  VoteReportCodec _codec() {
    final key = _key;
    if (!ready || key == null) {
      throw const ReportException('Log out, log in again and try once more.');
    }
    return VoteReportCodec(key);
  }

  /// The message with this phone's own marks (never those of other phones).
  Future<String> myReport() async => _codec().encode(
      PhoneReport(
          phoneId: await _phoneId(),
          name: await workerName() ?? '',
          createdAt: DateTime.now().millisecondsSinceEpoch,
          dataId: repository.dataFingerprint,
          count: _rows.length,
          marks: packRows(_rows)),
      dataVersion: repository.meta.datasetVersion);

  /// Adds the report in [message], or replaces the older one of the same phone ([replaced]).
  /// Throws [ReportException] with the reason when it is refused.
  Future<({PhoneReport report, bool replaced})> addReport(String message) async {
    final (:report, :dataVersion) = await _codec().decode(message);
    if (report.phoneId == await _phoneId()) {
      throw const ReportException(
          "This is this phone's own report. Its marks are counted already.");
    }
    if (!isCurrent(report)) {
      final mine = repository.meta.datasetVersion;
      throw ReportException('This report was made with a different version of the voter data'
          '${dataVersion == mine ? '' : ' (version $dataVersion, this phone has version $mine)'}. '
          'Install the same app on both phones, then send the report again.');
    }
    final old = _reports.where((r) => r.phoneId == report.phoneId).firstOrNull;
    if (old != null && report.createdAt == old.createdAt) {
      throw ReportException('This report from ${report.name} is already added.');
    }
    if (old != null && report.createdAt < old.createdAt) {
      throw ReportException(
          'You already have a newer report from ${report.name}. This older one was ignored.');
    }
    await store.putReport(report);
    await _reloadReports();
    return (report: report, replaced: old != null);
  }

  Future<void> removeReport(PhoneReport r) async {
    await store.removeReport(r.phoneId);
    await _reloadReports();
  }

  Future<void> _reloadReports() async {
    final fresh = await store.reports();
    if (!_ready) return; // logged out meanwhile
    _reports = fresh;
    notifyListeners();
  }

  VotedMark _markOf(Voter v) => VotedMark(
      rowId: v.rowId,
      voterId: v.text(VoterRepository.idColumn).trim(),
      part: v.text('part_no').trim(),
      serial: v.text('serial_no').trim(),
      name: v.names().first,
      markedAt: DateTime.now().millisecondsSinceEpoch);

  /// Marks [voters] as voted (those that are not marked yet).
  Future<void> mark(List<Voter> voters) async {
    final fresh = {
      for (final v in voters)
        if (!isMarked(v)) v.rowId: v
    };
    if (!ready || fresh.isEmpty) return;
    await store.addVoted([for (final v in fresh.values) _markOf(v)]);
    if (!_ready) return; // logged out meanwhile
    _rows = {..._rows, ...fresh.keys};
    notifyListeners();
  }

  Future<void> unmark(List<Voter> voters) async {
    final rows = {
      for (final v in voters)
        if (isMarked(v)) v.rowId
    };
    if (!ready || rows.isEmpty) return;
    await store.removeVoted(rows);
    if (!_ready) return;
    _rows = _rows.difference(rows);
    notifyListeners();
  }

  /// Finds every marked voter in the new data: by voter ID (when an ID is there twice: the one with
  /// the same name and place first), without an ID by part, serial number and name. A voter who
  /// is not in the data any more keeps the mark without a row, so it comes back if a later
  /// version has the voter again.
  Future<List<VotedMark>> _rematch(List<VotedMark> marks) async {
    if (marks.isEmpty) return marks;
    final byId = <String, List<Voter>>{};
    final ids = {
      for (final m in marks)
        if (m.voterId.isNotEmpty) m.voterId
    };
    for (final v in await repository.votersById(ids.toList())) {
      (byId[v.text(VoterRepository.idColumn).trim()] ??= []).add(v);
    }
    final rows = List<int?>.filled(marks.length, null);
    final used = <int>{};
    bool samePlace(Voter v, VotedMark m) =>
        v.text('part_no').trim() == m.part && v.text('serial_no').trim() == m.serial;
    bool sameName(Voter v, VotedMark m) => v.names().first == m.name;

    // best matches first, so a repeated ID does not take the row of another mark
    for (final fits in <bool Function(Voter, VotedMark)>[
      (v, m) => samePlace(v, m) && sameName(v, m),
      sameName,
      (_, _) => true,
    ]) {
      for (final (i, m) in marks.indexed) {
        if (rows[i] != null || m.voterId.isEmpty) continue;
        for (final v in byId[m.voterId] ?? const <Voter>[]) {
          if (!used.contains(v.rowId) && fits(v, m)) {
            used.add(rows[i] = v.rowId);
            break;
          }
        }
      }
    }
    for (final (i, m) in marks.indexed) {
      if (m.voterId.isNotEmpty) continue;
      for (final v in await repository.votersAt(m.part, m.serial)) {
        if (!used.contains(v.rowId) && sameName(v, m)) {
          used.add(rows[i] = v.rowId);
          break;
        }
      }
    }
    return [for (final (i, m) in marks.indexed) m.withRow(rows[i])];
  }
}
