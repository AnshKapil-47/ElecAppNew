/// Shown for a voter without a Hindi and an English name.
const noNameText = 'नाम उपलब्ध नहीं';

/// The label of a relative whose relation is not known.
const unknownRelationText = 'पिता/पति';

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

  /// The name to show: Hindi, else English, else [noNameText]. [second] is the
  /// English name under a Hindi one ('' when there is nothing more to show).
  ({String first, String second}) names(
      [String? hindi = 'name_hi', String? english = 'name_en']) {
    final hi = hindi == null ? '' : text(hindi).trim();
    final en = english == null ? '' : text(english).trim();
    if (hi.isNotEmpty) return (first: hi, second: en);
    return (first: en.isNotEmpty ? en : noNameText, second: '');
  }
}
