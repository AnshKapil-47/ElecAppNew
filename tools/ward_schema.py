"""The final ElecSarthi ward data format, in one place for the Python tools.

One ward = one SQLite file with the tables `voters`, `app_config`, `app_meta`.
`excel_to_db.py` (the official converter) writes it from an Excel file;
`web_builder/core.py` checks`r`nuploaded files against REQUIRED_VOTER_COLUMNS.

KEEP IN SYNC with `FIELDS` in excel_to_db.py and with lib/models/ward_schema.dart.
"""

import sqlite3
import time

# The labels here are the Hindi ones; a Punjabi app gets its own from languages.py.
# (column, Hindi label, slip label, show_in_list, show_in_detail, searchable,
#  filterable, printable)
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

# Columns a file MAY have (the Vidhan Sabha Excel has them, ward files do not); same layout.
# They are only shown on the details screen (lib/screens/voter_detail_screen.dart).
OPTIONAL_FIELDS = [
    ("ac_name",           "विधानसभा",             "AC Name",          0, 1, 0, 0, 0),
    ("ps_address",        "मतदान केंद्र का पता",    "Booth Address",    0, 1, 0, 0, 0),
    ("ward_name",         "वार्ड",                "Ward",             0, 1, 0, 0, 0),
    ("post_office",       "डाकघर",                "Post Office",      0, 1, 0, 0, 0),
    ("panchayat",         "पंचायत",               "Panchayat",        0, 1, 0, 0, 0),
    ("block",             "ब्लॉक",                "Block",            0, 1, 0, 0, 0),
    ("review_flag",       "जाँच",                 "Review Flag",      0, 0, 0, 0, 0),
    ("deleted",           "हटाया गया",            "Deleted",          0, 1, 0, 0, 0),
    # the booth name in English, printed on the English slip (without it: polling_station)
    ("polling_station_en", "Booth Name",          "Booth",            0, 1, 0, 0, 0),
]
OPTIONAL_COLUMNS = [f[0] for f in OPTIONAL_FIELDS]

# The fixed order of the voter details on the slip (app_config.slip_order = position
# here + 1; 0 = not in the order). name_en / relative_name_en are only printed when
# their `printable` flag is switched on; they are then joined to the Hindi line.
SLIP_ORDER = ["serial_no", "ward_no", "voter_id", "name_hi", "name_en", "relative_name_hi",
              "relative_name_en", "house_no", "age", "gender_en", "ps_no", "polling_station"]

REQUIRED_VOTER_COLUMNS = ["id"] + [f[0] for f in FIELDS]
REQUIRED_TABLES = ["voters", "app_config", "app_meta"]
REQUIRED_CONFIG_COLUMNS = ["column_name", "label", "show_in_list", "show_in_detail",
                           "searchable", "filterable", "printable", "sort_order"]
INT_COLUMNS = {"age", "ward_no", "part_no", "serial_no", "ps_no"}

VOTERS_DDL = "CREATE TABLE voters (\n    id INTEGER PRIMARY KEY,\n" + ",\n".join(
    f"    {f[0]} {'INTEGER' if f[0] in INT_COLUMNS else 'TEXT'}" for f in FIELDS) + "\n)"

CONFIG_DDL = """CREATE TABLE app_config (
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
)"""

INDEXES = """
CREATE INDEX idx_part    ON voters(part_no, serial_no);
CREATE INDEX idx_ps      ON voters(ps_no);
CREATE INDEX idx_section ON voters(section);
CREATE INDEX idx_gender  ON voters(gender);
CREATE INDEX idx_house   ON voters(house_no);
CREATE UNIQUE INDEX idx_voter_id ON voters(voter_id);
CREATE INDEX idx_family  ON voters(family_id);
"""


def write_ward_db(path, rows, meta):
    """Write a ward file. `rows` = dicts with every FIELDS column; `meta` = the
    app_meta key/values (voter_count and created_on are filled in)."""
    con = sqlite3.connect(path)
    try:
        con.executescript(VOTERS_DDL + ";\n" + CONFIG_DDL +
                          ";\nCREATE TABLE app_meta (key TEXT PRIMARY KEY, value TEXT);")
        cols = [f[0] for f in FIELDS]
        con.executemany(
            f"INSERT INTO voters ({','.join(cols)}) VALUES ({','.join('?' * len(cols))})",
            [tuple(r.get(c) for c in cols) for r in rows])
        con.executemany(
            "INSERT INTO app_config VALUES (?,?,?,?,?,?,?,?,?,?)",
            [(f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7], i + 1,
              SLIP_ORDER.index(f[0]) + 1 if f[0] in SLIP_ORDER else 0)
             for i, f in enumerate(FIELDS)])
        meta = dict(meta, voter_count=str(len(rows)), created_on=time.strftime("%Y-%m-%d"))
        con.executemany("INSERT INTO app_meta VALUES (?,?)", list(meta.items()))
        con.executescript(INDEXES)
        con.commit()
        con.execute("VACUUM")
    finally:
        con.close()
