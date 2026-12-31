import 'package:flutter/material.dart';

import '../l10n/app_text.dart';
import '../models/slip_design.dart';

/// "फोटो सहित / With photo" <-> "बिना फोटो / Details only".
class SlipStyleToggle extends StatelessWidget {
  const SlipStyleToggle(
      {super.key, required this.value, required this.onChanged, this.enabled = true});

  final SlipStyle value;
  final ValueChanged<SlipStyle> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) => SegmentedButton<SlipStyle>(
        showSelectedIcon: false,
        style: const ButtonStyle(
            padding: WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 6, vertical: 4))),
        segments: [
          ButtonSegment(
              value: SlipStyle.photo,
              icon: const Icon(Icons.image_outlined, size: 18),
              label: _Label(tr.styleWithPhoto, 'With photo')),
          ButtonSegment(
              value: SlipStyle.details,
              icon: const Icon(Icons.notes, size: 18),
              label: _Label(tr.styleDetailsOnly, 'Details only')),
        ],
        selected: {value},
        onSelectionChanged: enabled ? (v) => onChanged(v.first) : null,
      );
}

/// "English" <-> "हिन्दी" (or "ਪੰਜਾਬੀ"): the language the slip is printed in.
class SlipLanguageToggle extends StatelessWidget {
  const SlipLanguageToggle(
      {super.key, required this.value, required this.onChanged, this.enabled = true});

  final SlipLanguage value;
  final ValueChanged<SlipLanguage> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) => SegmentedButton<SlipLanguage>(
        showSelectedIcon: false,
        style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 6))),
        segments: [
          const ButtonSegment(value: SlipLanguage.english, label: Text('English')),
          ButtonSegment(
              value: SlipLanguage.motherTongue, label: Text(tr.nativeName)),
        ],
        selected: {value},
        onSelectionChanged: enabled ? (v) => onChanged(v.first) : null,
      );
}

/// Two short lines (mother tongue over English) so both fit a narrow phone; one
/// semantic label "फोटो सहित / With photo" for screen readers and tests.
class _Label extends StatelessWidget {
  const _Label(this.native, this.english);
  final String native, english;

  @override
  Widget build(BuildContext context) => Semantics(
        label: '$native / $english',
        excludeSemantics: true,
        child: Text('$native\n$english',
            textAlign: TextAlign.center,
            maxLines: 2,
            style: const TextStyle(fontSize: 12.5, height: 1.2)),
      );
}
