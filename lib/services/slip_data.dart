import 'dart:typed_data';

import '../models/slip_design.dart';
import '../models/voter.dart';
import 'voter_repository.dart';

class SlipField {
  const SlipField(this.label, this.value);
  final String label;
  final String value;
}

/// Everything printed on one voter slip.
class SlipData {
  const SlipData({
    this.party = '',
    this.election = '',
    this.leaderName = '',
    this.voteTime = '',
    this.title = defaultSlipTitle,
    this.footer = '',
    this.leaderPhoto,
    this.symbol,
    required this.fields,
    required this.rowId,
  });

  /// Line 1 of the header (party name; for old datasets the `slip_header`).
  final String party;

  /// Line 2 of the header (constituency / election name).
  final String election;
  final String leaderName;

  /// Voting date & time text under "चुनाव चिन्ह".
  final String voteTime;
  final String title;
  final String footer;
  final Uint8List? leaderPhoto;
  final Uint8List? symbol;
  final List<SlipField> fields;

  /// The voter's rowid; used to name image files.
  final int rowId;

  bool get hasBranding =>
      leaderPhoto != null ||
      symbol != null ||
      leaderName.isNotEmpty ||
      voteTime.isNotEmpty;

  bool get hasHeader => party.isNotEmpty || election.isNotEmpty;

  /// True when there is anything at all to print.
  bool get hasContent =>
      fields.isNotEmpty || hasHeader || hasBranding || footer.isNotEmpty;

  /// Builds slip content for [voter]: the customer's [design] (falling back to
  /// the dataset's `slip_header` / `slip_footer` for old builds), then the voter
  /// details ([slipFields]).
  factory SlipData.of(VoterRepository repo, Voter voter,
      {SlipDesign design = SlipDesign.empty}) {
    final meta = repo.meta;
    return SlipData(
      party: design.party.isNotEmpty ? design.party : meta.slipHeader.trim(),
      election: design.election,
      leaderName: design.leaderName,
      voteTime: design.voteTime,
      title: design.title,
      footer: design.footer.isNotEmpty ? design.footer : meta.slipFooter.trim(),
      leaderPhoto: design.leaderPhoto,
      symbol: design.symbol,
      rowId: voter.rowId,
      fields: slipFields(repo, voter),
    );
  }

  /// The voter details of a slip, in the fixed slip order (`slip_order`, or the
  /// default order for old files): serial no, ward, voter ID, name, relative
  /// , age, gender, booth no, booth address.
  /// Labels are `slip_label` (else `label`); empty values are left out.
  /// `name_en` / `relative_name_en` are only printed when their `printable` flag
  /// is on, and are joined to the Hindi line.
  static List<SlipField> slipFields(VoterRepository repo, Voter voter) {
    final cols = repo.slipColumns;
    final names = {for (final c in cols) c.columnName};
    String text(String c) => voter.text(c).trim();
    final out = <SlipField>[];
    for (final c in cols) {
      final n = c.columnName;
      if (n == 'name_en' && names.contains('name_hi')) continue;
      if (n == 'relative_name_en' && names.contains('relative_name_hi')) continue;
      if ((n == 'relation_type' || n == 'relation_type_en') &&
          names.contains('relative_name_hi')) {
        continue;
      }
      var value = text(n);
      if (n == 'name_hi') {
        final (:first, :second) = voter.names();
        value = names.contains('name_en') && second.isNotEmpty ? '$first ($second)' : first;
      }
      if (n == 'relative_name_hi') {
        // only the name on the slip, no relation word
        final en = text('relative_name_en');
        if (names.contains('relative_name_en') && en.isNotEmpty) {
          value = value.isEmpty ? en : '$value / $en';
        }
      }
      if (value.isNotEmpty) out.add(SlipField(c.slipText, value));
    }
    return out;
  }
}
