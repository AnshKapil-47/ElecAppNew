"""Logic behind the local web builder (no web framework in here, so it is testable).

Everything that matters is REUSED from the command-line tools:
  * tools/encrypt_db.py     - password rules, password generator, mobile rules, DB validation
  * tools/customer_build.py - logo checks, colour/label rules, folders
  * tools/build_customer.ps1 - the real build (encrypt, verify, build, zip check, cleanup)
This module only adds: checking an uploaded .db for the page, writing the customer folder,
running the build script as a child process, and reporting progress without ever exposing
the password.
"""
from __future__ import annotations

import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Callable

TOOLS = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(TOOLS))
import customer_build as C  # noqa: E402
import encrypt_db as E  # noqa: E402
import languages as LG  # noqa: E402

LOGO_MAX_BYTES = 10 * 1024 * 1024   # photo 2
SLIP_IMAGE_MAX_BYTES = 10 * 1024 * 1024   # slip leader photo / party symbol
PHOTO1_MAX_BYTES = 20 * 1024 * 1024
DB_MAX_BYTES = 2 * 1024 * 1024 * 1024
CODE_RE = re.compile(r"^[A-Za-z0-9_]{2,40}$")
LABEL_WARN_LEN = 14   # roughly what a launcher shows before cutting the name
SAMPLE_ROWS = 5

STEPS = [
    ("1-5", "Checking the data, encrypting and verifying it"),
    ("6", "Building the APK (this takes a few minutes)"),
    ("7", "Opening the APK and checking it for leaks"),
    ("8", "Saving the APK"),
    ("9", "Cleaning up"),
]


# ---------------------------------------------------------------------------
# paths
# ---------------------------------------------------------------------------
class Dirs:
    def __init__(self, paths: C.Paths | None = None):
        self.paths = paths or C.Paths()
        self.staging_root = self.paths.customers / ".staging"

    def customer(self, code: str) -> Path:
        return self.paths.customers / code

    def staging(self, sid: str) -> Path:
        if not re.fullmatch(r"[A-Za-z0-9_-]{8,64}", sid or ""):
            raise ValueError("bad session id")
        return self.staging_root / sid


def clean_old_staging(dirs: Dirs, max_age_hours: float = 24) -> None:
    """Throw away abandoned uploads (a closed tab leaves its files behind)."""
    if not dirs.staging_root.exists():
        return
    limit = time.time() - max_age_hours * 3600
    for d in dirs.staging_root.iterdir():
        try:
            if d.stat().st_mtime < limit:
                shutil.rmtree(d, ignore_errors=True)
        except OSError:
            pass


# ---------------------------------------------------------------------------
# system check: is this PC ready to build?  (tools\find_tools.ps1 + Python packages)
# ---------------------------------------------------------------------------
SETUP_FIX = "Run setup_builder.bat (double-click it in the project folder); it installs it for you."
KEYSTORE_FIX = ("Get the official ElecSarthi keystore from the owner, then run setup_builder.bat. "
                "Do NOT create a new keystore, or customers' apps can't be updated.")
_SYSTEM_CACHE: dict = {"at": 0.0, "value": None}


def _find_tools_json(quick: bool = True, timeout: int = 120) -> dict | None:
    """Runs tools\find_tools.ps1 -Json; None when PowerShell is not there or answers nonsense."""
    script = TOOLS / "find_tools.ps1"
    cmd = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(script), "-Json"]
    if quick:
        cmd.append("-Quick")
    try:
        r = subprocess.run(cmd, cwd=str(TOOLS.parent), capture_output=True, timeout=timeout,
                           stdin=subprocess.DEVNULL)
        text = r.stdout.decode("utf-8", errors="replace")
        return json.loads(text[text.index("{"):])
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


def _py_package_ok(name: str) -> bool:
    import importlib.util
    return importlib.util.find_spec(name) is not None


def system_check(tools: dict | None = None, packages: Callable[[str], bool] | None = None) -> dict:
    """The "System check" panel: {"ok": bool, "items": [{id, name, ok, required, detail, fix}]}.

    [tools] is the JSON of find_tools.ps1 (a test passes its own); [packages] says whether a
    Python module can be imported.
    """
    packages = packages or _py_package_ok
    if tools is None:
        tools = _find_tools_json(quick=True)
    items: list[dict] = []

    def add(id_, name, ok, detail, fix, required=True):
        items.append({"id": id_, "name": name, "ok": bool(ok), "required": required,
                      "detail": detail or "", "fix": "" if ok else fix})

    if tools is None:
        for id_, name in (("flutter", "Flutter"), ("sdk", "Android SDK"), ("java", "Java 17"),
                          ("keystore", "Signing key")):
            add(id_, name, False, "could not look (PowerShell did not answer)", SETUP_FIX)
    else:
        f, sdk, j, k = tools.get("flutter", {}), tools.get("sdk", {}), tools.get("java", {}), tools.get("keystore", {})
        add("flutter", "Flutter", f.get("ok"), f.get("path") or f.get("problem"), SETUP_FIX)
        add("sdk", "Android SDK", sdk.get("ok"), sdk.get("path") or sdk.get("problem"), SETUP_FIX)
        jv = f' (Java {j.get("version")})' if j.get("ok") else ""
        add("java", "Java 17", j.get("ok"), (j.get("path") or j.get("problem") or "") + jv, SETUP_FIX)
        add("keystore", "Signing key", k.get("ok"), k.get("path") or k.get("problem"), KEYSTORE_FIX)
    missing = [m for m in ("flask", "PIL", "sqlcipher3") if not packages(m)]
    add("packages", "Python packages", not missing,
        "flask, pillow, sqlcipher3" if not missing else "missing: " + ", ".join(missing), SETUP_FIX)
    add("openpyxl", "Excel converter (openpyxl)", packages("openpyxl"),
        "needed only for tools\\excel_to_db.py", SETUP_FIX, required=False)
    return {"ok": all(i["ok"] for i in items if i["required"]), "items": items}


def cached_system_check(refresh: bool = False, max_age: float = 20.0) -> dict:
    now = time.time()
    if not refresh and _SYSTEM_CACHE["value"] is not None and now - _SYSTEM_CACHE["at"] < max_age:
        return _SYSTEM_CACHE["value"]
    value = system_check()
    _SYSTEM_CACHE.update(at=now, value=value)
    return value


def system_problems_text(check: dict) -> str:
    bad = [i for i in check["items"] if i["required"] and not i["ok"]]
    return "; ".join(f'{i["name"]}: {i["detail"] or "missing"}' for i in bad)


# ---------------------------------------------------------------------------
# build errors in simple words
# ---------------------------------------------------------------------------
_ERROR_RULES = [
    (r"signing key is not set up|key\.properties|Keystore not found|keystore was tampered|"
     r"Keystore password was incorrect|official ElecSarthi keystore",
     "This PC has no usable signing key.", KEYSTORE_FIX),
    (r"Flutter is missing|flutter was not found|Flutter was not found|Unable to find git",
     "Flutter is not installed (or not working) on this PC.", SETUP_FIX),
    (r"Java 17 is missing|JAVA_HOME|Unsupported class file|invalid source release|"
     r"requires Java|Could not determine java version|jlink",
     "Java 17 is not installed (or the wrong Java is used).", SETUP_FIX),
    (r"licen[cs]e|Android SDK is not ready|SDK location not found|ANDROID_HOME|"
     r"Failed to find Build Tools|No installed build tools|Failed to install the following Android SDK|"
     r"platform.*not found|ndk.*(not found|missing)",
     "The Android SDK is incomplete, or its licences are not accepted.", SETUP_FIX),
    (r"Python 3 is missing|Python packages are missing|No module named|ModuleNotFoundError",
     "Python or one of its packages is missing.", SETUP_FIX),
    (r"UnknownHost|Could not GET|Could not resolve|Connection (reset|refused|timed out)|"
     r"Read timed out|SSLHandshake|Could not download|Download failed",
     "Gradle could not download something. The first build on a new PC needs the internet.",
     "Connect to the internet and press Generate again (the first build downloads about 1 GB)."),
    (r"No space left|not enough space|There is not enough space",
     "The disk is full.", "Free about 10 GB on this drive and try again."),
    (r"Customer folder not found|data\.db|not in the ElecSarthi ward format|Missing columns",
     "The customer data is not usable.", "Upload the .db made by tools\\excel_to_db.py or tools\\ac_to_db.py again."),
    (r"flutter build failed|Execution failed for task|BUILD FAILED|Gradle",
     "The Android build failed.", "Open \"Show details\" below and send the last lines to the developer."),
]


def friendly_error(lines: list[str], raw_error: str = "") -> dict:
    """{"message": simple words, "fix": what to do, "raw": the original last error line}."""
    text = "\n".join(lines) + "\n" + raw_error
    for pattern, message, fix in _ERROR_RULES:
        if re.search(pattern, text, re.I):
            return {"message": message, "fix": fix, "raw": raw_error}
    return {"message": raw_error or "The build failed.",
            "fix": "Open \"Show details\" below and send the last lines to the developer.", "raw": raw_error}


# ---------------------------------------------------------------------------
# checking the uploaded .db
# ---------------------------------------------------------------------------
def _truthy(v) -> bool:
    return v in (1, True, "1", 1.0)


def inspect_db(path: Path) -> dict:
    """What the page shows after a .db upload (a ward file from tools/excel_to_db.py).

    {"valid": False, "error": "..."}  or  {"valid": True, dataset..., ward_no, voters, parts,
    "columns": [...], "rows": [[...], ...], "warnings": [...], slip_* prefills}
    """
    try:
        info = E.validate_plain_db(path)  # the same check the real build runs (incl. the schema)
    except E.BuildError as e:
        return {"valid": False, "error": friendly_db_error(str(e))}
    out: dict = {"valid": True, "warnings": [], **info}
    c = sqlite3.connect(f"file:{path.as_posix()}?mode=ro", uri=True)
    try:
        meta = dict(c.execute("SELECT key, value FROM app_meta").fetchall())
        out["election_type"] = meta.get("election_type", "")
        out["slip_header"] = meta.get("slip_header", "") or ""
        out["slip_footer"] = meta.get("slip_footer", "") or ""
        out["whatsapp_greeting"] = meta.get("whatsapp_greeting", "") or ""
        out["ward_no"] = (meta.get("ward_no") or "").strip()
        out["ac_no"] = (meta.get("ac_no") or "").strip()          # Vidhan Sabha (ac_to_db.py)
        out["ac_name"] = (meta.get("ac_name") or "").strip()
        # prefill for the "Slip design" section from app_meta: the slip header is the election
        # name line (party line stays for the person to fill in), the dataset name is the
        # constituency / election line. Both can be changed on the page.
        out["slip_party"] = out["slip_header"]
        name = (meta.get("dataset_name") or "").strip()
        # a ward file's dataset name is usually the same text as the slip header: do not
        # print it twice
        out["slip_election"] = "" if name == out["slip_header"].strip() else name
        # the mother tongue of the names ("hi", "pa", "" = cannot tell): preselects the app language
        out["language"] = LG.detect_language(c)
        out["slip_samples"] = slip_sample_fields(c, bool(out["ac_no"]))
        # a compact (AC) file keeps these in small tables; counting through its `voters` view is slow
        compact = str(meta.get("format") or "").startswith("compact-")
        places, families, family = ("p", "v", "family") if compact else ("voters", "voters", "family_id")
        out["parts"] = c.execute(f"SELECT COUNT(DISTINCT part_no) FROM {places}").fetchone()[0]
        out["booths"] = c.execute(f"SELECT COUNT(DISTINCT ps_no) FROM {places}").fetchone()[0]
        out["families"] = c.execute(f"SELECT COUNT(DISTINCT {family}) FROM {families}").fetchone()[0]
        declared = _num(meta.get("voter_count"))
        if declared < 1e9 and int(declared) != info["voters"]:
            out["warnings"].append(
                f'app_meta says voter_count {int(declared)} but the file has {info["voters"]} voters.')
        if not out["ward_no"] and not out["ac_no"]:
            out["warnings"].append("app_meta has no ward_no; the app bar will not show the ward.")
        if not meta.get("dataset_name"):
            out["warnings"].append("app_meta has no dataset_name; the dataset id is used instead.")
        # the first voters, as the app's list shows them
        out["columns"] = [{"pa": "Name (ਪੰਜਾਬੀ)"}.get(out["language"], "Name (हिंदी)"), "Name (English)", "Relation", "Age", "House No",
                          "Part / Serial"]
        rows = c.execute(
            "SELECT name_hi, name_en, relation_type, relation_type_en, relative_name_hi, "
            "relative_name_en, age, house_no, part_no, serial_no FROM voters "
            f"ORDER BY id LIMIT {SAMPLE_ROWS}").fetchall()
        out["rows"] = [_preview_row(r) for r in rows]
    except sqlite3.DatabaseError as e:
        return {"valid": False, "error": f"The database could not be read: {e}"}
    finally:
        c.close()
    return out


def _preview_row(r) -> list[str]:
    name_hi, name_en, rel_hi, rel_en, who_hi, who_en, age, house, part, serial = [
        "" if v is None else str(v).strip() for v in r]
    relation = " / ".join(x for x in (rel_hi, rel_en) if x)
    who = " ".join(x for x in (who_hi, f"({who_en})" if who_en else "") if x)
    rel_text = " : ".join(x for x in (relation, who) if x)
    return [name_hi, name_en, rel_text, age, house, f"{part} / {serial}"]


DEFAULT_SLIP_ORDER = ["serial_no", "ward_no", "voter_id", "name_hi", "name_en", "relative_name_hi",
                      "relative_name_en", "house_no", "age", "gender_en", "ps_no", "polling_station"]


# one detail, two columns: (mother tongue, English). Same table: slipPairs in column_config.dart
SLIP_PAIRS = [("name_hi", "name_en"), ("relative_name_hi", "relative_name_en"),
              ("relation_type", "relation_type_en"), ("gender", "gender_en"),
              ("polling_station", "polling_station_en")]


def slip_fields(cfg: list[dict], real: list[str], voter: dict, lang: str = "hi",
                is_ac: bool = False) -> list[dict]:
    """The voter details of one slip in one language ("hi", "pa" or "en"), exactly as the app builds
    them (SlipData.of): the printable columns in `slip_order` (old files without it: the fixed
    default order), empty values left out. A detail with two columns (name, relative, gender,
    booth) is printed once, in the slip's language, or in the other one when that is empty."""
    has_order = any("slip_order" in r for r in cfg)
    printable = [r for r in cfg if r.get("column_name") in real and _truthy(r.get("printable"))]
    names = {r["column_name"] for r in printable}

    def key(r):
        c = r["column_name"]
        so = _num(r.get("slip_order")) if has_order else 1e9
        if so >= 1e9 or so <= 0:
            so = (DEFAULT_SLIP_ORDER.index(c) + 1) if c in DEFAULT_SLIP_ORDER and not has_order else 1e9
        return (so, _num(r.get("sort_order")), real.index(c))

    printable.sort(key=key)

    def text(c):
        v = voter.get(c)
        return "" if v is None else str(v).strip()

    out, done = [], set()
    for r in printable:
        c = r["column_name"]
        pair = next((p for p in SLIP_PAIRS if c in p), (c, c))
        if pair in done:
            continue
        done.add(pair)
        if pair[0] == "relation_type" and names & {"relative_name_hi", "relative_name_en"}:
            continue                       # only the name on the slip, no relation word
        mother, english = text(pair[0]), text(pair[1])
        if lang != "en" and pair[0] in ("gender", "relation_type"):   # the build does this
            words, find = ((LG.GENDER, LG.gender_en) if pair[0] == "gender"
                           else (LG.RELATION, LG.relation_en))
            known = find(mother) or find(english)
            mother = words[known][lang] if known else mother
        value = (english or mother) if lang == "en" else (mother or english)
        if not value and pair[0] == "name_hi":
            value = LG.NO_NAME[lang]       # same rule as SlipData
        if not value:
            continue
        label = str(r.get("slip_label") or "").strip() or str(r.get("label") or "").strip() or c
        if lang != "en" and c in LG.SLIP_LABELS:
            label = (LG.AC_WARD_LABEL if is_ac and c == "ward_no" else LG.SLIP_LABELS[c])[lang]
        out.append({"label": label, "value": value})
    return out


def slip_sample_fields(c: sqlite3.Connection, is_ac: bool = False) -> dict[str, list[dict]]:
    """The first voter's slip details in every slip language (see slip_fields)."""
    try:
        cur = c.execute("SELECT * FROM app_config")
        names = [d[0] for d in cur.description]
        cfg = [dict(zip(names, r)) for r in cur.fetchall()]
        real = [r[1] for r in c.execute("PRAGMA table_info(voters)")]
        cur = c.execute("SELECT * FROM voters ORDER BY id LIMIT 1")
        row = cur.fetchone()
        if row is None:
            return {}
        voter = dict(zip([d[0] for d in cur.description], row))
        return {lang: slip_fields(cfg, real, voter, lang, is_ac) for lang in ("hi", "pa", "en")}
    except sqlite3.DatabaseError:
        return {}


def _num(v) -> float:
    try:
        return float(v)
    except (TypeError, ValueError):
        return 1e9


def friendly_db_error(msg: str) -> str:
    if "not a plain SQLite file" in msg or "not a valid SQLite" in msg:
        return ("This is not a plain SQLite database. It may be an Excel or CSV file, "
                "or it may already be encrypted. Upload the plain .db file; the builder encrypts it.")
    if "missing table" in msg:
        return msg.replace(".db is", " is") + " The database needs the tables voters, app_config and app_meta."
    return msg  # "...not in the ElecSarthi ward format ... Missing columns in "voters": ..." as it is


def apply_slip_texts(path: Path, header: str | None, footer: str | None) -> list[str]:
    """Write slip_header / slip_footer into app_meta of the (staged copy of the) database.
    Only touches a value that differs from what is already there."""
    changed = []
    c = sqlite3.connect(path)
    try:
        cur = dict(c.execute("SELECT key, value FROM app_meta").fetchall())
        for key, val in (("slip_header", header), ("slip_footer", footer)):
            if val is not None and (cur.get(key) or "") != val:
                c.execute("INSERT OR REPLACE INTO app_meta(key, value) VALUES (?, ?)", (key, val))
                changed.append(key)
        c.commit()
    finally:
        c.close()
    return changed


# ---------------------------------------------------------------------------
# form checks (the server is the authority; the page only mirrors the messages)
# ---------------------------------------------------------------------------
def validate_form(f: dict) -> dict:
    """Returns {"errors": {field: message}, "warnings": {field: message}, "mobile": "10 digits"}"""
    errors: dict[str, str] = {}
    warnings: dict[str, str] = {}
    out: dict = {"errors": errors, "warnings": warnings}
    code = str(f.get("code", "")).strip()
    if not CODE_RE.match(code):
        errors["code"] = "Use 2-40 letters, numbers or _ (no spaces)."
    name = str(f.get("display_name", "")).strip()
    if not name:
        errors["display_name"] = "Enter the candidate / customer name."
    elif len(name) > 80:
        errors["display_name"] = "Too long (max 80 characters)."
    label = str(f.get("app_label", "")).strip()
    try:
        C.check_app_label(label or None)
        if len(label) > LABEL_WARN_LEN:
            warnings["app_label"] = (f"{len(label)} characters: phones usually cut the name under "
                                     f"the icon after about {LABEL_WARN_LEN}.")
    except E.BuildError as e:
        errors["app_label"] = str(e)
    try:
        out["mobile"] = E.normalize_mobile(str(f.get("mobile", "")))
    except ValueError:
        errors["mobile"] = "Enter a 10-digit mobile number (+91 and spaces are fine)."
    pw = f.get("password")
    if pw is not None and not f.get("keep_password"):
        try:
            E.check_password_strength(str(pw))
        except E.BuildError as e:
            errors["password"] = str(e).replace("Password too weak: ", "")
    for key, limit in C.SLIP_TEXT_KEYS.items():
        text = str(f.get(key) or "")
        if len(text.strip()) > limit:
            errors[key] = f"Too long ({len(text.strip())} characters, max {limit})."
    # validity (required): 1 / 2 / 3 / 6 months from today, or a custom end date
    choice = str(f.get("validity") or "").strip()
    try:
        if choice in ("1", "2", "3", "6"):
            val = C.resolve_validity({"validity_months": int(choice)})
        elif choice == "custom":
            if not str(f.get("valid_until") or "").strip():
                raise E.BuildError("Pick the end date.")
            val = C.resolve_validity({"valid_until": f.get("valid_until")})
        else:
            raise E.BuildError("Choose how long the app is valid (1, 2, 3, 6 months or an end date).")
        out["valid_until"] = val["valid_until"]
        out["valid_till"] = val["valid_till"]
    except E.BuildError as e:
        errors["validity"] = str(e)
    try:
        out["language"] = LG.language_of(f.get("language"))   # missing = Hindi
    except ValueError:
        errors["language"] = "Choose Hindi or Punjabi."
    if str(f.get("photo1_fit") or "fill") not in ("fill", "fit"):
        errors["photo1_fit"] = "Choose Fill or Fit."
    if str(f.get("slip_default_style") or "photo") not in ("photo", "details"):
        errors["slip_default_style"] = "Choose With photo or Details only."
    try:
        out["theme_color"] = C.normalize_color(f.get("theme_color"))
    except E.BuildError as e:
        errors["theme_color"] = str(e)
    return out


# ---------------------------------------------------------------------------
# build runner
# ---------------------------------------------------------------------------
def redact(text: str, secrets: list[str]) -> str:
    """Remove the password (and anything shaped like a 256-bit key) from a log line."""
    for s in secrets:
        if s:
            text = text.replace(s, "********")
    return re.sub(r"\b[0-9a-fA-F]{64}\b", "********", text)


Runner = Callable[[str, Callable[[str], None]], int]


def run_powershell(code: str, on_line: Callable[[str], None]) -> int:
    """Runs tools\\build_customer.ps1 for [code]; calls on_line() for every output line."""
    script = TOOLS / "build_customer.ps1"
    env = dict(os.environ, PYTHONUTF8="1")
    proc = subprocess.Popen(
        ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(script),
         "-Customer", code, "-HidePassword"],
        cwd=str(TOOLS.parent), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env,
        stdin=subprocess.DEVNULL)
    assert proc.stdout is not None
    for raw in proc.stdout:
        on_line(raw.decode("utf-8", errors="replace").rstrip("\r\n"))
    return proc.wait()


class BuildState:
    """One build at a time; progress is polled by the page."""

    def __init__(self):
        self.lock = threading.Lock()
        self.reset()

    def reset(self):
        self.state = "idle"          # idle | running | done | error
        self.code = ""
        self.step = 0                # 1..len(STEPS)
        self.detail = ""
        self.error = ""
        self.fix = ""
        self.tail: list[str] = []
        self.result: dict | None = None

    def snapshot(self) -> dict:
        label = STEPS[self.step - 1][1] if 1 <= self.step <= len(STEPS) else ""
        return {"state": self.state, "code": self.code, "step": self.step,
                "steps_total": len(STEPS), "label": label, "detail": self.detail,
                "error": self.error, "fix": self.fix, "log": list(self.tail[-25:])}


def read_credentials_password(folder: Path, mobile: str | None = None) -> str | None:
    cred = C.read_credentials(folder)
    if not cred.get("password"):
        return None
    if mobile is not None and cred.get("mobile") != mobile:
        return None
    return cred["password"]


LOGIN_LOSS = "Workers will lose all Voted marks and added mobile numbers on their phones."


class LoginChangeError(E.BuildError):
    """The login or the dataset of an existing customer would change and nobody confirmed it."""

    def __init__(self, message: str, changes: dict):
        super().__init__(message)
        self.changes = changes


def file_dataset_id(path: Path) -> str:
    """The dataset_id in a plain .db file, "" when it cannot be read. Quick, also for a big file."""
    if not path.is_file():
        return ""
    try:
        c = sqlite3.connect(f"file:{path.as_posix()}?mode=ro", uri=True)
        try:
            row = c.execute("SELECT value FROM app_meta WHERE key = 'dataset_id'").fetchone()
        finally:
            c.close()
    except sqlite3.Error:
        return ""
    return str(row[0] or "").strip() if row else ""


def current_dataset_id(dirs: Dirs, code: str) -> str:
    """The dataset the customer's phones have: that of the last finished build. A failed build
    leaves its new data.db in the customer folder, so that file is only the second choice."""
    try:
        last = json.loads((dirs.paths.releases / code / "last_build.json").read_text(encoding="utf-8-sig"))
        found = str(last.get("dataset_id") or "").strip()
    except (OSError, ValueError, AttributeError):
        found = ""
    return found or file_dataset_id(dirs.customer(code) / "data.db")


def last_version(dirs: Dirs, code: str) -> int:
    """The highest version this customer has had: .build_number or an APK in releases/<CODE>, 0 = none."""
    try:
        n = int((dirs.customer(code) / ".build_number").read_text().strip())
    except (OSError, ValueError):
        n = 0
    name = re.compile(rf"ElecSarthi_{re.escape(code)}_v(\d+)(_32bit)?\.apk", re.I)
    found = [name.fullmatch(f.name) for f in (dirs.paths.releases / code).glob("*.apk")]
    return max([n, *(int(m.group(1)) for m in found if m)])


def existing_login(dirs: Dirs, form: dict, dataset_id: str = "") -> dict:
    """What a build of this form does to a customer that is already there: `exists`,
    `can_keep_password` (saved password for exactly this mobile number), `login_change` and
    `dataset_change` ([dataset_id] of the uploaded file is not the customer's current one: the
    phones erase the marks and numbers of another dataset; a new version keeps the same id).

    The phones keep the "Voted" marks and added numbers in a file locked with mobile number +
    password: with another login it cannot be opened and is erased. A customer without a saved
    login counts as changed, because nothing shows that the login stays the same.
    """
    out = {"exists": False, "can_keep_password": False, "login_change": False,
           "dataset_change": False, "current_dataset_id": ""}
    code = str(form.get("code", "")).strip()
    if not CODE_RE.match(code) or not dirs.customer(code).exists():
        return out
    out["exists"] = True
    out["current_dataset_id"] = current_dataset_id(dirs, code)
    out["dataset_change"] = bool(dataset_id) and dataset_id != out["current_dataset_id"]
    try:
        mobile = E.normalize_mobile(str(form.get("mobile", "")))
    except ValueError:
        return out      # not typed completely yet: validate_form refuses it anyway
    saved = read_credentials_password(dirs.customer(code), mobile)
    out["can_keep_password"] = bool(saved)
    typed = str(form.get("password") or "").strip()
    out["login_change"] = not saved or (not form.get("keep_password") and typed != saved)
    return out


def prepare_customer_folder(dirs: Dirs, form: dict, staging_id: str, overwrite: bool) -> dict:
    """Moves the staged uploads into customers\\<CODE>\\ and writes customer_input.json.

    Raises BuildError for anything the user must fix. Returns {"password": ..., "folder": ...}.
    """
    v = validate_form(form)
    if v["errors"]:
        raise E.BuildError("; ".join(f"{k}: {m}" for k, m in v["errors"].items()))
    code = form["code"].strip()
    mobile = v["mobile"]
    folder = dirs.customer(code)
    stage = dirs.staging(staging_id)
    staged_db = stage / "data.db"
    if not staged_db.is_file():
        raise E.BuildError("Upload the customer's .db file first.")
    changes = existing_login(dirs, form, file_dataset_id(staged_db))
    if any(changes[k] and form.get("confirm_" + k) is not True for k in ("login_change", "dataset_change")):
        raise LoginChangeError(LOGIN_LOSS + " Keep the existing password, mobile number and dataset, "
                               "or tick the box under the warning to confirm.", changes)
    if folder.exists() and not overwrite:
        raise FileExistsError(code)

    # the password: kept from the existing customer, typed by the user, or generated
    password: str | None
    if form.get("keep_password"):
        password = read_credentials_password(folder, mobile) if folder.exists() else None
        if not password:
            raise E.BuildError("There is no saved password for this customer and mobile number to keep.")
    else:
        password = str(form.get("password") or "").strip()
        if not password:
            raise E.BuildError("Enter a password or press Generate.")
        E.check_password_strength(password)

    info = inspect_db(staged_db)
    if not info.get("valid"):
        raise E.BuildError(info.get("error", "The database is not valid."))
    if not any(stage.glob("photo2.*")):
        raise E.BuildError("Choose Photo 2 (the login photo): it is required.")

    # The saved login stays until the build writes the new one: if the build fails, the next try
    # must still know which login the phones have.
    old_login = folder / "credentials.txt"
    old_login = old_login.read_bytes() if old_login.is_file() else None
    # The version goes on (v1, v2, v3 ...), so no older APK is overwritten.
    version = last_version(dirs, code)
    if folder.exists():
        shutil.rmtree(folder)
    folder.mkdir(parents=True)
    if old_login is not None:
        (folder / "credentials.txt").write_bytes(old_login)
    if version:
        (folder / ".build_number").write_text(str(version))
    shutil.move(str(staged_db), str(folder / "data.db"))
    apply_slip_texts(folder / "data.db", form.get("slip_header"), form.get("slip_footer"))
    names: dict[str, str] = {}
    for kind in ("photo1", "photo2"):
        for cand in sorted(stage.glob(kind + ".*")):
            if cand.suffix.lower() in (".png", ".jpg"):
                shutil.move(str(cand), str(folder / cand.name))
                names[kind] = cand.name
    data = {
        "customer_code": code,
        "display_name": str(form["display_name"]).strip(),
        "mobile": mobile,
        "password": password,
        "app_label": str(form.get("app_label") or "").strip(),
        "theme_color": v["theme_color"],
        "language": v["language"],
    }
    for kind, key in (("slip_leader", "slip_leader_photo"), ("slip_symbol", "slip_symbol")):
        for cand in sorted(stage.glob(kind + ".*")):
            if cand.suffix.lower() in (".png", ".jpg"):
                shutil.move(str(cand), str(folder / cand.name))
                data[key] = cand.name
    for key in C.SLIP_TEXT_KEYS:
        text = str(form.get(key) or "")
        if text.strip():
            data[key] = text if key.startswith("slip_vote_time") else text.strip()
    if str(form.get("slip_default_style") or "photo") == "details":
        data["slip_default_style"] = "details"
    data["valid_until"] = v["valid_until"]   # the end date the page showed (23:59:59 IST)
    data["photo2"] = names["photo2"]
    if "photo1" in names:
        data["photo1"] = names["photo1"]
        data["photo1_fit"] = str(form.get("photo1_fit") or "fill")
    (folder / "customer_input.json").write_text(
        json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    shutil.rmtree(stage, ignore_errors=True)
    return {"password": password, "folder": folder, "mobile": mobile}


def parse_step(line: str) -> int | None:
    m = re.match(r"^\[(1-5|[6-9])\]", line)
    if not m:
        return None
    for i, (tag, _) in enumerate(STEPS, start=1):
        if tag == m.group(1):
            return i
    return None


def read_result(dirs: Dirs, code: str) -> dict | None:
    """Result of the last successful build, plus the login (read from credentials.txt)."""
    f = dirs.paths.releases / code / "last_build.json"
    if not f.is_file():
        return None
    data = json.loads(f.read_text(encoding="utf-8-sig"))
    apk = Path(data["apk_path"])
    if not apk.is_file():
        return None
    data["apk_size_mb"] = round(apk.stat().st_size / (1024 * 1024), 1)
    apk32 = Path(data["apk32_path"]) if data.get("apk32_path") else None
    if apk32 and apk32.is_file():
        data["apk32_size_mb"] = round(apk32.stat().st_size / (1024 * 1024), 1)
    else:
        data.pop("apk32_path", None)
        data.pop("apk32_name", None)
    data["password"] = read_credentials_password(dirs.customer(code)) or ""
    return data


def run_build(dirs: Dirs, state: BuildState, code: str, secrets: list[str],
              runner: Runner = run_powershell) -> None:
    """Blocking: runs the build and updates [state]. Call from a thread."""
    state.state = "running"
    state.step = 1
    state.detail = ""
    state.error = ""
    state.fix = ""
    state.tail = []
    state.result = None

    def on_line(raw: str) -> None:
        line = redact(raw, secrets)
        if not line.strip():
            return
        s = parse_step(line)
        if s:
            state.step = max(state.step, s)
        # keep the page's log short and free of the summary block
        state.detail = line.strip()[:200]
        state.tail.append(line.strip()[:300])
        del state.tail[:-60]

    try:
        code_rc = runner(code, on_line)
        if code_rc != 0:
            errors = [t for t in state.tail if re.search(r"error|failed|refus|missing|CHECK", t, re.I)]
            raw = (errors[-1] if errors else "The build failed.")
            friendly = friendly_error(state.tail, raw)
            state.error = friendly["message"]
            state.fix = friendly["fix"]
            state.state = "error"
        else:
            res = read_result(dirs, code)
            if not res:
                state.error = "The build finished but no APK was found."
                state.state = "error"
            else:
                state.step = len(STEPS)
                state.result = res
                state.state = "done"
    except Exception as e:  # noqa: BLE001 - shown to the user, never silent
        state.error = redact(f"{type(e).__name__}: {e}", secrets)
        state.state = "error"
    finally:
        # The build script cleans up itself; do it again in case it was killed.
        try:
            C.clear_bundled(dirs.paths)
        except Exception:  # noqa: BLE001
            pass
        secrets.clear()
