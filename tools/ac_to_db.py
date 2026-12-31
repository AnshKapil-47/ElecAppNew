"""
ElecSarthi - convert ONE Vidhan Sabha constituency (AC, up to 8-10 lakh voters) into ONE
SQLite file for the app.

Usage (Windows):
    py -3 ac_to_db.py --ac 40 --name "अमरोहा" D:\\AC40              (a folder of .xlsx / .csv)
    py -3 ac_to_db.py --ac 40 --name "अमरोहा" AC40.xlsx
    py -3 ac_to_db.py --ac 40 --name "अमरोहा" p1-200.xlsx p201-400.xlsx --version 2
    py -3 ac_to_db.py --state PB --ac 40 --name "ਸੰਗਰੂਰ" D:\\PB40   (Punjab: Punjabi)

--state UP (default), UK (Uttarakhand) or PB (Punjab) sets the start of the dataset id and the
mother tongue (UP and UK Hindi, PB Punjabi).

Output (next to the first input, or --out FOLDER):
    UP-VS-2027-AC-040_v1.db          compact SQLite (see compact_db.py)
    UP-VS-2027-AC-040_v1_issues.csv  what was fixed or needs a look

Upload the .db in the web builder like a ward file. The builder encrypts it.

Reads the Vidhan Sabha Excel (ACNO, MACNAME, PARTNO, SRNO, VID, MVNAME, EFVNAME, MRNAME, EFRNAME,
MHOUSENO, MAGE, MSEX, MMOHALLA, Name / Address of Polling Station, Ward, Panchayat, Block ...;
Name of Polling Station EN = the booth name in English, optional) and
the same columns as excel_to_db.py (any order, first row = headers, first sheet). MunWard is not
needed: every voter gets the AC number. When there is no booth number column the part number is
the booth number. The files are read row by row, so 8 lakh voters need little memory.
CSV is much faster to read than Excel.
"""

import argparse
import contextlib
import csv
import os
import sqlite3
import sys
import tempfile
import time
from pathlib import Path

import compact_db
import excel_to_db as X
import languages as LG
import ward_schema as W

# ============================================================================
# SETTINGS - edit these
# ============================================================================
# dataset_id = <prefix>-AC-<nnn>; prefix, language and election name: STATES / VS_ELECTION_NAME
# in languages.py
ELECTION_TYPE = "Vidhan Sabha"
SLIP_HEADER = "{election} — {ac} {name}"
SLIP_FOOTER = X.SLIP_FOOTER

# The slip label of the ward column of a ward file (its app label: languages.AC_WARD_LABEL)
AC_SLIP_LABEL = "AC No"

# More header spellings than the ward Excel (added to excel_to_db.HEADER_ALIASES)
MORE_ALIASES = {
    "acno": ["acno"],
    "part": ["partnumber", "bhagsankhya"],
    "psno": ["pollingstationno", "psnumber", "boothnumber"],
    "ps": ["nameofpollingstation", "pollingstationname", "psname", "boothname"],
    "sr": ["slnoinpart", "serialnumber", "sno", "voterserialno"],
    "voterid": ["vid", "epicnumber", "idcardno", "voteridno"],
    "vf": ["mvname", "name", "namehi", "vname", "fmnameml", "voternamehi", "namehindi"],
    "evf": ["efvname", "nameen", "evname", "fmnameen", "voternameen", "nameenglish"],
    "rf": ["mrname", "relativenamehi", "rname", "rlnfmnmml", "fathername", "relativenamehindi"],
    "erf": ["efrname", "relativenameen", "ername", "rlnfmnmen", "relativenameenglish"],
    "rel": ["relationhi", "rlntype"],
    "age": ["mage"],
    "gender": ["msex"],
    "house": ["mhouseno", "housenumber", "chouseno", "housenohi"],
    "section": ["mmohalla", "sectionname", "sectionnamehi"],
    "town": ["mainvillage", "maintown"],
}
# Extra columns (ward_schema.OPTIONAL_FIELDS): header spellings -> database column
EXTRA_ALIASES = {
    "ac_name": ["macname", "acname"],
    "ps_address": ["addressofpollingstation", "pollingstationaddress"],
    "ward_name": ["ward", "wardname"],
    "post_office": ["postoffice"],
    "panchayat": ["panchayat", "grampanchayat"],
    "block": ["block"],
    "review_flag": ["reviewflag"],
    "deleted": ["deleted"],
    "polling_station_en": X.HEADER_ALIASES["ps_en"],
}
RELATION = {"father": "पिता", "f": "पिता", "fthr": "पिता", "husband": "पति", "h": "पति",
            "hsbn": "पति", "mother": "माता", "m": "माता", "mthr": "माता", "other": "अन्य",
            "o": "अन्य", "othr": "अन्य"}
GENDER = {"male": "पुरुष", "m": "पुरुष", "female": "महिला", "f": "महिला", "third gender": "लिंग",
          "third": "लिंग", "t": "लिंग", "तृतीय लिंग": "लिंग", "अन्य": "लिंग"}
REQUIRED = ["part", "sr", "voterid", "vf"]
BATCH = 5000


def input_files(paths):
    files = []
    for p in map(Path, paths):
        if p.is_dir():
            files += sorted(f for f in p.iterdir() if f.suffix.lower() in (".xlsx", ".csv")
                            and not f.name.startswith("~$") and not f.name.endswith("_issues.csv"))
        elif p.is_file():
            files.append(p)
        else:
            sys.exit(f"Not found: {p}")
    if not files:
        sys.exit("No .xlsx or .csv files found.")
    return files


def sheet_rows(path):
    """Rows of a file, one at a time (the first is the header)."""
    if path.suffix.lower() == ".csv":
        with open(path, newline="", encoding="utf-8-sig") as f:
            yield from csv.reader(f)
        return
    wb = X.openpyxl.load_workbook(path, read_only=True, data_only=True)
    try:
        yield from wb.worksheets[0].iter_rows(values_only=True)
    finally:
        wb.close()


def read_voters(path):
    """Dicts with the internal keys of excel_to_db (part, sr, voterid, vf ...)."""
    rows = sheet_rows(path)
    header = next(rows, None) or []
    norm = [X.norm_header(h) for h in header]
    idx = {}
    for key in X.HEADER_ALIASES.keys() | MORE_ALIASES.keys():
        for a in X.HEADER_ALIASES.get(key, []) + MORE_ALIASES.get(key, []):
            if a in norm:
                idx[key] = norm.index(a)
                break
    extra = {col: next(norm.index(a) for a in aliases if a in norm)
             for col, aliases in EXTRA_ALIASES.items() if any(a in norm for a in aliases)}
    missing = [k for k in REQUIRED if k not in idx]
    if missing:
        sys.exit(f"{path.name}: missing required columns: {missing}\nHeaders found: {list(header)}")
    for r in rows:
        if not r or all(c is None or c == "" for c in r):
            continue
        d = {k: (r[i] if i < len(r) else None) for k, i in idx.items()}
        d["_extra"] = {col: X.clean_text(r[i] if i < len(r) else None) for col, i in extra.items()}
        rel, sex = X.clean_text(d.get("rel")), X.clean_text(d.get("gender"))
        d["rel"] = RELATION.get(rel.lower(), rel)
        d["gender"] = GENDER.get(sex.lower(), sex)
        if X.to_int(d.get("psno")) is None:
            d["psno"] = d.get("part")          # Vidhan Sabha: booth number = part number
        yield d


def meta_for(ac, name, version, state="UP"):
    lang = LG.STATES[state]["language"]
    election = LG.VS_ELECTION_NAME[lang]
    return {
        "dataset_id": f"{LG.STATES[state]['prefix']}-AC-{ac:03d}",
        "dataset_name": f"{election} — {ac} {name}".strip(),
        "dataset_version": str(version),
        "election_type": ELECTION_TYPE,
        "ac_no": str(ac),
        "ac_name": name,
        "title_column": "name_hi",
        "subtitle_column": "name_en",
        "family_column": "family_id",
        "mobile_column": "mobile",
        "slip_header": SLIP_HEADER.format(election=election, ac=ac, name=name).strip(),
        "slip_footer": SLIP_FOOTER[lang],
        "whatsapp_greeting": X.WHATSAPP_GREETING[lang],
        "language": lang,
        "created_on": time.strftime("%Y-%m-%d"),
    }


def config_rows(lang="hi"):
    out = []
    for i, f in enumerate(W.FIELDS + W.OPTIONAL_FIELDS):
        label, slip = LG.LABELS[f[0]][lang] if f[0] in LG.LABELS else f[1], f[2]
        if f[0] == "ward_no":
            label, slip = LG.AC_WARD_LABEL[lang], AC_SLIP_LABEL
        out.append((f[0], label, slip, *f[3:8], i + 1,
                    W.SLIP_ORDER.index(f[0]) + 1 if f[0] in W.SLIP_ORDER else 0))
    return out


def convert(files, ac, name, version, db_path, issues_path, log=print, state="UP"):
    """Files -> temporary ward-format file -> compact file. Returns the counts."""
    lang = LG.STATES[state]["language"]
    with tempfile.TemporaryDirectory(dir=os.path.dirname(os.path.abspath(db_path))) as tmp:
        stage = os.path.join(tmp, "stage.db")
        con = sqlite3.connect(stage)
        n_issues = 0
        try:
            con.executescript("PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF;"
                              + W.VOTERS_DDL + ";" + W.CONFIG_DDL
                              + ";CREATE TABLE app_meta (key TEXT PRIMARY KEY, value TEXT);")
            for c in W.OPTIONAL_COLUMNS:
                con.execute(f"ALTER TABLE voters ADD COLUMN {c} TEXT")
            cols = [f[0] for f in W.FIELDS] + W.OPTIONAL_COLUMNS
            insert = (f"INSERT INTO voters ({','.join(cols)}) "
                      f"VALUES ({','.join('?' * len(cols))})")
            with open(issues_path, "w", newline="", encoding="utf-8-sig") as f:
                w = csv.writer(f)
                w.writerow(["ac", "voter_id", "field", "original_value", "action"])

                def flush(batch):
                    issues = []
                    rows = X.build_rows(batch, ac, issues, relation_optional=True, lang=lang)
                    con.executemany(insert, [tuple(r.get(c) for c in cols) for r in rows])
                    for r in rows:
                        for col, what in (("part_no", "part number"), ("serial_no", "serial number")):
                            if r[col] is None:
                                issues.append((ac, r["voter_id"], col, "", f"{what} missing"))
                    w.writerows(issues)
                    return len(issues)

                total = logged = 0
                for path in files:
                    log(f"Reading {path.name} ...")
                    batch = []
                    for d in read_voters(path):
                        if X.to_int(d.get("acno")) not in (None, ac):
                            sys.exit(f"{path.name}: has voters of AC {d['acno']}, but --ac is {ac}.")
                        # one part at a time: build_rows fills an unreadable village from the
                        # other voters of the same batch, which must not mix villages
                        if batch and (d["part"] != batch[-1]["part"] or len(batch) == BATCH):
                            n_issues += flush(batch)
                            total += len(batch)
                            batch = []
                            if total - logged >= 100_000:
                                logged = total
                                log(f"    {total:,} voters")
                        batch.append(d)
                    if batch:
                        n_issues += flush(batch)
                        total += len(batch)
                con.commit()
                if not total:
                    sys.exit("The files have no voter rows.")
                # Scanned rolls: keep every voter, only report these.
                empty = con.execute("SELECT part_no, serial_no FROM voters WHERE voter_id = ''").fetchall()
                w.writerows((ac, "", "voter_id", f"part {p} serial {s}", "voter ID missing - kept")
                            for p, s in empty)
                con.execute("CREATE INDEX tmp_id ON voters(voter_id)")
                dup = con.execute("SELECT voter_id, COUNT(*) FROM voters WHERE voter_id != '' "
                                  "GROUP BY voter_id HAVING COUNT(*) > 1").fetchall()
                w.writerows((ac, v, "voter_id", v, f"same voter ID {c} times - all kept, please check")
                            for v, c in dup)
                n_issues += len(empty) + len(dup)
            con.executemany("INSERT INTO app_config VALUES (?,?,?,?,?,?,?,?,?,?)", config_rows(lang))
            con.executemany("INSERT INTO app_meta VALUES (?,?)",
                            list(meta_for(ac, name, version, state).items()))
            con.commit()
        finally:
            con.close()
        with contextlib.closing(sqlite3.connect(stage)) as con:
            warning = LG.mismatch_text(lang, LG.detect_language(con))
        log("Making the compact file ...")
        info = compact_db.compact(stage, db_path)
    info.update(warning=warning, issues=n_issues, duplicates=len(dup), no_id=len(empty))
    return info


def main():
    ap = argparse.ArgumentParser(description="One Vidhan Sabha AC (Excel/CSV files) -> one SQLite file")
    ap.add_argument("inputs", nargs="+", help="files or folders (.xlsx / .csv)")
    ap.add_argument("--ac", type=int, required=True, help="AC number, e.g. 40")
    ap.add_argument("--state", type=str.upper, choices=list(LG.STATES), default="UP",
                    help="UP (default), UK = Uttarakhand, PB = Punjab (Punjabi)")
    ap.add_argument("--name", default="", help="AC name, shown in the app and on the slip")
    ap.add_argument("--version", type=int, default=1, help="raise for updated data of the same AC")
    ap.add_argument("--out", help="output folder (default: next to the first input)")
    a = ap.parse_args()

    files = input_files(a.inputs)
    first = Path(a.inputs[0]).resolve()
    out_dir = Path(a.out) if a.out else first.parent
    out_dir.mkdir(parents=True, exist_ok=True)
    prefix = LG.STATES[a.state]["prefix"]
    base = f"{prefix}-AC-{a.ac:03d}_v{a.version}"
    db_path, issues_path = out_dir / f"{base}.db", out_dir / f"{base}_issues.csv"
    t = time.time()
    info = convert(files, a.ac, a.name.strip(), a.version, db_path, issues_path, state=a.state)
    print()
    print(f"  AC              : {a.ac} {a.name}")
    print(f"  Dataset ID      : {prefix}-AC-{a.ac:03d}   version {a.version}")
    print(f"  Language        : {LG.LANGUAGES[LG.STATES[a.state]['language']]}")
    print(f"  Voters          : {info['voters']:,}")
    print(f"  Different names : {info['names']:,}")
    print(f"  Repeated IDs    : {info['duplicates']:,}    without ID: {info['no_id']:,}")
    print(f"  Issues          : {info['issues']:,} (see {issues_path.name})")
    print(f"  File            : {db_path}  ({db_path.stat().st_size / 1048576:.1f} MB)")
    print(f"  Time            : {time.time() - t:.0f} s")
    if info["warning"]:
        print(f"\nWARNING: --state is {a.state}. {info['warning']}")
    print("\nNext: upload this .db in the web builder.")


if __name__ == "__main__":
    for s in (sys.stdout, sys.stderr):
        try:
            s.reconfigure(encoding="utf-8")
        except Exception:
            pass
    main()
