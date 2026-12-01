"""Sound-alike ("fuzzy") search keys for names.

Names rarely match the voter roll's spelling (सुनिल / सुनील, Suneel / Sunil). Every name is
reduced to a *key* in which such spellings are the same string. The keys are written into the
ward file at BUILD time (this module; the PC does the work, the phone only compares strings) and
the app reduces what the worker types or says with the SAME rules (lib/services/search_keys.dart).
The two implementations must give identical keys. Change one, change both.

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
_NASAL_HALANT = re.compile("[ङञणन]्(?=[क-ह])")


def hi_key(text: str) -> str:
    """Hindi (Devanagari) sound-alike key. Spaces and punctuation are ignored."""
    s = "".join(_NUKTA.get(ord(c), c) for c in str(text))
    s = s.replace("़", "")                      # nukta: ज़ -> ज, ड़ -> ड, फ़ -> फ ...
    s = s.replace("‍", "").replace("‌", "")
    s = "".join(chr(0x30 + ord(c) - 0x0966) if "०" <= c <= "९" else c for c in s)
    s = _NASAL_HALANT.sub("", s)                     # सञ्जय / सन्जय -> सजय
    s = s.replace("ँ", "").replace("ं", "")  # chandrabindu / anusvara: सिंह = सिँह = सिह
    s = s.replace("्", "")                      # halant
    s = "".join(_HI_MAP.get(c, c) for c in s)
    return "".join(c for c in s
                   if ("ऀ" <= c <= "ॿ" and c not in "।॥॰") or ("0" <= c <= "9"))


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


def has_devanagari(text: str) -> bool:
    return any("ऀ" <= c <= "ॿ" for c in str(text))


def key_for_word(word: str) -> str:
    """The key of a typed word: Devanagari words use the Hindi rules, others the English ones."""
    return hi_key(word) if has_devanagari(word) else en_key(word)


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
