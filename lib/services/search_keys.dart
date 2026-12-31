/// Sound-alike ("fuzzy") search keys for names: सुनिल = सुनील, ਸੁਨਿਲ = ਸੁਨੀਲ, Suneel = Sunil.
///
/// The `_hi` columns hold the customer's mother tongue, Hindi (Devanagari) or Punjabi
/// (Gurmukhi); [hiKey] handles both scripts.
///
/// MUST give exactly the same keys as `tools/search_keys.py`, which writes the key
/// columns (`k_name_hi`, `k_name_en`, `k_rel_hi`, `k_rel_en`) into the ward file at
/// build time. The app only reduces what the worker types or says with these rules and
/// compares strings.
library;

const keyNameHi = 'k_name_hi';
const keyNameEn = 'k_name_en';
const keyRelHi = 'k_rel_hi';
const keyRelEn = 'k_rel_en';

const _nukta = {
  0x0958: 'क',
  0x0959: 'ख',
  0x095A: 'ग',
  0x095B: 'ज',
  0x095C: 'ड',
  0x095D: 'ढ',
  0x095E: 'फ',
  0x095F: 'य',
  // Punjabi (Gurmukhi), written with code points because many letters look alike
  0x0A33: '\u0a32', 0x0A36: '\u0a38', 0x0A59: '\u0a16', 0x0A5A: '\u0a17',
  0x0A5B: '\u0a1c', 0x0A5C: '\u0a21', 0x0A5E: '\u0a2b', // rra -> dda, as in Hindi
};
const _hiMap = {
  // long/short vowel signs and independent vowels
  'ी': 'ि', 'ू': 'ु', 'ै': 'े', 'ौ': 'ो',
  'ई': 'इ', 'ऊ': 'उ', 'ऐ': 'ए', 'औ': 'ओ',
  // sha / ssa / sa -> sa ; va -> ba ; retroflex na -> na
  'श': 'स', 'ष': 'स', 'व': 'ब', 'ण': 'न',
  // the same for Punjabi
  '\u0a40': '\u0a3f', '\u0a42': '\u0a41', '\u0a48': '\u0a47', '\u0a4c': '\u0a4b', // ii uu ai au
  '\u0a08': '\u0a07', '\u0a0a': '\u0a09', '\u0a10': '\u0a0f', '\u0a14': '\u0a13', // II UU AI AU
  '\u0a35': '\u0a2c', '\u0a23': '\u0a28', // va nna
};

/// Punjabi nukta, adak bindi, bindi, virama, tippi, addak.
final _paDrop = RegExp('[\u0a3c\u0a01\u0a02\u0a4d\u0a70\u0a71]');

/// A vowel written as carrier + sign -> the independent vowel (after long signs became short).
const _paCarrier = [
  ['\u0a73\u0a41', '\u0a09'], ['\u0a73\u0a4b', '\u0a13'], ['\u0a72\u0a3f', '\u0a07'],
  ['\u0a72\u0a47', '\u0a0f'], ['\u0a05\u0a3e', '\u0a06'], //
];

/// Hindi and Punjabi digits as 0-9.
String asciiDigits(String text) {
  final d = StringBuffer();
  for (final r in text.runes) {
    d.writeCharCode(r >= 0x0966 && r <= 0x096f
        ? 0x30 + r - 0x0966
        : r >= 0x0a66 && r <= 0x0a6f
            ? 0x30 + r - 0x0a66
            : r);
  }
  return d.toString();
}
final _nasalHalant = RegExp('[ङञणन]्(?=[क-ह])');

/// Key of a mother tongue text (Devanagari or Gurmukhi). Spaces and punctuation are ignored.
String hiKey(String text) {
  final b = StringBuffer();
  for (final r in text.runes) {
    final mapped = _nukta[r];
    b.write(mapped ?? String.fromCharCode(r));
  }
  var s = b.toString();
  s = s.replaceAll('़', ''); // nukta
  s = s.replaceAll('‍', '').replaceAll('‌', '');
  s = asciiDigits(s);
  s = s.replaceAll(_nasalHalant, ''); // सञ्जय / सन्जय -> सजय
  s = s.replaceAll('ँ', '').replaceAll('ं', ''); // chandrabindu / anusvara
  s = s.replaceAll('्', ''); // halant
  s = s.replaceAll(_paDrop, '');
  final short = StringBuffer();
  for (final r in s.runes) {
    final c = String.fromCharCode(r);
    short.write(_hiMap[c] ?? c);
  }
  s = short.toString();
  for (final r in _paCarrier) {
    s = s.replaceAll(r[0], r[1]);
  }
  final out = StringBuffer();
  for (final r in s.runes) {
    final c = String.fromCharCode(r);
    final u = c.runes.first;
    final deva = u >= 0x0900 && u <= 0x097f && u != 0x0964 && u != 0x0965 && u != 0x0970;
    final digit = u >= 0x30 && u <= 0x39;
    final gurmukhi = u >= 0x0a00 && u <= 0x0a75;
    if (deva || gurmukhi || digit) out.write(c);
  }
  return out.toString();
}

const _enReplace = [
  ['ph', 'f'], ['sh', 's'], ['kh', 'k'], ['gh', 'g'], ['th', 't'], ['dh', 'd'],
  ['bh', 'b'], ['ee', 'i'], ['oo', 'u'], ['aa', 'a'], ['y', 'i'], ['w', 'v'],
];
final _enWord = RegExp('[a-z0-9]+');
final _enDouble = RegExp(r'(.)\1+');

/// English key (word by word; spaces are ignored in the result).
String enKey(String text) {
  final out = StringBuffer();
  for (final m in _enWord.allMatches(text.toLowerCase())) {
    var w = m.group(0)!;
    for (final r in _enReplace) {
      w = w.replaceAll(r[0], r[1]);
    }
    w = w.replaceAllMapped(_enDouble, (m) => m.group(1)!);
    while (w.length > 2 && (w.endsWith('h') || w.endsWith('a'))) {
      w = w.substring(0, w.length - 1); // silent trailing h / a
    }
    out.write(w);
  }
  return out.toString();
}

/// True for a text with Devanagari or Gurmukhi letters (a mother tongue word).
bool hasIndic(String text) => text.runes
    .any((r) => (r >= 0x0900 && r <= 0x097f) || (r >= 0x0a00 && r <= 0x0a7f));

/// The key of a typed word: Hindi / Punjabi words use [hiKey], others the English rules.
String keyForWord(String word) => hasIndic(word) ? hiKey(word) : enKey(word);

/// A key shorter than this matches too much to be useful as a "similar" search.
int minSimilarKeyLength(String word) => hasIndic(word) ? 2 : 3;

/// Punjabi letters with a dot can be typed as one character or as letter + dot. The build
/// stores letter + dot (PRECOMPOSED in tools/languages.py), so typed text gets the same form.
const _precomposed = {
  '\u0a33': '\u0a32\u0a3c', '\u0a36': '\u0a38\u0a3c', '\u0a59': '\u0a16\u0a3c',
  '\u0a5a': '\u0a17\u0a3c', '\u0a5b': '\u0a1c\u0a3c', '\u0a5e': '\u0a2b\u0a3c', //
};
final _precomposedLetter = RegExp('[\u0a33\u0a36\u0a59\u0a5a\u0a5b\u0a5e]');
final _nativeNumber = RegExp('^[0-9\u0966-\u096f\u0a66-\u0a6f]+\$');

/// The words of a search box, written the way the data is stored: Punjabi letters as above, and a
/// number typed with Hindi or Punjabi digits as 0-9.
List<String> searchWords(String text) => [
      for (final w in text.trim().split(RegExp(r'\s+')))
        if (_nativeNumber.hasMatch(w))
          asciiDigits(w)
        else if (w.isNotEmpty)
          w.replaceAllMapped(_precomposedLetter, (m) => _precomposed[m.group(0)]!)
    ];
