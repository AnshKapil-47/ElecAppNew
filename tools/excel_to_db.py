"""
ElecSarthi - convert ONE ward Excel file into ONE SQLite file for the app.

Usage (Windows):
    py -3 -m pip install openpyxl          (once)
    py -3 excel_to_db.py Ward28.xlsx
    py -3 excel_to_db.py Ward28.xlsx --version 2      (updated data for the same ward)

Output (next to the Excel file):
    CHD-MC-2026-WARD-28_v1.db          plain SQLite in the app's format
    CHD-MC-2026-WARD-28_v1_issues.csv  OCR problems that were fixed or flagged

Upload the .db in the web builder. The builder encrypts it with SQLCipher
using that customer's login - do not encrypt it yourself.

Expected Excel columns (any order, first sheet, first row = headers):
MunWard, PARTNO, MunPSNO, MunPoolingStation, SRNO, VOTERID, VFNAME, EVFNAME,
RFNAME, ERFNAME, RELATION, HOUSENO, AGE, GENDER, SECTION, Main Town or Village,
Police Station, Tehsil, District, Pin code   (Mobile is optional)
"""

import argparse
import csv
import os
import re
import sqlite3
import sys
import time
from collections import Counter

from search_keys import add_search_keys  # noqa: E402  (same folder)

try:
    import openpyxl
except ImportError:
    sys.exit("openpyxl is missing. Run:  py -3 -m pip install openpyxl")

# ============================================================================
# SETTINGS - edit these
# ============================================================================

DATASET_PREFIX = "CHD-MC-2026"                       # dataset_id = <prefix>-WARD-<n>
ELECTION_NAME_HI = "नगर निगम चुनाव 2026"              # shown in app + slip
ELECTION_TYPE = "Municipal"
SLIP_HEADER = "नगर निगम चुनाव 2026 — वार्ड {ward}"     # {ward} is replaced
SLIP_FOOTER = "कृपया मतदान अवश्य करें"
WHATSAPP_GREETING = "नमस्ते 🙏 आपकी मतदाता पर्ची"

# Columns in the output `voters` table, in display order.
# (column, Hindi label, slip label (English, as in the sample slip),
#  show_in_list, show_in_detail, searchable, filterable, printable)
FIELDS = [
    ("name_hi",           "मतदाता का नाम",        "Name",             1, 1, 1, 0, 1),
    ("name_en",           "Voter Name",           "Name (English)",   1, 1, 1, 0, 0),
    ("relation_type",     "संबंध",                "Relation",         0, 1, 0, 0, 0),
    ("relation_type_en",  "Relation",             "Relation",         0, 1, 0, 0, 0),
    ("relative_name_hi",  "पिता/पति/माता का नाम",   "Relative Name",    1, 1, 1, 0, 1),
    ("relative_name_en",  "Relative Name",        "Relative Name (English)", 0, 1, 1, 0, 0),
    ("age",               "आयु",                  "Age",              1, 1, 0, 0, 1),
    ("gender",            "लिंग",                 "Sex",              0, 1, 0, 1, 0),
    ("gender_en",         "Gender",               "Sex",              0, 1, 0, 0, 1),
    ("house_no",          "मकान नं.",             "House No",         1, 1, 1, 0, 1),
    ("voter_id",          "वोटर ID (EPIC)",       "Id Card",          1, 1, 1, 0, 1),
    ("ward_no",           "वार्ड नं.",             "Ward No",          0, 1, 0, 0, 1),
    ("part_no",           "भाग संख्या",           "Part No",          1, 1, 0, 1, 0),
    ("serial_no",         "क्रम संख्या",           "Voter Serial No",  1, 1, 0, 0, 1),
    ("ps_no",             "मतदान केंद्र संख्या",    "Booth No",         0, 1, 0, 1, 1),
    ("polling_station",   "मतदान केंद्र",          "Booth",            0, 1, 0, 0, 1),
    ("section",           "अनुभाग",               "Section",          0, 1, 0, 1, 0),
    ("town",              "शहर / गाँव",            "Town / Village",   0, 1, 0, 0, 0),
    ("police_station",    "पुलिस थाना",            "Police Station",   0, 1, 0, 0, 0),
    ("tehsil",            "तहसील",                "Tehsil",           0, 1, 0, 0, 0),
    ("district",          "जिला",                 "District",         0, 1, 0, 0, 0),
    ("pin_code",          "पिन कोड",              "Pin Code",         0, 1, 0, 0, 0),
    ("family_id",         "परिवार ID",             "Family ID",        0, 0, 0, 0, 0),
    ("mobile",            "मोबाइल",               "Mobile",           0, 1, 0, 0, 0),
]

# The fixed order of the voter details on the slip (app_config.slip_order = position
# here + 1; 0 = not in the order). name_en / relative_name_en are only printed when
# their `printable` flag is switched on; they are then joined to the Hindi line.
SLIP_ORDER = ["serial_no", "ward_no", "voter_id", "name_hi", "name_en", "relative_name_hi",
              "relative_name_en", "house_no", "age", "gender_en", "ps_no", "polling_station"]

# Excel header -> internal key (several spellings accepted)
HEADER_ALIASES = {
    "ward": ["munward", "ward", "wardno"],
    "part": ["partno", "part"],
    "psno": ["munpsno", "psno", "boothno"],
    "ps": ["munpoolingstation", "munpollingstation", "pollingstation"],
    "sr": ["srno", "serialno", "slno"],
    "voterid": ["voterid", "epic", "epicno"],
    "vf": ["vfname", "votername"],
    "evf": ["evfname"],
    "rf": ["rfname", "relativename"],
    "erf": ["erfname"],
    "rel": ["relation", "relationtype"],
    "house": ["houseno", "house"],
    "age": ["age"],
    "gender": ["gender", "sex"],
    "section": ["section"],
    "town": ["maintownorvillage", "town", "village"],
    "police": ["policestation"],
    "tehsil": ["tehsil"],
    "district": ["district"],
    "pin": ["pincode", "pin"],
    "mobile": ["mobile", "mobileno", "phone"],
}
REQUIRED = ["ward", "part", "sr", "voterid", "vf", "rel", "gender"]

# OCR clean-up maps (values seen in the data)
RELATION_MAP = {
    "पिता": ("पिता", "Father"),
    "पति": ("पति", "Husband"), "पति:": ("पति", "Husband"),
    "पत्त": ("पति", "Husband"), "पतति": ("पति", "Husband"),
    "माता": ("माता", "Mother"),
    "अन्य": ("अन्य", "Other"),
}
GENDER_MAP = {
    "पुरुष": ("पुरुष", "Male"),
    "महिला": ("महिला", "Female"),
    "लिंग": ("तृतीय लिंग", "Third Gender"),   # check in the quality report
}
JUNK_TOWN = {"मुख्य शहर :", "मुख्य शहर"}

# ============================================================================


def norm_header(h):
    return re.sub(r"[^a-z0-9]", "", str(h or "").lower())


def clean_text(v):
    if v is None:
        return ""
    s = str(v).replace("_x000D_", " ").replace("\r", " ").replace("\n", " ")
    s = re.sub(r"\s+", " ", s).strip()
    return s


def clean_ps(v):
    s = clean_text(v)
    s = re.sub(r"^Building \(with Room No\)\s*", "", s, flags=re.I)
    return s


def to_int(v):
    s = clean_text(v)
    if re.fullmatch(r"\d+", s):
        return int(s)
    if re.fullmatch(r"\d+\.0+", s):
        return int(float(s))
    return None


def build_rows(raw_rows, ward, issues, relation_optional=False):
    """`relation_optional`: a missing relation stays empty (Vidhan Sabha Excel without that
    column) instead of becoming "Other". `_extra` of a raw row = more columns, ready to store."""
    # most common town per ward, used when a cell is junk
    town_mode = Counter(clean_text(r.get("town")) for r in raw_rows
                        if clean_text(r.get("town")) not in JUNK_TOWN | {""})
    town_default = town_mode.most_common(1)[0][0] if town_mode else ""

    out = []
    for r in raw_rows:
        vid = clean_text(r.get("voterid")).upper()
        rel_raw = clean_text(r.get("rel"))
        rel_hi, rel_en = RELATION_MAP.get(rel_raw, ("अन्य", "Other"))
        if not rel_raw and relation_optional:
            rel_hi = rel_en = ""
        elif rel_raw not in RELATION_MAP:
            issues.append((ward, vid, "relation", rel_raw, "set to अन्य / Other"))
        g_raw = clean_text(r.get("gender"))
        if g_raw in GENDER_MAP:
            g_hi, g_en = GENDER_MAP[g_raw]
            if g_raw == "लिंग":
                issues.append((ward, vid, "gender", g_raw, "set to तृतीय लिंग - please verify"))
        else:
            g_hi, g_en = "", ""
            issues.append((ward, vid, "gender", g_raw, "unreadable - left empty"))
        age = to_int(r.get("age"))
        if age is None:
            if clean_text(r.get("age")):
                issues.append((ward, vid, "age", clean_text(r.get("age")), "unreadable - left empty"))
        elif not (18 <= age <= 120):
            issues.append((ward, vid, "age", str(age), "below 18 (likely OCR error) - left empty"))
            age = None
        name_hi = clean_text(r.get("vf"))
        if not name_hi:
            issues.append((ward, vid, "name", "", "Hindi name missing"))
        town = clean_text(r.get("town"))
        if town in JUNK_TOWN or not town:
            town = town_default
        house = clean_text(r.get("house"))
        part = to_int(r.get("part"))
        mobile = re.sub(r"\D", "", clean_text(r.get("mobile")))[-10:] or None
        out.append({
            "name_hi": name_hi,
            "name_en": clean_text(r.get("evf")).upper(),
            "relation_type": rel_hi,
            "relation_type_en": rel_en,
            "relative_name_hi": clean_text(r.get("rf")),
            "relative_name_en": clean_text(r.get("erf")).upper(),
            "age": age,
            "gender": g_hi,
            "gender_en": g_en,
            "house_no": house,
            "voter_id": vid,
            "ward_no": ward,
            "part_no": part,
            "serial_no": to_int(r.get("sr")),
            "ps_no": to_int(r.get("psno")),
            "polling_station": clean_ps(r.get("ps")),
            "section": clean_text(r.get("section")),
            "town": town,
            "police_station": clean_text(r.get("police")),
            "tehsil": clean_text(r.get("tehsil")),
            "district": clean_text(r.get("district")),
            "pin_code": clean_text(r.get("pin")),
            # family = same ward + part + house number
            "family_id": (f"{ward}-{part}-" + re.sub(r"\s+", "", house).upper()) if house else None,
            "mobile": mobile if mobile and len(mobile) == 10 else None,
            **r.get("_extra", {}),
        })
    out.sort(key=lambda x: (x["part_no"] or 0, x["serial_no"] or 0))
    return out


INT_COLS = {"age", "ward_no", "part_no", "serial_no", "ps_no"}


def write_db(path, ward, rows, version):
    if os.path.exists(path):
        os.remove(path)
    con = sqlite3.connect(path)
    c = con.cursor()
    cols = [f[0] for f in FIELDS]
    col_sql = ",\n    ".join(f"{col} {'INTEGER' if col in INT_COLS else 'TEXT'}" for col in cols)
    c.executescript(f"""
CREATE TABLE voters (
    id INTEGER PRIMARY KEY,
    {col_sql}
);
CREATE TABLE app_config (
    column_name TEXT PRIMARY KEY,
    label TEXT,
    slip_label TEXT,
    show_in_list INTEGER DEFAULT 0,
    show_in_detail INTEGER DEFAULT 1,
    searchable INTEGER DEFAULT 0,
    filterable INTEGER DEFAULT 0,
    printable INTEGER DEFAULT 0,
    sort_order INTEGER DEFAULT 0,
    slip_order INTEGER DEFAULT 0
);
CREATE TABLE app_meta (key TEXT PRIMARY KEY, value TEXT);
""")
    ph = ",".join("?" * len(cols))
    c.executemany(f"INSERT INTO voters ({','.join(cols)}) VALUES ({ph})",
                  [tuple(r[col] for col in cols) for r in rows])
    c.executemany("INSERT INTO app_config VALUES (?,?,?,?,?,?,?,?,?,?)",
                  [(f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7], i + 1,
              SLIP_ORDER.index(f[0]) + 1 if f[0] in SLIP_ORDER else 0)
                   for i, f in enumerate(FIELDS)])
    meta = {
        "dataset_id": f"{DATASET_PREFIX}-WARD-{ward}",
        "dataset_name": f"{ELECTION_NAME_HI} — वार्ड {ward}",
        "dataset_version": str(version),
        "election_type": ELECTION_TYPE,
        "ward_no": str(ward),
        "title_column": "name_hi",
        "subtitle_column": "name_en",
        "family_column": "family_id",
        "mobile_column": "mobile",
        "slip_header": SLIP_HEADER.format(ward=ward),
        "slip_footer": SLIP_FOOTER,
        "whatsapp_greeting": WHATSAPP_GREETING,
        "voter_count": str(len(rows)),
        "created_on": time.strftime("%Y-%m-%d"),
    }
    c.executemany("INSERT INTO app_meta VALUES (?,?)", list(meta.items()))
    c.executescript("""
CREATE INDEX idx_part    ON voters(part_no, serial_no);
CREATE INDEX idx_ps      ON voters(ps_no);
CREATE INDEX idx_section ON voters(section);
CREATE INDEX idx_gender  ON voters(gender);
CREATE INDEX idx_house   ON voters(house_no);
CREATE UNIQUE INDEX idx_voter_id ON voters(voter_id);
CREATE INDEX idx_family  ON voters(family_id);
""")
    con.commit()
    con.execute("VACUUM")
    ok = con.execute("PRAGMA integrity_check").fetchone()[0]
    n = con.execute("SELECT COUNT(*) FROM voters").fetchone()[0]
    con.close()
    add_search_keys(path)        # sound-alike name keys for the app's fuzzy search
    if ok != "ok" or n != len(rows):
        sys.exit(f"Ward {ward}: verification failed ({ok}, {n} rows)")
    return meta["dataset_id"]



def read_excel(path):
    print(f"Reading {path} ...")
    wb = openpyxl.load_workbook(path, read_only=True, data_only=True)
    rows = wb.worksheets[0].iter_rows(values_only=True)
    header = next(rows)
    norm = [norm_header(h) for h in header]
    idx = {}
    for key, aliases in HEADER_ALIASES.items():
        for a in aliases:
            if a in norm:
                idx[key] = norm.index(a)
                break
    missing = [k for k in REQUIRED if k not in idx]
    if missing:
        sys.exit(f"Missing required columns: {missing}\nHeaders found: {header}")
    data = []
    for r in rows:
        if r is None or all(c is None for c in r):
            continue
        data.append({k: (r[i] if i < len(r) else None) for k, i in idx.items()})
    wb.close()
    return data


def main():
    ap = argparse.ArgumentParser(description="One ward Excel -> one SQLite file")
    ap.add_argument("excel")
    ap.add_argument("--version", type=int, default=1, help="raise for updated data of the same ward")
    ap.add_argument("--out", help="output folder (default: next to the Excel file)")
    a = ap.parse_args()

    raw = read_excel(a.excel)
    if not raw:
        sys.exit("The Excel file has no voter rows.")
    wards = Counter(to_int(r.get("ward")) for r in raw)
    wards.pop(None, None)
    if len(wards) != 1:
        sys.exit(f"This file must contain exactly ONE ward, found: {dict(wards)}")
    ward = next(iter(wards))

    issues = []
    rows = build_rows(raw, ward, issues)
    dup = [v for v, k in Counter(r["voter_id"] for r in rows).items() if k > 1]
    if dup:
        sys.exit(f"Duplicate voter IDs in the Excel: {dup[:10]} - fix them first")
    if any(not r["voter_id"] for r in rows):
        sys.exit("Some rows have no VOTERID - fix them first")

    out_dir = a.out or os.path.dirname(os.path.abspath(a.excel))
    os.makedirs(out_dir, exist_ok=True)
    base = f"{DATASET_PREFIX}-WARD-{ward:02d}_v{a.version}"
    db_path = os.path.join(out_dir, base + ".db")
    dataset_id = write_db(db_path, ward, rows, a.version)

    with open(os.path.join(out_dir, base + "_issues.csv"), "w", newline="", encoding="utf-8-sig") as f:
        w = csv.writer(f)
        w.writerow(["ward", "voter_id", "field", "original_value", "action"])
        w.writerows(issues)

    print()
    print(f"  Ward        : {ward}")
    print(f"  Dataset ID  : {dataset_id}")
    print(f"  Version     : {a.version}")
    print(f"  Voters      : {len(rows):,}")
    print(f"  Parts       : {len({r['part_no'] for r in rows})}")
    print(f"  Families    : {len({r['family_id'] for r in rows if r['family_id']}):,}")
    print(f"  Issues      : {len(issues)} (see {base}_issues.csv)")
    print(f"  File        : {db_path}  ({os.path.getsize(db_path) / 1048576:.1f} MB)")
    print("\nNext: upload this .db in the web builder.")


if __name__ == "__main__":
    main()
