import 'dart:typed_data';

import '../models/column_config.dart';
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
    this.title = '',
    this.symbolCaption = '',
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

  /// Voting date & time text under the symbol and its [symbolCaption].
  final String voteTime;
  final String title;
  final String symbolCaption;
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

  /// Builds slip content for [voter] in [language]: the customer's [design] (falling back to
  /// the dataset's `slip_header` / `slip_footer` for old builds), then the voter
  /// details ([slipFields]).
  factory SlipData.of(VoterRepository repo, Voter voter,
      {SlipDesign design = SlipDesign.empty, required SlipLanguage language}) {
    final meta = repo.meta;
    final t = design.textsIn(language);
    return SlipData(
      party: t.party.isNotEmpty ? t.party : meta.slipHeader.trim(),
      election: t.election,
      leaderName: t.leaderName,
      voteTime: t.voteTime,
      title: t.title,
      symbolCaption: language.texts.symbolCaption,
      footer: t.footer.isNotEmpty ? t.footer : meta.slipFooter.trim(),
      leaderPhoto: design.leaderPhoto,
      symbol: design.symbol,
      rowId: voter.rowId,
      fields: slipFields(repo, voter, language),
    );
  }

  /// The voter details of a slip in [language], in the fixed slip order (`slip_order`, or the
  /// default order for old files): serial no, ward, voter ID, name, relative, house, age, gender,
  /// booth no, booth. Labels are `slip_label_mt` / `slip_label`; empty values are left out.
  /// A detail with two columns ([slipPairs]) is printed once: in the slip's language, or in the
  /// other one when that is empty. `slip_fields` in tools/web_builder/core.py does the same.
  static List<SlipField> slipFields(
      VoterRepository repo, Voter voter, SlipLanguage language) {
    final english = language == SlipLanguage.english;
    final cols = repo.slipColumns;
    final names = {for (final c in cols) c.columnName};
    String text(String c) => voter.text(c).trim();
    final done = <(String, String)>{};
    final out = <SlipField>[];
    for (final c in cols) {
      final n = c.columnName;
      final pair = slipPairs.firstWhere((p) => p.$1 == n || p.$2 == n,
          orElse: () => (n, n));
      if (!done.add(pair)) continue;
      if (pair.$1 == 'relation_type' &&
          (names.contains('relative_name_hi') || names.contains('relative_name_en'))) {
        continue; // only the name on the slip, no relation word
      }
      final first = text(english ? pair.$2 : pair.$1);
      var value = first.isNotEmpty ? first : text(english ? pair.$1 : pair.$2);
      if (value.isEmpty && pair.$1 == 'name_hi') value = language.texts.noName;
      if (value.isNotEmpty) out.add(SlipField(c.slipText(english: english), value));
    }
    return out;
  }
}
