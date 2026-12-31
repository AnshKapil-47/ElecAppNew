/// The fixed order of the voter details on a slip (same as `SLIP_ORDER` in
/// tools/ward_schema.py). Used when the file has no `slip_order` column.
const defaultSlipOrder = [
  'serial_no',
  'ward_no',
  'voter_id',
  'name_hi',
  'name_en',
  'relative_name_hi',
  'relative_name_en',
  'house_no',
  'age',
  'gender_en',
  'ps_no',
  'polling_station',
];

/// A detail kept in two columns: (mother tongue, English). A slip prints it once, in the slip's
/// language, or in the other one when that value is empty. Same table: SLIP_PAIRS in
/// tools/web_builder/core.py.
const slipPairs = [
  ('name_hi', 'name_en'),
  ('relative_name_hi', 'relative_name_en'),
  ('relation_type', 'relation_type_en'),
  ('gender', 'gender_en'),
  ('polling_station', 'polling_station_en'),
];

/// One row of `app_config`, already checked against the real `voters` columns.
class ColumnConfig {
  const ColumnConfig({
    required this.columnName,
    required this.label,
    this.slipLabel = '',
    this.slipLabelMt = '',
    this.showInList = false,
    this.showInDetail = false,
    this.searchable = false,
    this.filterable = false,
    this.printable = false,
    this.sortOrder = 0,
    this.slipOrder,
  });

  final String columnName;
  final String label;

  /// Label on the English slip (e.g. "Name"); empty = use [label].
  final String slipLabel;

  /// Label on the mother tongue slip (written by the build); empty = as on the English slip.
  final String slipLabelMt;

  /// The label the slip prints.
  String slipText({required bool english}) {
    if (!english && slipLabelMt.trim().isNotEmpty) return slipLabelMt.trim();
    return slipLabel.trim().isEmpty ? label : slipLabel.trim();
  }

  final bool showInList;
  final bool showInDetail;
  final bool searchable;
  final bool filterable;
  final bool printable;
  final int sortOrder;

  /// Position on the slip (`app_config.slip_order`); null/0 = not in the file's
  /// order (old files have no such column).
  final int? slipOrder;
}
