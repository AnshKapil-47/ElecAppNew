/// The one data format the app reads: one ward = one SQLite file with the
/// tables `voters`, `app_config` and `app_meta` (made by `tools/excel_to_db.py`).
///
/// Keep these lists in sync with `tools/excel_to_db.py` and
/// `tools/web_builder/core.py` (REQUIRED_VOTER_COLUMNS).
library;

const requiredTables = ['voters', 'app_config', 'app_meta'];

const requiredVoterColumns = [
  'id',
  'name_hi',
  'name_en',
  'relation_type',
  'relation_type_en',
  'relative_name_hi',
  'relative_name_en',
  'age',
  'gender',
  'gender_en',
  'house_no',
  'voter_id',
  'ward_no',
  'part_no',
  'serial_no',
  'ps_no',
  'polling_station',
  'section',
  'town',
  'police_station',
  'tehsil',
  'district',
  'pin_code',
  'family_id',
  'mobile',
];

const requiredConfigColumns = [
  'column_name',
  'label',
  'show_in_list',
  'show_in_detail',
  'searchable',
  'filterable',
  'printable',
  'sort_order',
];

/// A choice of the "age group" filter.
class AgeGroup {
  const AgeGroup(this.key, this.label, this.min, [this.max]);

  /// The value kept in the filters map.
  final String key;
  final String label;
  final int min;

  /// null = no upper limit.
  final int? max;
}

/// 46-60 includes 60; "60+" starts at 61, so every age is in exactly one group.
const ageGroups = [
  AgeGroup('18-25', '18–25', 18, 25),
  AgeGroup('26-35', '26–35', 26, 35),
  AgeGroup('36-45', '36–45', 36, 45),
  AgeGroup('46-60', '46–60', 46, 60),
  AgeGroup('60+', '60+', 61),
];

AgeGroup? ageGroupByKey(Object? key) {
  for (final g in ageGroups) {
    if (g.key == key) return g;
  }
  return null;
}

/// A value of a filter and the text shown for it.
class FilterOption {
  const FilterOption(this.value, this.label);
  final Object value;
  final String label;
}
