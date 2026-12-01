/// Sound-alike ("fuzzy") search keys for names: सुनिल = सुनील, Suneel = Sunil.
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
};
const _hiMap = {
  // long/short vowel signs and independent vowels
  'ी': 'ि', 'ू': 'ु', 'ै': 'े', 'ौ': 'ो',
  'ई': 'इ', 'ऊ': 'उ', 'ऐ': 'ए', 'औ': 'ओ',
  // sha / ssa / sa -> sa ; va -> ba ; retroflex na -> na
  'श': 'स', 'ष': 'स', 'व': 'ब', 'ण': 'न',
};
final _nasalHalant = RegExp('[ङञणन]्(?=[क-ह])');

/// Hindi (Devanagari) key. Spaces and punctuation are ignored.
String hiKey(String text) {
  final b = StringBuffer();
  for (final r in text.runes) {
    final mapped = _nukta[r];
    b.write(mapped ?? String.fromCharCode(r));
  }
  var s = b.toString();
  s = s.replaceAll('़', ''); // nukta
  s = s.replaceAll('‍', '').replaceAll('‌', '');
  final d = StringBuffer();
  for (final r in s.runes) {
    d.writeCharCode(r >= 0x0966 && r <= 0x096f ? 0x30 + r - 0x0966 : r);
  }
  s = d.toString();
  s = s.replaceAll(_nasalHalant, ''); // सञ्जय / सन्जय -> सजय
  s = s.replaceAll('ँ', '').replaceAll('ं', ''); // chandrabindu / anusvara
  s = s.replaceAll('्', ''); // halant
  final out = StringBuffer();
  for (final r in s.runes) {
    final c = _hiMap[String.fromCharCode(r)] ?? String.fromCharCode(r);
    final u = c.runes.first;
    final deva = u >= 0x0900 && u <= 0x097f && u != 0x0964 && u != 0x0965 && u != 0x0970;
    final digit = u >= 0x30 && u <= 0x39;
    if (deva || digit) out.write(c);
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

bool hasDevanagari(String text) =>
    text.runes.any((r) => r >= 0x0900 && r <= 0x097f);

/// The key of a typed word: Devanagari words use the Hindi rules, others the English ones.
String keyForWord(String word) => hasDevanagari(word) ? hiKey(word) : enKey(word);

/// A key shorter than this matches too much to be useful as a "similar" search.
int minSimilarKeyLength(String word) => hasDevanagari(word) ? 2 : 3;
