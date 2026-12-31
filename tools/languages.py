"""Everything that depends on the mother tongue of a customer, in one place for the Python tools.

An app is always English + ONE mother tongue: "hi" (Hindi) or "pa" (Punjabi, Gurmukhi script).
The columns that end in `_hi` (and relation_type, gender ...) are the MOTHER TONGUE columns: in a
Punjabi file they hold Gurmukhi text. Their names never change.

The app's own texts are in lib/l10n/app_text.dart. GENDER["..."][lang] must be exactly the same
words as `genderMale` / `genderFemale` there: the app's gender button filters on them.
"""
import sqlite3
import unicodedata

LANGUAGES = {"hi": "Hindi", "pa": "Punjabi"}
DEFAULT_LANGUAGE = "hi"

# app_config.label (the texts of the app's cards, details and filters)
LABELS = {
    "name_hi": {"hi": "मतदाता का नाम", "pa": "ਵੋਟਰ ਦਾ ਨਾਂ"},
    "relation_type": {"hi": "संबंध", "pa": "ਰਿਸ਼ਤਾ"},
    "relative_name_hi": {"hi": "पिता/पति/माता का नाम", "pa": "ਪਿਤਾ/ਪਤੀ/ਮਾਤਾ ਦਾ ਨਾਂ"},
    "age": {"hi": "आयु", "pa": "ਉਮਰ"},
    "gender": {"hi": "लिंग", "pa": "ਲਿੰਗ"},
    "house_no": {"hi": "मकान नं.", "pa": "ਮਕਾਨ ਨੰ."},
    "voter_id": {"hi": "वोटर ID (EPIC)", "pa": "ਵੋਟਰ ID (EPIC)"},
    "ward_no": {"hi": "वार्ड नं.", "pa": "ਵਾਰਡ ਨੰ."},
    "part_no": {"hi": "भाग संख्या", "pa": "ਭਾਗ ਨੰਬਰ"},
    "serial_no": {"hi": "क्रम संख्या", "pa": "ਲੜੀ ਨੰਬਰ"},
    "ps_no": {"hi": "मतदान केंद्र संख्या", "pa": "ਪੋਲਿੰਗ ਬੂਥ ਨੰਬਰ"},
    "polling_station": {"hi": "मतदान केंद्र", "pa": "ਪੋਲਿੰਗ ਬੂਥ"},
    "section": {"hi": "अनुभाग", "pa": "ਅਨੁਭਾਗ"},
    "town": {"hi": "शहर / गाँव", "pa": "ਸ਼ਹਿਰ / ਪਿੰਡ"},
    "police_station": {"hi": "पुलिस थाना", "pa": "ਪੁਲਿਸ ਥਾਣਾ"},
    "tehsil": {"hi": "तहसील", "pa": "ਤਹਿਸੀਲ"},
    "district": {"hi": "जिला", "pa": "ਜ਼ਿਲ੍ਹਾ"},
    "pin_code": {"hi": "पिन कोड", "pa": "ਪਿੰਨ ਕੋਡ"},
    "family_id": {"hi": "परिवार ID", "pa": "ਪਰਿਵਾਰ ID"},
    "mobile": {"hi": "मोबाइल", "pa": "ਮੋਬਾਈਲ"},
    "ac_name": {"hi": "विधानसभा", "pa": "ਵਿਧਾਨ ਸਭਾ"},
    "ps_address": {"hi": "मतदान केंद्र का पता", "pa": "ਪੋਲਿੰਗ ਬੂਥ ਦਾ ਪਤਾ"},
    "ward_name": {"hi": "वार्ड", "pa": "ਵਾਰਡ"},
    "post_office": {"hi": "डाकघर", "pa": "ਡਾਕਘਰ"},
    "panchayat": {"hi": "पंचायत", "pa": "ਪੰਚਾਇਤ"},
    "block": {"hi": "ब्लॉक", "pa": "ਬਲਾਕ"},
    "review_flag": {"hi": "जाँच", "pa": "ਜਾਂਚ"},
    "deleted": {"hi": "हटाया गया", "pa": "ਹਟਾਇਆ ਗਿਆ"},
}
# A Vidhan Sabha file keeps the AC number in ward_no
AC_WARD_LABEL = {"hi": "विधानसभा सं.", "pa": "ਵਿਧਾਨ ਸਭਾ ਨੰ."}

# app_config.slip_label_mt: the labels of a slip in the mother tongue (short: 58 mm paper).
# The English slip uses app_config.slip_label.
SLIP_LABELS = {
    "serial_no": {"hi": "क्रम संख्या", "pa": "ਲੜੀ ਨੰ."},
    "ward_no": {"hi": "वार्ड नं.", "pa": "ਵਾਰਡ ਨੰ."},
    "voter_id": {"hi": "वोटर ID", "pa": "ਵੋਟਰ ID"},
    "name_hi": {"hi": "नाम", "pa": "ਨਾਂ"},
    "name_en": {"hi": "नाम", "pa": "ਨਾਂ"},
    "relative_name_hi": {"hi": "पिता/पति का नाम", "pa": "ਪਿਤਾ/ਪਤੀ ਦਾ ਨਾਂ"},
    "relative_name_en": {"hi": "पिता/पति का नाम", "pa": "ਪਿਤਾ/ਪਤੀ ਦਾ ਨਾਂ"},
    "house_no": {"hi": "मकान नं.", "pa": "ਮਕਾਨ ਨੰ."},
    "age": {"hi": "आयु", "pa": "ਉਮਰ"},
    "gender": {"hi": "लिंग", "pa": "ਲਿੰਗ"},
    "gender_en": {"hi": "लिंग", "pa": "ਲਿੰਗ"},
    "ps_no": {"hi": "बूथ नं.", "pa": "ਬੂਥ ਨੰ."},
    "polling_station": {"hi": "मतदान केंद्र", "pa": "ਪੋਲਿੰਗ ਬੂਥ"},
}

# The words stored in `gender` / `relation_type`, by the English word in gender_en / relation_type_en
GENDER = {
    "Male": {"hi": "पुरुष", "pa": "ਪੁਰਸ਼"},
    "Female": {"hi": "महिला", "pa": "ਇਸਤਰੀ"},
    "Third Gender": {"hi": "तृतीय लिंग", "pa": "ਤੀਜਾ ਲਿੰਗ"},
}
RELATION = {
    "Father": {"hi": "पिता", "pa": "ਪਿਤਾ"},
    "Husband": {"hi": "पति", "pa": "ਪਤੀ"},
    "Mother": {"hi": "माता", "pa": "ਮਾਤਾ"},
    "Other": {"hi": "अन्य", "pa": "ਹੋਰ"},
}
# Other Punjabi spellings accepted in the Excel (and changed to the word above)
GENDER_INPUT = {"ਪੁਰਖ": "Male", "ਮਰਦ": "Male", "ਆਦਮੀ": "Male",
                "ਔਰਤ": "Female", "ਮਹਿਲਾ": "Female", "ਇਸਤ੍ਰੀ": "Female",
                "ਤੀਜਾ ਲਿੰਗ": "Third Gender", "ਹੋਰ": "Third Gender"}
RELATION_INPUT = {"ਪਿਓ": "Father", "ਪਿਉ": "Father", "ਬਾਪ": "Father",
                  "ਘਰਵਾਲਾ": "Husband", "ਖਸਮ": "Husband",
                  "ਮਾਂ": "Mother", "ਮਾਤਾ ਜੀ": "Mother", "ਅਨ੍ਯ": "Other"}

# app_meta texts the converters write; a file that still has the standard text of the other
# language gets the one of the customer's language at build time.
META_DEFAULTS = {
    "slip_footer": {"hi": "कृपया मतदान अवश्य करें", "pa": "ਕਿਰਪਾ ਕਰਕੇ ਵੋਟ ਜ਼ਰੂਰ ਪਾਓ"},
    "whatsapp_greeting": {"hi": "नमस्ते 🙏 आपकी मतदाता पर्ची",
                          "pa": "ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ 🙏 ਤੁਹਾਡੀ ਵੋਟਰ ਪਰਚੀ"},
}
# The two fixed texts of a slip (the app: symbolCaption / slipTitle in lib/l10n/app_text.dart; the
# builder's preview gets them from here through inspect_db / the page)
SLIP_CAPTION = {"hi": "चुनाव चिन्ह", "pa": "ਚੋਣ ਨਿਸ਼ਾਨ", "en": "Election Symbol"}
SLIP_TITLE = {"hi": "मतदाता पर्ची", "pa": "ਵੋਟਰ ਪਰਚੀ", "en": "Voter Slip"}
NO_NAME = {"hi": "नाम उपलब्ध नहीं", "pa": "ਨਾਂ ਉਪਲਬਧ ਨਹੀਂ", "en": "Name not available"}

# Vidhan Sabha: state -> dataset prefix and mother tongue (ac_to_db.py --state)
STATES = {
    "UP": {"prefix": "UP-VS-2027", "language": "hi"},
    "UK": {"prefix": "UK-VS-2027", "language": "hi"},
    "PB": {"prefix": "PB-VS-2027", "language": "pa"},
}
VS_ELECTION_NAME = {"hi": "विधानसभा चुनाव 2027", "pa": "ਵਿਧਾਨ ਸਭਾ ਚੋਣਾਂ 2027"}
MC_ELECTION_NAME = {"hi": "नगर निगम चुनाव 2026", "pa": "ਨਗਰ ਨਿਗਮ ਚੋਣਾਂ 2026"}
WARD_WORD = {"hi": "वार्ड", "pa": "ਵਾਰਡ"}

# One letter, two ways to write it: ਸ਼ as one code point or as ਸ + nukta. Punjabi names are
# stored in the second way, and the app changes typed text to it too (asStored in search_keys.dart).
PRECOMPOSED = {"\u0a33": "\u0a32\u0a3c", "\u0a36": "\u0a38\u0a3c", "\u0a59": "\u0a16\u0a3c",
               "\u0a5a": "\u0a17\u0a3c", "\u0a5b": "\u0a1c\u0a3c", "\u0a5e": "\u0a2b\u0a3c"}


def language_of(value) -> str:
    """'hi' / 'pa' from a settings value; missing = 'hi'. ValueError for anything else."""
    lang = str(value or DEFAULT_LANGUAGE).strip().lower()
    if lang not in LANGUAGES:
        raise ValueError('language must be "hi" (Hindi) or "pa" (Punjabi)')
    return lang


def nfc(text) -> str:
    return unicodedata.normalize("NFC", str(text))


def _lookup(words: dict, more: dict) -> dict:
    out = {}
    for english, by_lang in words.items():
        out[english.lower()] = english
        for w in by_lang.values():
            out[nfc(w)] = english
    out.update({nfc(k): v for k, v in more.items()})
    return out


_GENDER_IN = _lookup(GENDER, GENDER_INPUT)
_RELATION_IN = _lookup(RELATION, RELATION_INPUT)


def gender_en(word) -> str:
    """'Male' / 'Female' / 'Third Gender' for a known word of any language, else ''."""
    w = nfc(word or "").strip()
    return _GENDER_IN.get(w) or _GENDER_IN.get(w.lower(), "")


def relation_en(word) -> str:
    w = nfc(word or "").strip().rstrip(":").strip()
    return _RELATION_IN.get(w) or _RELATION_IN.get(w.lower(), "")


def detect_script(texts) -> str:
    """'hi' when most letters are Devanagari, 'pa' when they are Gurmukhi, '' when neither."""
    deva = gurm = 0
    for t in texts:
        for c in str(t or ""):
            deva += "\u0904" <= c <= "\u0939"
            gurm += "\u0a05" <= c <= "\u0a39"
    return "" if deva == gurm else "hi" if deva > gurm else "pa"


def detect_language(con: sqlite3.Connection) -> str:
    """The mother tongue of an open data file, from its names ('' = cannot tell)."""
    return detect_script(r[0] for r in con.execute("SELECT name_hi FROM voters LIMIT 2000"))


def mismatch_text(chosen: str, found: str) -> str:
    """The warning when the data is not in the chosen language, else ''."""
    if not found or found == chosen:
        return ""
    return (f"The names in this file are in {LANGUAGES[found]}, but the app language is "
            f"{LANGUAGES[chosen]}. The names stay in {LANGUAGES[found]}; choose "
            f'"English + {LANGUAGES[found]}" unless this is really what you want.')


def apply_language(db_path, lang: str) -> None:
    """Give a (TEMPORARY copy of a) ward or compact file the labels and the gender / relation words
    of `lang`. A label or text somebody changed by hand is kept: only the standard text of
    another language is replaced. The names of voters and places are never translated."""
    con = sqlite3.connect(db_path)
    try:
        meta = dict(con.execute("SELECT key, value FROM app_meta"))
        compact = str(meta.get("format") or "").startswith("compact-")
        is_ac = bool(str(meta.get("ac_no") or "").strip())

        cols = [r[1] for r in con.execute("PRAGMA table_info(app_config)")]
        if "slip_label_mt" not in cols:
            con.execute("ALTER TABLE app_config ADD COLUMN slip_label_mt TEXT")
        for column, by_lang in LABELS.items():
            new = AC_WARD_LABEL[lang] if is_ac and column == "ward_no" else by_lang[lang]
            known = set(by_lang.values()) | (set(AC_WARD_LABEL.values()) if column == "ward_no" else set())
            for old in known - {new}:
                con.execute("UPDATE app_config SET label = ? WHERE column_name = ? AND label = ?",
                            (new, column, old))
        for column, by_lang in SLIP_LABELS.items():
            text = AC_WARD_LABEL[lang] if is_ac and column == "ward_no" else by_lang[lang]
            con.execute("UPDATE app_config SET slip_label_mt = ? WHERE column_name = ?", (text, column))

        for (table, word, english), words, find in (
                (("g", "hi", "en") if compact else ("voters", "gender", "gender_en"), GENDER, gender_en),
                (("r", "hi", "en") if compact else ("voters", "relation_type", "relation_type_en"),
                 RELATION, relation_en)):
            pairs = con.execute(f"SELECT DISTINCT {word}, {english} FROM {table}").fetchall()
            for w, e in pairs:
                known = find(w) or ("" if str(w or "").strip() else find(e))
                if known and words[known][lang] != w:
                    con.execute(f"UPDATE {table} SET {word} = ? WHERE {word} IS ? AND {english} IS ?",
                                (words[known][lang], w, e))

        for key, by_lang in META_DEFAULTS.items():
            if meta.get(key) in set(by_lang.values()) - {by_lang[lang]}:
                con.execute("UPDATE app_meta SET value = ? WHERE key = ?", (by_lang[lang], key))
        con.execute("INSERT OR REPLACE INTO app_meta (key, value) VALUES ('language', ?)", (lang,))

        if lang == "pa":
            for table, columns in ((("n", ("hi",)),) if compact
                                   else (("voters", ("name_hi", "relative_name_hi")),)):
                for c in columns:
                    expr = c
                    for a, b in PRECOMPOSED.items():
                        expr = f"replace({expr}, '{a}', '{b}')"
                    con.execute(f"UPDATE {table} SET {c} = {expr} WHERE {c} != {expr}")
        con.commit()
    finally:
        con.close()
