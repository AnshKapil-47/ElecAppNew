import 'package:flutter/material.dart';

import '../l10n/app_text.dart';
import '../models/voter.dart';
import '../services/app_services.dart';
import 'branding.dart';
import 'voted_button.dart';
import 'whatsapp_action.dart' show whatsAppGreen;

/// Colours of the card's fields (fixed, so a field is spotted the same way in
/// every customer's app; all have contrast >= 4.5 on white).
const voterFemaleColor = Color(0xFFC2185B);
const voterMaleColor = Color(0xFF1565C0);
const voterOtherColor = Color(0xFF6A1B9A);
const actionPrintColor = Color(0xFF2E7D32);
const actionSlipColor = Color(0xFF1565C0);
const actionFamilyColor = Color(0xFF6A1B9A);

/// The gender colour of [voter] (magenta women, blue men, purple other/empty).
Color genderColor(Voter v) {
  final g = '${v.text('gender')} ${v.text('gender_en')}'.toLowerCase();
  if (g.contains(tr.genderFemale) || g.contains('female')) return voterFemaleColor;
  if (g.contains(tr.genderMale) || g.contains('male')) return voterMaleColor;
  return voterOtherColor;
}

/// "53 वर्ष • महिला" (each part only when there is a value).
String ageGenderText(Voter v) => [
      if (v.text('age').trim().isNotEmpty) '${v.text('age').trim()} ${tr.years}',
      if (v.text('gender').trim().isNotEmpty)
        v.text('gender').trim()
      else if (v.text('gender_en').trim().isNotEmpty)
        v.text('gender_en').trim(),
    ].join(' • ');

/// "पति: राम कुमार": the relative with the relation as its label.
String? relativeLine(Voter v) {
  final name = v.text('relative_name_hi').trim().isNotEmpty
      ? v.text('relative_name_hi').trim()
      : v.text('relative_name_en').trim();
  if (name.isEmpty) return null;
  final rel = v.text('relation_type').trim();
  return '${rel.isEmpty ? tr.unknownRelation : rel}: $name';
}

/// The voter ID in a small rounded badge in a light tint of the theme colour.
class VoterIdBadge extends StatelessWidget {
  const VoterIdBadge(this.id, {super.key, this.large = false});
  final String id;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Big, near-black text on a tinted, outlined chip: readable with every theme colour
    // (a white / light theme used to give small grey text).
    final edge = readableOn(scheme.primary, Colors.white);
    final tint = Color.alphaBlend(edge.withValues(alpha: 0.12), Colors.white);
    return Container(
      key: const ValueKey('voter-id-badge'),
      padding: EdgeInsets.symmetric(horizontal: large ? 14 : 10, vertical: large ? 7 : 5),
      decoration: BoxDecoration(
        color: tint,
        border: Border.all(color: edge.withValues(alpha: 0.55), width: 1.2),
        borderRadius: BorderRadius.circular(large ? 14 : 10),
      ),
      child: Text(id,
          maxLines: 1,
          style: TextStyle(
              fontSize: large ? 19 : 16,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              color: const Color(0xFF111111))),
    );
  }
}


/// One voter card: name (mother tongue bold, English under it) with the voter ID badge,
/// relative and age/gender, house and part/serial, the booth in a tinted box,
/// (on the search screen) the four action buttons, and the "Voted" button. A voter marked
/// as voted has a green edge.
class VoterTile extends StatelessWidget {
  const VoterTile({
    super.key,
    required this.voter,
    required this.titleColumn,
    this.subtitleColumn,
    this.onTap,
    this.highlight = false,
    this.trailing,
    this.onPrint,
    this.onSlip,
    this.onFamily,
    this.onWhatsApp,
    this.whatsAppBusy = false,
  });

  final Voter voter;
  final String? titleColumn;

  /// The English name shown under the title; may be null.
  final String? subtitleColumn;
  final VoidCallback? onTap;

  /// Tint the card (the voter you came from on the family screen).
  final bool highlight;

  /// Optional widget at the right edge (the family screen's WhatsApp button).
  final Widget? trailing;

  /// The action row (Print, Slip, Family, WhatsApp) shows when any is set.
  /// [onFamily] null with the others set = the voter has no family (greyed).
  final VoidCallback? onPrint, onSlip, onFamily, onWhatsApp;
  final bool whatsAppBusy;

  @override
  Widget build(BuildContext context) {
    final marks = AppScope.of(context).voted;
    return ListenableBuilder(
        listenable: marks,
        builder: (context, _) => _card(context, marks.isMarked(voter)));
  }

  Widget _card(BuildContext context, bool voted) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (first: title, second: subtitle) = voter.names(titleColumn, subtitleColumn);
    final id = voter.text('voter_id').trim();
    final relative = relativeLine(voter);
    final ageGender = ageGenderText(voter);
    final house = voter.text('house_no').trim();
    final part = voter.text('part_no').trim();
    final serial = voter.text('serial_no').trim();
    final partSerial = [
      if (part.isNotEmpty) '${tr.part} $part',
      if (serial.isNotEmpty) '${tr.serial} #$serial',
    ].join(' • ');
    final ps = voter.text('ps_no').trim();
    final station = voter.text('polling_station').trim();
    final booth = [ps, station].where((e) => e.isNotEmpty).join(' — ');
    final hasActions = onPrint != null || onSlip != null || onWhatsApp != null;
    const ink = Color(0xFF1B1B1F);
    const bluegrey = Color(0xFF4A5A78);
    final boothTint = Color.alphaBlend(scheme.primary.withValues(alpha: 0.10), Colors.white);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Material(
        color: highlight ? Color.alphaBlend(scheme.primary.withValues(alpha: 0.10), Colors.white) : Colors.white,
        elevation: 2,
        shadowColor: Colors.black38,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: voted
              ? const BorderSide(color: votedGreen, width: 2.5)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title,
                              style: const TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                  height: 1.25,
                                  color: ink)),
                          if (subtitle.isNotEmpty)
                            Text(subtitle,
                                key: const ValueKey('tile-subtitle'),
                                style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: 0.3,
                                    color: bluegrey)),
                          if (voter.similar)
                            const Padding(
                              padding: EdgeInsets.only(top: 1),
                              child: Text('≈ similar',
                                  key: ValueKey('tile-similar'),
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      fontStyle: FontStyle.italic,
                                      color: Color(0xFF6B7280))),
                            ),
                        ],
                      ),
                    ),
                    if (id.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      VoterIdBadge(id),
                    ],
                    ?trailing,
                  ],
                ),
                if (relative != null || ageGender.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(relative ?? '',
                            key: const ValueKey('tile-relative'),
                            style: const TextStyle(fontSize: 15, color: ink)),
                      ),
                      if (ageGender.isNotEmpty)
                        Text(ageGender,
                            key: const ValueKey('tile-age-gender'),
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: genderColor(voter))),
                    ],
                  ),
                ],
                if (house.isNotEmpty || partSerial.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Expanded(
                        child: Text(house.isEmpty ? '' : '${tr.house}: $house',
                            key: const ValueKey('tile-house'),
                            style: const TextStyle(fontSize: 15, color: ink)),
                      ),
                      if (partSerial.isNotEmpty)
                        Text(partSerial,
                            key: const ValueKey('tile-part-serial'),
                            style: const TextStyle(
                                fontSize: 15, fontWeight: FontWeight.w800, color: ink)),
                    ],
                  ),
                ],
                if (booth.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Container(
                    key: const ValueKey('tile-booth'),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    decoration: BoxDecoration(
                      color: boothTint,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('📍', style: TextStyle(fontSize: 14)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(booth,
                              style: const TextStyle(
                                  fontSize: 13.5, fontWeight: FontWeight.w600, color: ink)),
                        ),
                      ],
                    ),
                  ),
                ],
                if (hasActions) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      _ActionButton(
                          key: const ValueKey('tile-print'),
                          icon: Icons.print,
                          label: 'Print',
                          color: actionPrintColor,
                          onTap: onPrint),
                      const SizedBox(width: 6),
                      _ActionButton(
                          key: const ValueKey('tile-slip'),
                          icon: Icons.receipt_long,
                          label: 'Slip',
                          color: actionSlipColor,
                          onTap: onSlip),
                      const SizedBox(width: 6),
                      _ActionButton(
                          key: const ValueKey('tile-family'),
                          icon: Icons.family_restroom,
                          label: 'Family',
                          color: actionFamilyColor,
                          onTap: onFamily),
                      const SizedBox(width: 6),
                      _ActionButton(
                          key: const ValueKey('tile-whatsapp'),
                          icon: Icons.chat,
                          label: 'WhatsApp',
                          color: whatsAppGreen,
                          busy: whatsAppBusy,
                          onTap: onWhatsApp),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                SizedBox(
                  key: const ValueKey('tile-voted'),
                  width: double.infinity,
                  child: VotedButton(voters: [voter]),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A small outlined button: icon over a short label, in its own colour.
class _ActionButton extends StatelessWidget {
  const _ActionButton(
      {super.key,
      required this.icon,
      required this.label,
      required this.color,
      this.onTap,
      this.busy = false});
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null && !busy;
    // white button, black text, grey border (same for every customer); only the icon keeps its colour
    final c = enabled ? color : const Color(0xFFBDBDBD);
    final text = enabled ? Colors.black : const Color(0xFFBDBDBD);
    return Expanded(
      child: Semantics(
        button: true,
        enabled: enabled,
        label: label,
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            height: 46,
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(
                  color: enabled ? const Color(0xFFBDBDBD) : const Color(0xFFE0E0E0)),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                busy
                    ? SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: color))
                    : Icon(icon, size: 18, color: c),
                const SizedBox(height: 2),
                Text(label,
                    maxLines: 1,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: text)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
