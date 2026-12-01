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

/// One row of `app_config`, already checked against the real `voters` columns.
class ColumnConfig {
  const ColumnConfig({
    required this.columnName,
    required this.label,
    this.slipLabel = '',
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

  /// Optional label used on the printed slip (e.g. English "Name"); empty = use [label].
  final String slipLabel;

  /// The label the slip prints.
  String get slipText => slipLabel.trim().isEmpty ? label : slipLabel.trim();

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
