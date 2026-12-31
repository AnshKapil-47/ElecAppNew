import '../l10n/app_text.dart';

/// One row of `voters`. Columns vary per dataset, so values stay in a map.
class Voter {
  const Voter(this.rowId, this.values, {this.similar = false});

  /// SQLite rowid; equals insert order, which is the display order.
  final int rowId;
  final Map<String, Object?> values;

  /// Found only because the name SOUNDS like what was typed (the "≈ similar" results).
  final bool similar;

  Object? operator [](String column) => values[column];

  /// Value as display text ('' for null).
  String text(String column) => values[column]?.toString() ?? '';

  /// The name to show: mother tongue (`name_hi`), else English, else "Name not available".
  /// [second] is the English name under it ('' when there is nothing more to show).
  ({String first, String second}) names(
      [String? hindi = 'name_hi', String? english = 'name_en']) {
    final hi = hindi == null ? '' : text(hindi).trim();
    final en = english == null ? '' : text(english).trim();
    if (hi.isNotEmpty) return (first: hi, second: en);
    return (first: en.isNotEmpty ? en : tr.slip.noName, second: '');
  }
}
