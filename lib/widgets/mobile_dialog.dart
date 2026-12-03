import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/mobile_numbers.dart';

/// What the worker chose in the mobile number dialog.
sealed class MobileEdit {
  const MobileEdit();
}

class MobileSave extends MobileEdit {
  const MobileSave(this.number);

  /// 10 digits.
  final String number;
}

class MobileRemove extends MobileEdit {
  const MobileRemove();
}

/// Add / edit dialog. [initial] is the current number (if any). [canRemove] is
/// true only for a number added on this device; numbers from the data can be
/// overridden but not deleted.
Future<MobileEdit?> showMobileDialog(
  BuildContext context, {
  String? initial,
  required bool canRemove,
  required bool overridesData,
}) =>
    showDialog<MobileEdit>(
      context: context,
      builder: (_) => _MobileDialog(
          initial: initial, canRemove: canRemove, overridesData: overridesData),
    );

class _MobileDialog extends StatefulWidget {
  const _MobileDialog(
      {required this.initial,
      required this.canRemove,
      required this.overridesData});
  final String? initial;
  final bool canRemove;
  final bool overridesData;

  @override
  State<_MobileDialog> createState() => _MobileDialogState();
}

class _MobileDialogState extends State<_MobileDialog> {
  late final TextEditingController _c =
      TextEditingController(text: widget.initial ?? '');
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _save() {
    final n = parseEnteredMobile(_c.text);
    if (n == null) {
      setState(() => _error = 'Enter a valid 10-digit mobile number');
      return;
    }
    Navigator.pop(context, MobileSave(n));
  }

  @override
  Widget build(BuildContext context) {
    final hasInitial = widget.initial != null;
    return AlertDialog(
      title: Text(hasInitial ? 'Edit mobile number' : 'Add mobile number'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            key: const ValueKey('mobile-field'),
            controller: _c,
            autofocus: true,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.done,
            enableIMEPersonalizedLearning: false,
            enableSuggestions: false,
            autocorrect: false,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9+\-. ()]')),
              LengthLimitingTextInputFormatter(20),
            ],
            decoration: InputDecoration(
              labelText: 'Mobile number',
              hintText: '10 digits',
              prefixText: '+91  ',
              errorText: _error,
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (_) => _save(),
          ),
          if (widget.overridesData)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                'This replaces the number in the data on this phone only.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
      actions: [
        if (widget.canRemove)
          TextButton(
            key: const ValueKey('mobile-remove'),
            onPressed: () => Navigator.pop(context, const MobileRemove()),
            child: Text('Remove',
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
            key: const ValueKey('mobile-save'),
            onPressed: _save,
            child: const Text('Save')),
      ],
    );
  }
}
