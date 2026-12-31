"""Sound-alike ("fuzzy") search keys for names.

Names rarely match the voter roll's spelling (सुनिल / सुनील, Suneel / Sunil). Every name is
reduced to a *key* in which such spellings are the same string. The keys are written into the
ward file at BUILD time (this module; the PC does the work, the phone only compares strings) and
the app reduces what the worker types or says with the SAME rules (lib/services/search_keys.dart).
The two implementations must give identical keys. Change one, change both.

The `_hi` columns hold the customer's mother tongue: Hindi (Devanagari) or Punjabi (Gurmukhi).
`hi_key` handles both scripts.

Columns added to `voters` (all TEXT, extra columns are ignored by the format checks):
    k_name_hi, k_name_en, k_rel_hi, k_rel_en   <- name_hi, name_en, relative_name_hi, relative_name_en
"""
import re
import sqlite3

KEY_COLUMNS = [("k_name_hi", "name_hi", "hi"), ("k_name_en", "name_en", "en"),
               ("k_rel_hi", "relative_name_hi", "hi"), ("k_rel_en", "relative_name_en", "en")]

# precomposed nukta letters -> base letter + nukta (the nukta is then removed)
_NUKTA = {0x0958: "क", 0x0959: "ख", 0x095A: "ग", 0x095B: "ज",
          0x095C: "ड", 0x095D: "ढ", 0x095E: "फ", 0x095F: "य"}
_HI_MAP = {
    # long/short vowel signs and independent vowels
    "ी": "ि", "ू": "ु", "ै": "े", "ौ": "ो",
    "ई": "इ", "ऊ": "उ", "ऐ": "ए", "औ": "ओ",
    # sh / sh / s -> s ; v -> b ; retroflex n -> n
    "श": "स", "ष": "स", "व": "ब", "ण": "न",
}
# Punjabi (Gurmukhi): the same ideas, written with code points because many letters look alike
_NUKTA.update({0x0A33: "\u0a32", 0x0A36: "\u0a38", 0x0A59: "\u0a16", 0x0A5A: "\u0a17",
               0x0A5B: "\u0a1c", 0x0A5C: "\u0a21", 0x0A5E: "\u0a2b"})   # rra -> dda, as in Hindi
_HI_MAP.update({
    "\u0a40": "\u0a3f", "\u0a42": "\u0a41", "\u0a48": "\u0a47", "\u0a4c": "\u0a4b",   # ii uu ai au
    "\u0a08": "\u0a07", "\u0a0a": "\u0a09", "\u0a10": "\u0a0f", "\u0a14": "\u0a13",   # II UU AI AU
    "\u0a35": "\u0a2c", "\u0a23": "\u0a28",                                            # va nna
})
# nukta, adak bindi, bindi, virama, tippi, addak
_PA_DROP = re.compile("[\u0a3c\u0a01\u0a02\u0a4d\u0a70\u0a71]")
# a vowel written as carrier + sign -> the independent vowel (after the long signs became short)
_PA_CARRIER = [("\u0a73\u0a41", "\u0a09"), ("\u0a73\u0a4b", "\u0a13"), ("\u0a72\u0a3f", "\u0a07"),
               ("\u0a72\u0a47", "\u0a0f"), ("\u0a05\u0a3e", "\u0a06")]
_NASAL_HALANT = re.compile("[ङञणन]्(?=[क-ह])")


def ascii_digits(text: str) -> str:
    """Hindi and Punjabi digits as 0-9."""
    return "".join(chr(0x30 + ord(c) - 0x0966) if "\u0966" <= c <= "\u096f"
                   else chr(0x30 + ord(c) - 0x0A66) if "\u0a66" <= c <= "\u0a6f" else c
                   for c in str(text))


def hi_key(text: str) -> str:
    """Sound-alike key of a mother tongue text (Devanagari or Gurmukhi). Spaces and punctuation
    are ignored."""
    s = "".join(_NUKTA.get(ord(c), c) for c in str(text))
    s = s.replace("़", "")                      # nukta: ज़ -> ज, ड़ -> ड, फ़ -> फ ...
    s = s.replace("‍", "").replace("‌", "")
    s = ascii_digits(s)
    s = _NASAL_HALANT.sub("", s)                     # सञ्जय / सन्जय -> सजय
    s = s.replace("ँ", "").replace("ं", "")  # chandrabindu / anusvara: सिंह = सिँह = सिह
    s = s.replace("्", "")                      # halant
    s = _PA_DROP.sub("", s)
    s = "".join(_HI_MAP.get(c, c) for c in s)
    for a, b in _PA_CARRIER:
        s = s.replace(a, b)
    return "".join(c for c in s
                   if ("ऀ" <= c <= "ॿ" and c not in "।॥॰") or ("0" <= c <= "9")
                   or ("\u0a00" <= c <= "\u0a75"))


_EN_REPLACE = [("ph", "f"), ("sh", "s"), ("kh", "k"), ("gh", "g"), ("th", "t"), ("dh", "d"),
               ("bh", "b"), ("ee", "i"), ("oo", "u"), ("aa", "a"), ("y", "i"), ("w", "v")]
_EN_WORD = re.compile("[a-z0-9]+")
_EN_DOUBLE = re.compile(r"(.)\1+")


def en_key(text: str) -> str:
    """English sound-alike key (word by word; spaces are ignored in the result)."""
    out = []
    for w in _EN_WORD.findall(str(text).lower()):
        for a, b in _EN_REPLACE:
            w = w.replace(a, b)
        w = _EN_DOUBLE.sub(r"\1", w)
        while len(w) > 2 and w[-1] in "ha":          # silent trailing h / a: Sunita = Sunit
            w = w[:-1]
        out.append(w)
    return "".join(out)


def has_indic(text: str) -> bool:
    """True for a text with Devanagari or Gurmukhi letters (a mother tongue word)."""
    return any("\u0900" <= c <= "\u097f" or "\u0a00" <= c <= "\u0a7f" for c in str(text))


def key_for_word(word: str) -> str:
    """The key of a typed word: Hindi / Punjabi words use hi_key, others the English rules."""
    return hi_key(word) if has_indic(word) else en_key(word)


def add_search_keys(db_path) -> int:
    """Add (or refresh) the key columns of a ward file. Returns the number of voters."""
    con = sqlite3.connect(db_path)
    try:
        have = {r[1] for r in con.execute("PRAGMA table_info(voters)")}
        for key_col, src, _ in KEY_COLUMNS:
            if src not in have:
                continue
            if key_col not in have:
                con.execute(f"ALTER TABLE voters ADD COLUMN {key_col} TEXT")
        rows = []
        cols = [(k, s, kind) for k, s, kind in KEY_COLUMNS if s in have]
        if not cols:
            return 0
        sel = ", ".join(s for _, s, _ in cols)
        for row in con.execute(f"SELECT rowid, {sel} FROM voters"):
            keys = []
            for (_, _, kind), v in zip(cols, row[1:]):
                v = "" if v is None else str(v)
                keys.append(hi_key(v) if kind == "hi" else en_key(v))
            rows.append((*keys, row[0]))
        sets = ", ".join(f"{k} = ?" for k, _, _ in cols)
        con.executemany(f"UPDATE voters SET {sets} WHERE rowid = ?", rows)
        con.commit()
        return len(rows)
    finally:
        con.close()
