/// The dataset that is currently open, read from its `app_meta` table.
class DatasetInfo {
  const DatasetInfo({
    required this.id,
    required this.name,
    required this.electionType,
    required this.version,
  });

  final String id;
  final String name;
  final String electionType;
  final int version;

  @override
  String toString() => 'DatasetInfo($id v$version)';
}
