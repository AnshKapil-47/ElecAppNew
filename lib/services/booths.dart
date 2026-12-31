import 'dart:typed_data';

/// One polling booth of the data: its number (null: the data has none), name and voters.
class Booth {
  const Booth(this.number, this.name, this.total);
  final int? number;
  final String name;
  final int total;
}

/// Which booth every row belongs to, kept as "from this row on: that booth" (a few hundred
/// entries for 8 lakh voters, because the rows are in part and serial order).
class BoothIndex {
  BoothIndex(this.booths, this._starts, this._booth, this.lastRow);

  /// [runs] in row order: the first row, the booth number, and the number of voters.
  factory BoothIndex.of(
      List<({int first, int? number, int voters})> runs, Map<int?, String> names, int lastRow) {
    final position = <int?, int>{};
    final totals = <int?, int>{};
    for (final r in runs) {
      position.putIfAbsent(r.number, () => position.length);
      totals[r.number] = (totals[r.number] ?? 0) + r.voters;
    }
    return BoothIndex(
      [for (final n in position.keys) Booth(n, names[n] ?? '', totals[n]!)],
      Int32List.fromList([for (final r in runs) r.first]),
      Int32List.fromList([for (final r in runs) position[r.number]!]),
      lastRow,
    );
  }

  final List<Booth> booths;
  final Int32List _starts;
  final Int32List _booth;

  /// The highest row number of the data.
  final int lastRow;

  /// Marked voters per booth (same order as [booths]) and in total. [sources] = the marked rows of
  /// each phone; a voter marked on several phones counts once.
  ({List<int> perBooth, int total}) count(Iterable<Iterable<int>> sources) {
    final seen = Uint8List((lastRow >> 3) + 1);
    final counts = List.filled(booths.length, 0);
    var total = 0;
    for (final rows in sources) {
      for (final row in rows) {
        if (row < 1 || row > lastRow) continue;
        final bit = 1 << (row & 7);
        if (seen[row >> 3] & bit != 0) continue;
        seen[row >> 3] |= bit;
        final run = _runOf(row);
        if (run < 0) continue;
        counts[_booth[run]]++;
        total++;
      }
    }
    return (perBooth: counts, total: total);
  }

  int _runOf(int row) {
    var lo = 0, hi = _starts.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      _starts[mid] <= row ? lo = mid + 1 : hi = mid;
    }
    return lo - 1;
  }
}
