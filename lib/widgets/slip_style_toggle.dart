import 'package:flutter/material.dart';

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
        segments: const [
          ButtonSegment(
              value: SlipStyle.photo,
              icon: Icon(Icons.image_outlined, size: 18),
              label: _Label('फोटो सहित', 'With photo')),
          ButtonSegment(
              value: SlipStyle.details,
              icon: Icon(Icons.notes, size: 18),
              label: _Label('बिना फोटो', 'Details only')),
        ],
        selected: {value},
        onSelectionChanged: enabled ? (v) => onChanged(v.first) : null,
      );
}

/// Two short lines (Hindi over English) so both fit a narrow phone; one
/// semantic label "फोटो सहित / With photo" for screen readers and tests.
class _Label extends StatelessWidget {
  const _Label(this.hindi, this.english);
  final String hindi, english;

  @override
  Widget build(BuildContext context) => Semantics(
        label: '$hindi / $english',
        excludeSemantics: true,
        child: Text('$hindi\n$english',
            textAlign: TextAlign.center,
            maxLines: 2,
            style: const TextStyle(fontSize: 12.5, height: 1.2)),
      );
}
