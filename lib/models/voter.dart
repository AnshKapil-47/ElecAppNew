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
}
