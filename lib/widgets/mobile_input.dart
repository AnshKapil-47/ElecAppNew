import 'package:flutter/services.dart';

/// Digits only, at most 10. A pasted "+91 98765 43210", "919876543210" or "098765 43210" is cleaned
/// to the 10 digits (same prefix rules as the login: 12 digits starting 91, 11 starting 0).
/// Returns null when [raw] has more than 10 digits that do not fit those forms.
String? cleanMobileInput(String raw) {
  var d = raw.replaceAll(RegExp(r'[^0-9]'), '');
  if (d.length > 10) {
    if (d.length == 12 && d.startsWith('91')) {
      d = d.substring(2);
    } else if (d.length == 11 && d.startsWith('0')) {
      d = d.substring(1);
    } else if (d.length == 14 && d.startsWith('0091')) {
      d = d.substring(4);
    } else if (d.length == 13 && d.startsWith('091')) {
      d = d.substring(3);
    } else {
      return null;
    }
  }
  return d;
}

/// Keeps the login mobile field to digits: typing stops at 10 digits, a paste is cleaned.
class MobileInputFormatter extends TextInputFormatter {
  const MobileInputFormatter();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final d = cleanMobileInput(newValue.text);
    if (d == null) return oldValue; // an 11th digit (or junk): ignored
    return TextEditingValue(
      text: d,
      selection: TextSelection.collapsed(offset: d.length),
    );
  }
}
