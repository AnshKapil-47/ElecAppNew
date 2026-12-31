import 'dart:typed_data';

import '../l10n/app_text.dart';

/// The default slip title when the customer sets none: such a slip gets the standard title in
/// its own language ([SlipTexts.title]).
const String defaultSlipTitle = 'Voter Slip';

/// How a slip looks: the full slip with header, candidate photo, party symbol
/// and footer, or only the voter details (compact, faster, less paper).
enum SlipStyle {
  photo,
  details;

  static SlipStyle parse(Object? v, [SlipStyle fallback = SlipStyle.photo]) =>
      switch (v) {
        'photo' => SlipStyle.photo,
        'details' => SlipStyle.details,
        _ => fallback,
      };
}

/// The language a slip is printed in: the app's mother tongue or English.
enum SlipLanguage {
  motherTongue,
  english;

  static SlipLanguage parse(Object? v) =>
      v == 'english' ? SlipLanguage.english : SlipLanguage.motherTongue;

  /// The fixed texts (title, caption of the symbol ...).
  SlipTexts get texts => this == english ? englishSlipTexts : tr.slip;
}

/// What a customer prints around the voter fields on a slip. Public, fixed per
/// customer, written into `customer.json` by the build (no secrets).
///
/// Every part is optional: an empty text or a missing image simply leaves that
/// part of the slip out, so old builds keep working.
class SlipDesign {
  const SlipDesign({
    this.party = '',
    this.election = '',
    this.leaderName = '',
    this.voteTime = '',
    this.title = defaultSlipTitle,
    this.footer = '',
    this.partyEn = '',
    this.electionEn = '',
    this.leaderNameEn = '',
    this.voteTimeEn = '',
    this.titleEn = '',
    this.footerEn = '',
    this.leaderPhotoFile,
    this.symbolFile,
    this.leaderPhoto,
    this.symbol,
    this.defaultStyle = SlipStyle.photo,
  });

  static const empty = SlipDesign();

  final String party;
  final String election;
  final String leaderName;
  final String voteTime;
  final String title;
  final String footer;

  /// The texts for the English slip; an empty one = the text above.
  final String partyEn, electionEn, leaderNameEn, voteTimeEn, titleEn, footerEn;

  /// File names inside `assets/bundled/`.
  final String? leaderPhotoFile;
  final String? symbolFile;

  /// The loaded image bytes (PNG/JPG), or null.
  final Uint8List? leaderPhoto;
  final Uint8List? symbol;

  /// The slip style used until the worker picks one (`slip_default_style`).
  final SlipStyle defaultStyle;

  /// The texts of a slip in [language].
  ({
    String party,
    String election,
    String leaderName,
    String voteTime,
    String title,
    String footer
  }) textsIn(SlipLanguage language) {
    String pick(String own, String en) =>
        language == SlipLanguage.english && en.isNotEmpty ? en : own;
    final t = pick(title, titleEn);
    return (
      party: pick(party, partyEn),
      election: pick(election, electionEn),
      leaderName: pick(leaderName, leaderNameEn),
      voteTime: pick(voteTime, voteTimeEn),
      title: t.isEmpty || t == defaultSlipTitle ? language.texts.title : t,
      footer: pick(footer, footerEn),
    );
  }

  SlipDesign withImages({Uint8List? leaderPhoto, Uint8List? symbol}) =>
      SlipDesign(
        party: party,
        election: election,
        leaderName: leaderName,
        voteTime: voteTime,
        title: title,
        footer: footer,
        partyEn: partyEn,
        electionEn: electionEn,
        leaderNameEn: leaderNameEn,
        voteTimeEn: voteTimeEn,
        titleEn: titleEn,
        footerEn: footerEn,
        leaderPhotoFile: leaderPhotoFile,
        symbolFile: symbolFile,
        leaderPhoto: leaderPhoto ?? this.leaderPhoto,
        symbol: symbol ?? this.symbol,
        defaultStyle: defaultStyle,
      );

  /// Reads the `slip_*` keys of customer.json. Bad values never throw.
  factory SlipDesign.fromJson(Map<dynamic, dynamic> map) {
    String text(String key, [String fallback = '']) {
      final v = map[key];
      if (v is! String) return fallback;
      final t = v.trim();
      return t.isEmpty ? fallback : t;
    }

    String? file(String key) {
      final v = map[key];
      return v is String && RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(v.trim())
          ? v.trim()
          : null;
    }

    return SlipDesign(
      party: text('slip_party'),
      election: text('slip_election'),
      leaderName: text('slip_leader_name'),
      voteTime: text('slip_vote_time'),
      title: text('slip_title', defaultSlipTitle),
      footer: text('slip_footer'),
      partyEn: text('slip_party_en'),
      electionEn: text('slip_election_en'),
      leaderNameEn: text('slip_leader_name_en'),
      voteTimeEn: text('slip_vote_time_en'),
      titleEn: text('slip_title_en'),
      footerEn: text('slip_footer_en'),
      leaderPhotoFile: file('slip_leader_photo'),
      symbolFile: file('slip_symbol'),
      defaultStyle: SlipStyle.parse(map['slip_default_style']),
    );
  }
}
