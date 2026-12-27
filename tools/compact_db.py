#!/usr/bin/env python
"""Compact data format for BIG files (one Vidhan Sabha AC, up to about 8-10 lakh voters).

The ward format stores every text again in every row (district, booth, "राम कुमार" ...). For one
ward that is fine; for 8 lakh voters it is close to 1 GB. The compact format holds the same
data with every repeated text stored ONCE, and small numbers in the voter row:

    v      one narrow row per voter, ids 1..N in (part, serial) order
    n      every different name (Hindi + English + sound-alike keys), used for voters AND relatives
    h      every different house number
    p      every different part / booth / section / address, with the first and last voter id
    g, r   gender and relation words
    epfx   the first 3 letters of the voter IDs
    fam    only the family ids that are not simply <ward>-<part>-<house>
    voters a VIEW with exactly the columns of the ward format (so checks and tools keep working)

Searching looks a word up in the small lists (n, h) and then follows an index to the voters.

The reader is lib/services/compact_queries.dart: KEEP THE TWO IN STEP
(app_meta `format` = COMPACT_FORMAT; an app that does not know the number refuses the file).
"""
from __future__ import annotations

import json
import re
import sqlite3
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import search_keys as SK  # noqa: E402
import ward_schema as W  # noqa: E402

COMPACT_FORMAT = "compact-1"
# The same file as it is put into the APK: without its indexes (see strip_indexes).
SHIPPED_FORMAT = "compact-2"
# A ward file with more voters than this is converted at build time.
COMPACT_ABOVE = 60_000
# The same text must be in lib/services/compact_queries.dart (partial index).
STD_EPIC_GLOB = "[A-Z][A-Z][A-Z][0-9][0-9][0-9][0-9][0-9][0-9][0-9]"
_STD_EPIC = re.compile(r"[A-Z]{3}[0-9]{7}")

PLACE = ["ward_no", "part_no", "ps_no", "polling_station", "section", "town",
         "police_station", "tehsil", "district", "pin_code"]

# Columns only some files have (ward_schema.OPTIONAL_FIELDS): stored when any voter has a value.
VOTER_EXTRA = ["review_flag", "deleted"]                  # differ from voter to voter -> v
PLACE_EXTRA = [c for c in W.OPTIONAL_COLUMNS if c not in VOTER_EXTRA]     # -> p

DDL = """
CREATE TABLE v (id INTEGER PRIMARY KEY, name INTEGER, rel INTEGER, rt INTEGER, age INTEGER,
                sex INTEGER, house INTEGER, voter_id TEXT, place INTEGER, serial_no INTEGER,
                family INTEGER, mobile TEXT);
CREATE TABLE n (id INTEGER PRIMARY KEY, hi TEXT, en TEXT, kh TEXT, ke TEXT);
CREATE TABLE h (id INTEGER PRIMARY KEY, no TEXT);
CREATE TABLE g (id INTEGER PRIMARY KEY, hi TEXT, en TEXT);
CREATE TABLE r (id INTEGER PRIMARY KEY, hi TEXT, en TEXT);
CREATE TABLE p (id INTEGER PRIMARY KEY, ward_no INTEGER, part_no INTEGER, ps_no INTEGER,
                polling_station TEXT, section TEXT, town TEXT, police_station TEXT, tehsil TEXT,
                district TEXT, pin_code TEXT, first_id INTEGER, last_id INTEGER);
CREATE TABLE fam (id INTEGER PRIMARY KEY, key TEXT);
CREATE TABLE epfx (pfx TEXT PRIMARY KEY) WITHOUT ROWID;
"""

DERIVED_FAMILY = "p.ward_no || '-' || p.part_no || '-' || upper(replace(h.no, ' ', ''))"

VIEW = f"""
CREATE VIEW voters AS SELECT
  v.id AS id, a.hi AS name_hi, a.en AS name_en, r.hi AS relation_type, r.en AS relation_type_en,
  b.hi AS relative_name_hi, b.en AS relative_name_en, v.age AS age, g.hi AS gender,
  g.en AS gender_en, h.no AS house_no, v.voter_id AS voter_id, p.ward_no AS ward_no,
  p.part_no AS part_no, v.serial_no AS serial_no, p.ps_no AS ps_no,
  p.polling_station AS polling_station, p.section AS section, p.town AS town,
  p.police_station AS police_station, p.tehsil AS tehsil, p.district AS district,
  p.pin_code AS pin_code,
  CASE WHEN v.family IS NULL THEN NULL ELSE coalesce(
    (SELECT key FROM fam WHERE fam.id = v.family), {DERIVED_FAMILY}) END AS family_id,
  v.mobile AS mobile{{extra}}
FROM v CROSS JOIN n a ON a.id = v.name CROSS JOIN n b ON b.id = v.rel
  CROSS JOIN r ON r.id = v.rt CROSS JOIN g ON g.id = v.sex
  CROSS JOIN h ON h.id = v.house CROSS JOIN p ON p.id = v.place
"""

INDEXES = f"""
CREATE INDEX v_name  ON v(name, rel, sex, age);
CREATE INDEX v_rel   ON v(rel, sex, age);
CREATE INDEX v_house ON v(house, serial_no);
CREATE INDEX v_epic  ON v(voter_id);
CREATE INDEX v_epic_odd ON v(voter_id) WHERE voter_id NOT GLOB '{STD_EPIC_GLOB}';
CREATE INDEX v_mobile ON v(mobile) WHERE mobile IS NOT NULL;
"""


def is_compact(con: sqlite3.Connection) -> bool:
    try:
        row = con.execute("SELECT value FROM app_meta WHERE key = 'format'").fetchone()
    except sqlite3.DatabaseError:
        return False
    return bool(row) and str(row[0]).startswith("compact-")


def is_compact_file(path) -> bool:
    con = sqlite3.connect(f"file:{Path(path).as_posix()}?mode=ro", uri=True)
    try:
        return is_compact(con)
    finally:
        con.close()


class _Ids:
    """Different values -> 1, 2, 3 ... in order of first appearance."""

    def __init__(self):
        self.ids: dict = {}

    def __call__(self, key):
        i = self.ids.get(key)
        if i is None:
            i = self.ids[key] = len(self.ids) + 1
        return i


def _s(v) -> str:
    return "" if v is None else str(v)


def compact(src, dst, log=lambda text: None) -> dict:
    """Write the compact copy of the ward-format file `src` to `dst`. `src` is not changed.

    Voters are ordered by part and serial number. Returns {voters, names, houses, places}.
    Raises ValueError if the copy does not hold the same voters.
    """
    src, dst = Path(src), Path(dst)
    if dst.exists():
        dst.unlink()
    inp = sqlite3.connect(f"file:{src.as_posix()}?mode=ro", uri=True)
    out = sqlite3.connect(dst)
    try:
        out.executescript("PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF; "
                          "PRAGMA cache_size = -200000;" + DDL)
        have = {r[1] for r in inp.execute("PRAGMA table_info(voters)")}
        filled = [c for c in W.OPTIONAL_COLUMNS if c in have and inp.execute(
            f"SELECT 1 FROM voters WHERE {c} IS NOT NULL AND {c} != '' LIMIT 1").fetchone()]
        v_extra = [c for c in VOTER_EXTRA if c in filled]
        p_extra = [c for c in PLACE_EXTRA if c in filled]
        for table, columns in (("v", v_extra), ("p", p_extra)):
            for c in columns:
                out.execute(f"ALTER TABLE {table} ADD COLUMN {c} TEXT")
        for t in ("app_config", "app_meta"):
            sql = inp.execute("SELECT sql FROM sqlite_master WHERE name = ?", (t,)).fetchone()[0]
            out.execute(sql)
            rows = inp.execute(f"SELECT * FROM {t}").fetchall()
            if rows:
                out.executemany(f"INSERT INTO {t} VALUES ({','.join('?' * len(rows[0]))})", rows)

        names, houses, places, genders, rels = _Ids(), _Ids(), _Ids(), _Ids(), _Ids()
        first, last = {}, {}                 # place id -> first / last voter id
        fam_first, fam_last = {}, {}         # family text -> first / last voter id
        fam_odd = {}                         # first voter id -> family text that is not derived
        prefixes = set()
        cols = ["name_hi", "name_en", "relation_type", "relation_type_en", "relative_name_hi",
                "relative_name_en", "age", "gender", "gender_en", "house_no", "voter_id",
                "serial_no", "family_id", "mobile"]
        sel = ", ".join(cols + v_extra + PLACE + p_extra)
        n_v = len(cols) + len(v_extra)
        cur = inp.execute(f"SELECT {sel} FROM voters ORDER BY part_no, serial_no, id")

        def rows_out():
            for i, row in enumerate(cur, 1):
                (nh, ne, rh, re_, fh, fe, age, gh, ge, house, vid, serial, fam, mob) = row[:14]
                more = [_s(x).strip() or None for x in row[14:n_v]]
                place = row[n_v:]
                pid = places(place)
                first.setdefault(pid, i)
                last[pid] = i
                vid = _s(vid)
                if _STD_EPIC.fullmatch(vid):
                    prefixes.add(vid[:3])
                house = _s(house)
                f = None
                if fam not in (None, ""):
                    f = fam_first.setdefault(fam, i)
                    fam_last[fam] = i
                    derived = None
                    if place[0] is not None and place[1] is not None:
                        up = "".join(c.upper() if c.isascii() else c for c in house.replace(" ", ""))
                        derived = f"{place[0]}-{place[1]}-{up}"
                    if fam != derived:
                        fam_odd[f] = fam
                if i % 100_000 == 0:
                    log(f"{i:,} voters")
                yield (i, names((_s(nh), _s(ne))), names((_s(fh), _s(fe))), rels((_s(rh), _s(re_))),
                       age, genders((_s(gh), _s(ge))), houses(house), vid, pid, serial, f,
                       _s(mob).strip() or None, *more)

        out.executemany(f"INSERT INTO v VALUES ({','.join('?' * (12 + len(v_extra)))})", rows_out())
        out.executemany("INSERT INTO n VALUES (?,?,?,?,?)",
                        ((i, hi, en, SK.hi_key(hi), SK.en_key(en))
                         for (hi, en), i in names.ids.items()))
        out.executemany("INSERT INTO h VALUES (?,?)", ((i, t) for t, i in houses.ids.items()))
        out.executemany("INSERT INTO g VALUES (?,?,?)", ((i, *t) for t, i in genders.ids.items()))
        out.executemany("INSERT INTO r VALUES (?,?,?)", ((i, *t) for t, i in rels.ids.items()))
        columns = ["id"] + PLACE + p_extra + ["first_id", "last_id"]
        out.executemany(f"INSERT INTO p ({','.join(columns)}) VALUES ({','.join('?' * len(columns))})",
                        ((i, *t, first[i], last[i]) for t, i in places.ids.items()))
        out.executemany("INSERT INTO fam VALUES (?,?)", fam_odd.items())
        out.executemany("INSERT INTO epfx VALUES (?)", ((x,) for x in sorted(prefixes)))
        out.execute(VIEW.replace("{extra}", "".join(
            f",\n  {t}.{c} AS {c}" for t, cs in (("v", v_extra), ("p", p_extra)) for c in cs)))
        for c in W.OPTIONAL_COLUMNS:
            if c not in filled:
                out.execute("DELETE FROM app_config WHERE column_name = ?", (c,))

        total = out.execute("SELECT COUNT(*) FROM v").fetchone()[0]
        span = max((fam_last[k] - fam_first[k] for k in fam_first), default=0)
        out.executescript(INDEXES)
        if span > 5000:                      # families spread over the file: they need an index
            out.execute("CREATE INDEX v_family ON v(family) WHERE family IS NOT NULL")
        upper = all(en == en.upper() for _, en in names.ids)
        out.executemany("INSERT OR REPLACE INTO app_meta VALUES (?,?)", [
            ("format", COMPACT_FORMAT), ("voter_count", str(total)), ("family_span", str(span)),
            ("names_upper", "1" if upper else "0")])
        out.commit()
        out.execute("ANALYZE")
        out.commit()
        out.execute("VACUUM")
        _check_same(inp, out, total, filled)
        return {"voters": total, "names": len(names.ids), "houses": len(houses.ids),
                "places": len(places.ids)}
    finally:
        out.close()
        inp.close()


def strip_indexes(path) -> int:
    """Take the indexes out of `path` (a TEMPORARY copy, ward or compact format) before it is
    encrypted: they are about half of an AC file and the phone makes them again in seconds.

    app_meta `build_indexes` = JSON list of the CREATE INDEX statements; the app
    (VoterRepository) runs them once, inside the encrypted file, at the first login.
    Returns the number of indexes taken out.
    """
    con = sqlite3.connect(path, isolation_level=None)
    try:
        indexes = con.execute("SELECT name, sql FROM sqlite_master WHERE type = 'index' "
                              "AND sql IS NOT NULL ORDER BY rowid").fetchall()
        if not indexes:
            return 0
        has_stats = con.execute(
            "SELECT 1 FROM sqlite_master WHERE name = 'sqlite_stat1'").fetchone()
        stats = con.execute("SELECT tbl, idx, stat FROM sqlite_stat1").fetchall() if has_stats else []
        con.execute("BEGIN")
        for name, _ in indexes:
            con.execute(f'DROP INDEX "{name}"')
        if has_stats:                        # DROP INDEX forgets them; the query planner needs them
            con.execute("DELETE FROM sqlite_stat1")
            con.executemany("INSERT INTO sqlite_stat1 VALUES (?,?,?)", stats)
        con.execute("DELETE FROM app_meta WHERE key = 'build_indexes'")
        con.execute("INSERT INTO app_meta (key, value) VALUES ('build_indexes', ?)",
                    (json.dumps([sql for _, sql in indexes]),))
        if is_compact(con):
            con.execute("UPDATE app_meta SET value = ? WHERE key = 'format'", (SHIPPED_FORMAT,))
        con.execute("COMMIT")
        con.execute("VACUUM")
        return len(indexes)
    finally:
        con.close()


def _check_same(inp, out, total: int, extra: list) -> None:
    """Every voter must come back out of the compact file exactly as it went in."""
    cols = W.REQUIRED_VOTER_COLUMNS[1:] + extra
    sel = ", ".join("age" if c == "age" else f"coalesce({c}, '')" for c in cols)
    a = inp.execute(f"SELECT {sel} FROM voters ORDER BY part_no, serial_no, id")
    b = out.execute(f"SELECT {sel} FROM voters ORDER BY id")
    n = 0
    mob = cols.index("mobile")
    for x, y in zip(a, b):
        n += 1
        if x != y and (x[:mob] + (str(x[mob]).strip(),) + x[mob + 1:]) != y:
            raise ValueError(f"compact copy differs at voter {n}")
    if n != total or a.fetchone() is not None or b.fetchone() is not None:
        raise ValueError("compact copy has a different number of voters")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: py -3 compact_db.py ward_format.db compact.db")
    print(compact(sys.argv[1], sys.argv[2], print))
