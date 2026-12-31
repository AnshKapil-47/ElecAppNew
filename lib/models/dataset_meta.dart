/// Key/value settings from `app_meta`. Missing keys read as empty strings.
class DatasetMeta {
  const DatasetMeta(this.values);

  final Map<String, String> values;

  String get datasetId => values['dataset_id'] ?? '';
  String get datasetName => values['dataset_name'] ?? datasetId;
  int get datasetVersion => int.tryParse(values['dataset_version'] ?? '') ?? 1;
  String get electionType => values['election_type'] ?? '';
  String get slipHeader => values['slip_header'] ?? '';
  String get slipFooter => values['slip_footer'] ?? '';

  /// Raw (unvalidated) column names; the repository validates them.
  String get titleColumn => values['title_column'] ?? '';
  String get familyColumn => values['family_column'] ?? '';
  String get subtitleColumn => values['subtitle_column'] ?? '';

  /// The ward number (`app_meta` `ward_no`), '' when not set.
  String get wardNo => (values['ward_no'] ?? '').trim();

  /// The Vidhan Sabha constituency (`ac_no`, `ac_name`), '' for a ward file.
  String get acNo => (values['ac_no'] ?? '').trim();
  String get acName => (values['ac_name'] ?? '').trim();

  /// '' = the ward format; else the compact format's name (big files).
  String get format => (values['format'] ?? '').trim();
  int get voterCount => int.tryParse(values['voter_count'] ?? '') ?? 0;

  /// The column holding the voter's mobile number.
  String get mobileColumn => values['mobile_column'] ?? '';

  /// Optional: the greeting typed into a new WhatsApp chat before the slip
  /// image follows (empty = the app's default).
  String get whatsappGreeting => (values['whatsapp_greeting'] ?? '').trim();

  /// The same for slips in English (`whatsapp_greeting_en`, optional).
  String get whatsappGreetingEn => (values['whatsapp_greeting_en'] ?? '').trim();
}
