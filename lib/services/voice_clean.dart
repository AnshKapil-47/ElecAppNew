/// Clean-up of what the speech recogniser heard, before it is searched.
///
/// A voter ID (EPIC) or a house number said aloud comes back as "P B A 4 2 3", "पी बी ए दो तीन",
/// "double five" ... [cleanVoiceText] turns those into `XYZ765` / `55`, and says which search
/// box they belong in. Anything else (a name) is only trimmed and stays where it was spoken.
library;

import 'search_keys.dart' show asciiDigits;

enum VoiceTarget { name, detail }

class VoiceQuery {
  const VoiceQuery(this.target, this.text, {this.isCode = false});

  /// Box 1 ([name]) or box 2 ([detail]: house / relative / EPIC).
  final VoiceTarget target;
  final String text;

  /// True when [text] is an EPIC / a number (always box 2).
  final bool isCode;

  @override
  String toString() => 'VoiceQuery($target, $text, code: $isCode)';
}

const _digitWords = {
  // English
  'zero': '0', 'oh': '0', 'one': '1', 'two': '2', 'three': '3', 'four': '4',
  'five': '5', 'six': '6', 'seven': '7', 'eight': '8', 'nine': '9',
  // Hindi
  'शून्य': '0', 'जीरो': '0', 'ज़ीरो': '0', 'एक': '1', 'दो': '2', 'तीन': '3', 'चार': '4',
  'पांच': '5', 'पाँच': '5', 'पाच': '5', 'छह': '6', 'छः': '6', 'छे': '6', 'छै': '6', 'छ': '6',
  'सात': '7', 'आठ': '8', 'नौ': '9', 'नो': '9',
  // Punjabi (looked up without dot, bindi, tippi and addak, see [_plainPunjabi])
  'ਸਿਫਰ': '0', 'ਜੀਰੋ': '0', 'ਇਕ': '1', 'ਦੋ': '2', 'ਤਿਨ': '3', 'ਚਾਰ': '4', 'ਪਜ': '5',
  'ਛੇ': '6', 'ਛੀ': '6', 'ਸਤ': '7', 'ਅਠ': '8', 'ਨੌ': '9', 'ਨੋ': '9',
};
const _repeatWords = {
  'double': 2, 'डबल': 2, 'दुगुना': 2, 'triple': 3, 'ट्रिपल': 3, 'तिगुना': 3,
  'ਡਬਲ': 2, 'ਦੁਗਣਾ': 2, 'ਦੁਗੁਣਾ': 2, 'ਟ੍ਰਿਪਲ': 3, 'ਟਰਿਪਲ': 3, 'ਤਿਗਣਾ': 3, 'ਤਿਗੁਣਾ': 3,
};

/// Hindi and Punjabi spellings of the letter names (and English ones the recogniser likes to write).
const _letterNames = {
  'ए': 'A', 'बी': 'B', 'पी': 'P', 'सी': 'C', 'डी': 'D', 'ई': 'E', 'एफ': 'F', 'जी': 'G',
  'एच': 'H', 'आई': 'I', 'जे': 'J', 'के': 'K', 'एल': 'L', 'एम': 'M', 'एन': 'N', 'ओ': 'O',
  'क्यू': 'Q', 'आर': 'R', 'एस': 'S', 'टी': 'T', 'यू': 'U', 'वी': 'V', 'डब्ल्यू': 'W',
  'डब्लू': 'W', 'एक्स': 'X', 'वाई': 'Y', 'जेड': 'Z', 'ज़ेड': 'Z', 'ज़ी': 'Z',
  'ਏ': 'A', 'ਬੀ': 'B', 'ਪੀ': 'P', 'ਸੀ': 'C', 'ਡੀ': 'D', 'ਈ': 'E', 'ਐਫ': 'F', 'ਜੀ': 'G',
  'ਐਚ': 'H', 'ਏਚ': 'H', 'ਆਈ': 'I', 'ਜੇ': 'J', 'ਕੇ': 'K', 'ਐਲ': 'L', 'ਐਮ': 'M', 'ਐਨ': 'N',
  'ਓ': 'O', 'ਕਿਊ': 'Q', 'ਕਯੂ': 'Q', 'ਆਰ': 'R', 'ਐਸ': 'S', 'ਟੀ': 'T', 'ਯੂ': 'U', 'ਵੀ': 'V',
  'ਡਬਲਯੂ': 'W', 'ਡਬਲਿਊ': 'W', 'ਡਬਲਿਯੂ': 'W', 'ਐਕਸ': 'X', 'ਵਾਈ': 'Y', 'ਜੈਡ': 'Z',
  'ay': 'A', 'bee': 'B', 'pee': 'P', 'see': 'C', 'dee': 'D', 'eff': 'F', 'gee': 'G',
  'aitch': 'H', 'jay': 'J', 'kay': 'K', 'ell': 'L', 'em': 'M', 'en': 'N', 'cue': 'Q',
  'are': 'R', 'ess': 'S', 'tee': 'T', 'you': 'U', 'vee': 'V', 'ex': 'X', 'why': 'Y', 'zed': 'Z',
};

final _splitter = RegExp(r'[\s.\-,_/]+');
final _epicLike = RegExp(r'^[A-Z]{3}[0-9]+$');

/// Punjabi words are written with or without the small signs (ਤਿੰਨ / ਤਿਨ, ਸੱਤ / ਸਤ, ਜ਼ੀਰੋ / ਜੀਰੋ):
/// they are looked up without them.
final _punjabiSigns = RegExp('[\u0a3c\u0a01\u0a02\u0a70\u0a71]');
String _plainPunjabi(String s) =>
    s.replaceAll('\u0a5b', '\u0a1c').replaceAll('\u0a5e', '\u0a2b').replaceAll(_punjabiSigns, '');

/// Tokens made only of letters/digits/number words/letter names, or null when the text is a name.
String? _asCode(String text) {
  final tokens = asciiDigits(text)
      .split(_splitter)
      .where((t) => t.isNotEmpty)
      .toList();
  if (tokens.isEmpty) return null;
  final out = StringBuffer();
  var repeat = 1;
  for (final token in tokens) {
    final raw = _plainPunjabi(token);
    final t = raw.toLowerCase();
    if (_repeatWords.containsKey(t) || _repeatWords.containsKey(raw)) {
      repeat = _repeatWords[t] ?? _repeatWords[raw]!;
      continue;
    }
    String? piece;
    if (RegExp(r'^[0-9]+$').hasMatch(t)) {
      piece = t;
    } else if (_digitWords.containsKey(t) || _digitWords.containsKey(raw)) {
      piece = _digitWords[t] ?? _digitWords[raw];
    } else if (_letterNames.containsKey(raw) || _letterNames.containsKey(t)) {
      piece = _letterNames[raw] ?? _letterNames[t];
    } else if (RegExp(r'^[a-z0-9]{1,12}$').hasMatch(t) &&
        RegExp(r'[0-9]').hasMatch(t)) {
      piece = t.toUpperCase(); // "xyz765", "2b"
    } else if (RegExp(r'^[a-z]$').hasMatch(t)) {
      piece = t.toUpperCase(); // a single spoken letter
    } else if (RegExp(r'^[a-z]{3}$').hasMatch(t) && tokens.length > 1) {
      piece = t.toUpperCase(); // "pba 423"
    } else {
      return null; // an ordinary word: this is a name
    }
    // "double five" -> 55: the repeat applies to the next digit (or letter)
    out.write(repeat > 1 ? piece! * repeat : piece);
    repeat = 1;
  }
  final s = out.toString().toUpperCase();
  return s.isEmpty ? null : s;
}

/// Cleans [heard] (said into [spokenInto]) and decides the box:
///  - an EPIC (3 letters + digits, or a prefix such as XYZ765) -> box 2, upper case;
///  - only digits -> box 2 (house / serial number);
///  - anything else -> the box it was spoken into, trimmed.
VoiceQuery cleanVoiceText(String heard, VoiceTarget spokenInto) {
  final trimmed = heard.trim();
  final code = _asCode(trimmed);
  if (code != null) {
    if (_epicLike.hasMatch(code)) return VoiceQuery(VoiceTarget.detail, code, isCode: true);
    if (RegExp(r'^[0-9]+$').hasMatch(code)) {
      return VoiceQuery(VoiceTarget.detail, code, isCode: true);
    }
  }
  return VoiceQuery(spokenInto, trimmed);
}
