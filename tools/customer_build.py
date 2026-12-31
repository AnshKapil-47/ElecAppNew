#!/usr/bin/env python
"""Build-side helper for tools/build_customer.ps1 (one APK per customer).

Sub-commands (all print one JSON object on stdout; errors go to stderr, exit 1):

  prepare  --customer CODE [--generate-password]
      Validates customers/CODE/customer_input.json + data.db, applies the password
      rules, encrypts + verifies the database (tools/encrypt_db.py), processes the
      logo, creates the launcher icons, and fills assets/bundled/ with ONLY:
      dataset.enc, customer.json (no password) and the logo.  Writes
      customers/CODE/credentials.txt and raises the build number.
  verify-apk --customer CODE --apk FILE ...
      Opens an APK as a zip and proves the data inside is encrypted and that no
      password / key / plain database leaked into it.
  clear
      Empties assets/bundled/, removes android/customer.properties and restores
      the default launcher icons.

Needs:  py -3 -m pip install sqlcipher3-wheels pillow
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import encrypt_db as E  # noqa: E402
import ward_schema as W  # noqa: E402
import search_keys as SK  # noqa: E402
import compact_db as CD  # noqa: E402
import languages as LG  # noqa: E402

DEFAULT_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_THEME = "#3949AB"
DEFAULT_APP_LABEL = "ElecSarthi"
ENC_NAME = "dataset.enc"
LOGO_MAX_PX = 1024
LOGO_MAX_BYTES = 300 * 1024
PHOTO1_MAX_PX = 1920
PHOTO1_MAX_BYTES = 600 * 1024
# slip design images: shown at 110 px on a 384 px slip, printed at 1-bit; small is plenty
SLIP_LEADER_MAX_PX = 800
SLIP_LEADER_MAX_BYTES = 200 * 1024
SLIP_SYMBOL_MAX_PX = 600
SLIP_SYMBOL_MAX_BYTES = 150 * 1024
SLIP_TEXT_KEYS = {"slip_party": 120, "slip_election": 160, "slip_leader_name": 80,
                  "slip_vote_time": 160, "slip_title": 60, "slip_footer": 160}
# the same texts for the English slip, all optional: an empty one falls back to the text above
SLIP_TEXT_KEYS.update({f"{k}_en": limit for k, limit in list(SLIP_TEXT_KEYS.items())})
SLIP_IMAGE_KEYS = ("slip_leader_photo", "slip_symbol")
CUSTOMER_JSON_KEYS = {"salt", "display_name", "dataset_id", "dataset_version",
                      "dataset_name", "theme_color", "photo1", "photo1_fit", "photo2",
                      "slip_party", "slip_election", "slip_leader_name", "slip_vote_time",
                      "slip_title", "slip_footer", "slip_leader_photo", "slip_symbol",
                      "slip_default_style", "expires_at", "built_at", "language"} | set(SLIP_TEXT_KEYS)
CODE_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{1,39}$")

# launcher icon sizes (px): legacy square icon, adaptive foreground (108 dp)
ICON_SIZES = {"mdpi": (48, 108), "hdpi": (72, 162), "xhdpi": (96, 216),
              "xxhdpi": (144, 324), "xxxhdpi": (192, 432)}


class Paths:
    """All locations in one place so tests can point them at a temp folder."""

    def __init__(self, root: Path = DEFAULT_ROOT):
        self.root = root
        self.customers = root / "customers"
        self.bundled = root / "assets" / "bundled"
        self.res = root / "android" / "app" / "src" / "main" / "res"
        self.properties = root / "android" / "customer.properties"
        self.icon_backup = root / "build" / "icon_backup"
        self.releases = root / "releases"


# ---------------------------------------------------------------------------
# small helpers
# ---------------------------------------------------------------------------
def _pil():
    try:
        from PIL import Image, ImageDraw, ImageOps  # type: ignore
    except ImportError as e:  # pragma: no cover
        raise E.BuildError("The Python package 'pillow' is missing. Install it with:\n"
                           "    py -3 -m pip install pillow") from e
    return Image, ImageDraw, ImageOps


def normalize_color(raw: str | None) -> str:
    """'#ff9933' / 'FF9933' -> '#FF9933'.  Missing -> default.  Invalid -> error."""
    if raw is None or str(raw).strip() == "":
        return DEFAULT_THEME
    s = str(raw).strip()
    if not re.fullmatch(r"#?[0-9A-Fa-f]{6}", s):
        raise E.BuildError(f'theme_color "{raw}" is not a valid hex colour '
                           '(use six hex digits, e.g. "#FF9933")')
    return "#" + s.lstrip("#").upper()


def check_app_label(raw: str | None) -> str:
    label = (raw or "").strip() or DEFAULT_APP_LABEL
    if len(label) > 30:
        raise E.BuildError("app_label is longer than 30 characters")
    if any(ord(c) < 32 for c in label) or any(c in label for c in "<>&\"'\\"):
        raise E.BuildError("app_label must not contain control characters or < > & \" ' \\")
    return label


def properties_escape(text: str) -> str:
    """Java .properties value with every non-ASCII character as \\uXXXX."""
    out = []
    for ch in text:
        o = ord(ch)
        if ch == "\\":
            out.append("\\\\")
        elif 32 <= o < 127:
            out.append(ch)
        elif o <= 0xFFFF:
            out.append("\\u%04x" % o)
        else:
            o -= 0x10000
            out.append("\\u%04x\\u%04x" % (0xD800 + (o >> 10), 0xDC00 + (o & 0x3FF)))
    return "".join(out)


# ---------------------------------------------------------------------------
# logo
# ---------------------------------------------------------------------------
def process_logo(src: Path, folder: Path) -> tuple[bytes, str, dict]:
    """photo2 (login photo / logo): at most 1024 px, under ~300 KB."""
    return process_image(src, folder, "photo2", LOGO_MAX_PX, LOGO_MAX_BYTES)


def process_photo1(src: Path, folder: Path) -> tuple[bytes, str, dict]:
    """photo1 (full-screen splash): at most 1920 px on the long side, under ~600 KB."""
    return process_image(src, folder, "photo1", PHOTO1_MAX_PX, PHOTO1_MAX_BYTES)


def process_slip_leader(src: Path, folder: Path) -> tuple[bytes, str, dict]:
    """Slip leader photo: at most 800 px, under ~200 KB."""
    return process_image(src, folder, "slip leader photo", SLIP_LEADER_MAX_PX, SLIP_LEADER_MAX_BYTES)


def process_slip_symbol(src: Path, folder: Path) -> tuple[bytes, str, dict]:
    """Slip party symbol: at most 600 px, under ~150 KB."""
    return process_image(src, folder, "slip party symbol", SLIP_SYMBOL_MAX_PX, SLIP_SYMBOL_MAX_BYTES)


def apply_slip_layout(db_path: Path) -> None:
    """Give a (copy of a) ward file the current slip layout: app_config.slip_order and the printable
    flags of the slip fields (W.SLIP_ORDER), so files converted earlier print the same slip.
    Only used on a temporary copy; the customer's own data.db is never changed."""
    import sqlite3
    c = sqlite3.connect(db_path)
    try:
        cols = [r[1] for r in c.execute("PRAGMA table_info(app_config)")]
        if "slip_order" not in cols:
            c.execute("ALTER TABLE app_config ADD COLUMN slip_order INTEGER DEFAULT 0")
        c.execute("UPDATE app_config SET slip_order = 0")
        for i, name in enumerate(W.SLIP_ORDER):
            c.execute("UPDATE app_config SET slip_order = ? WHERE column_name = ?", (i + 1, name))
        printable = [f[0] for f in W.FIELDS if f[7]]
        c.execute("UPDATE app_config SET printable = 0")
        for name in printable:
            c.execute("UPDATE app_config SET printable = 1 WHERE column_name = ?", (name,))
        # a Vidhan Sabha file (ac_to_db.py) keeps its own text for the ward column ("AC No")
        is_ac = c.execute("SELECT 1 FROM app_meta WHERE key = 'ac_no' AND value != ''").fetchone()
        for f in W.FIELDS:
            if f[0] in printable and not (is_ac and f[0] == "ward_no"):
                c.execute("UPDATE app_config SET slip_label = ? WHERE column_name = ?", (f[2], f[0]))
        c.commit()
    finally:
        c.close()


def write_rows_id(db_path: Path) -> None:
    """app_meta `rows_id`: a fingerprint of which voter has which row number. The app keeps the
    "Voted" marks by row number and matches them again by voter ID when this text changes; two
    phones can only combine their reports when it is the same."""
    import sqlite3
    c = sqlite3.connect(db_path)
    try:
        h = hashlib.sha256()
        sql = ("SELECT v.id, v.voter_id, p.part_no, v.serial_no FROM v JOIN p ON p.id = v.place "
               "ORDER BY v.id") if CD.is_compact(c) else \
            "SELECT id, voter_id, part_no, serial_no FROM voters ORDER BY id"
        for row in c.execute(sql):
            h.update("|".join("" if x is None else str(x) for x in row).encode("utf-8") + b"\n")
        c.execute("INSERT OR REPLACE INTO app_meta (key, value) VALUES ('rows_id', ?)",
                  (h.hexdigest()[:32],))
        c.commit()
    finally:
        c.close()


def app_language(data: dict, db: Path) -> tuple[str, str]:
    """The mother tongue of the app from customer_input.json (missing = Hindi, as before), and a
    warning when the names in the data are in another language."""
    import sqlite3
    try:
        lang = LG.language_of(data.get("language"))
    except ValueError as e:
        raise E.BuildError(str(e)) from e
    c = sqlite3.connect(f"file:{db.as_posix()}?mode=ro", uri=True)
    try:
        return lang, LG.mismatch_text(lang, LG.detect_language(c))
    finally:
        c.close()


def slip_texts(data: dict) -> dict:
    """The slip design texts from customer_input.json: trimmed, length-checked, empty ones left out."""
    out = {}
    for key, limit in SLIP_TEXT_KEYS.items():
        raw = data.get(key)
        if raw is None:
            continue
        text = " ".join(str(raw).replace("\r", "\n").split("\n")).strip() if not key.startswith("slip_vote_time") \
            else "\n".join(line.strip() for line in str(raw).replace("\r", "").split("\n") if line.strip())
        if len(text) > limit:
            raise E.BuildError(f"{key} is too long ({len(text)} characters, max {limit})")
        if text:
            out[key] = text
    return out


def process_image(src: Path, folder: Path, label: str, max_px: int,
                  max_bytes: int) -> tuple[bytes, str, dict]:
    """Validate + shrink an image. Returns (bytes, extension 'png'|'jpg', info).

    Accepts real PNG or JPEG content (the file extension is not trusted), resizes
    to at most [max_px], strips metadata (EXIF/GPS) by re-encoding, and compresses
    to under [max_bytes]. Broken or other-format files are refused.
    """
    Image, _, ImageOps = _pil()
    try:
        resolved = src.resolve()
        if folder.resolve() not in resolved.parents:
            raise E.BuildError(f"{label} must be a file inside the customer folder")
    except OSError as e:
        raise E.BuildError(f"cannot read {label}: {e}") from e
    if not src.is_file():
        raise E.BuildError(f"{label} file not found: {src.name}")
    data = src.read_bytes()
    original_bytes = len(data)
    try:
        probe = Image.open(io.BytesIO(data))
        fmt = probe.format
        probe.verify()  # detects truncated / corrupt files
        img = Image.open(io.BytesIO(data))
        img.load()
    except Exception as e:
        raise E.BuildError(f"{label} is not a valid image ({src.name}): {e}") from e
    if fmt not in ("PNG", "JPEG"):
        raise E.BuildError(f"{label} must be a PNG or JPG image, but {src.name} is {fmt}")
    original_size = img.size
    img = ImageOps.exif_transpose(img)
    has_alpha = img.mode in ("RGBA", "LA") or (img.mode == "P" and "transparency" in img.info)
    img = img.convert("RGBA" if has_alpha else "RGB")
    if max(img.size) > max_px:
        img.thumbnail((max_px, max_px), Image.LANCZOS)

    def encode(im, ext: str, quality: int = 88) -> bytes:
        buf = io.BytesIO()
        if ext == "png":
            im.save(buf, "PNG", optimize=True)
        else:
            im.save(buf, "JPEG", quality=quality, optimize=True, progressive=True)
        return buf.getvalue()

    ext = "png" if has_alpha else "jpg"
    work = img
    out = b""
    for _ in range(12):
        if ext == "jpg":
            for q in (88, 80, 72, 64, 56, 48):
                out = encode(work, "jpg", q)
                if len(out) <= max_bytes:
                    break
        else:
            out = encode(work, "png")
            if len(out) > max_bytes:  # try a 256-colour palette (keeps alpha)
                q = work.quantize(colors=256, method=Image.FASTOCTREE)
                out = encode(q, "png")
        if len(out) <= max_bytes:
            break
        w, h = work.size
        work = work.resize((max(64, int(w * 0.85)), max(64, int(h * 0.85))), Image.LANCZOS)
    if len(out) > max_bytes:
        raise E.BuildError(f"could not compress {label} under {max_bytes // 1024} KB; use a simpler image")
    final = Image.open(io.BytesIO(out))
    info = {"file": src.name, "original_format": fmt, "original_bytes": original_bytes,
            "original_size": list(original_size), "final_bytes": len(out),
            "final_size": list(final.size), "format": ext.upper()}
    return out, ext, info


def make_icons(logo_bytes: bytes, theme: str, res: Path) -> list[str]:
    """Writes launcher icons built from the logo into the res folder.

    Legacy icon: the logo cropped to a circle. Adaptive icon: the circular logo is
    the foreground (the existing XML insets it 16%) on a theme-coloured background.
    """
    Image, ImageDraw, _ = _pil()
    logo = Image.open(io.BytesIO(logo_bytes)).convert("RGBA")
    side = min(logo.size)
    left, top = (logo.width - side) // 2, (logo.height - side) // 2
    square = logo.crop((left, top, left + side, top + side))
    written = []

    def save(im, p: Path) -> None:
        im.save(p, "WEBP", quality=90, method=6)   # about a tenth of the PNG size

    def circle(px: int):
        big = px * 4
        im = square.resize((big, big), Image.LANCZOS)
        mask = Image.new("L", (big, big), 0)
        ImageDraw.Draw(mask).ellipse((0, 0, big - 1, big - 1), fill=255)
        im.putalpha(Image.composite(im.getchannel("A"), Image.new("L", (big, big), 0), mask))
        return im.resize((px, px), Image.LANCZOS)

    for dens, (legacy, adaptive) in ICON_SIZES.items():
        p = res / f"mipmap-{dens}" / "ic_launcher.webp"
        save(circle(legacy), p)
        written.append(str(p))
        p = res / f"drawable-{dens}" / "ic_launcher_foreground.webp"
        save(circle(adaptive), p)
        written.append(str(p))
    colors = res / "values" / "colors.xml"
    colors.write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
        f'    <color name="ic_launcher_background">{theme}</color>\n</resources>\n',
        encoding="utf-8")
    written.append(str(colors))
    return written


def _icon_files(res: Path) -> list[Path]:
    files = []
    for dens in ICON_SIZES:
        files.append(res / f"mipmap-{dens}" / "ic_launcher.webp")
        files.append(res / f"drawable-{dens}" / "ic_launcher_foreground.webp")
    files.append(res / "values" / "colors.xml")
    return files


def backup_icons(paths: Paths) -> None:
    """Copy the default launcher icons aside (only if no backup exists yet, so a
    crashed earlier build can never overwrite the real defaults with a customer's)."""
    if paths.icon_backup.exists():
        return
    for f in _icon_files(paths.res):
        dest = paths.icon_backup / f.relative_to(paths.res)
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(f, dest)


def restore_icons(paths: Paths) -> bool:
    if not paths.icon_backup.exists():
        return False
    for f in paths.icon_backup.rglob("*"):
        if f.is_file() and f.suffix != ".png":   # .png = a backup of an older version
            dest = paths.res / f.relative_to(paths.icon_backup)
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(f, dest)
    shutil.rmtree(paths.icon_backup, ignore_errors=True)
    return True


# ---------------------------------------------------------------------------
# bundled folder
# ---------------------------------------------------------------------------
def clear_bundled(paths: Paths) -> None:
    paths.bundled.mkdir(parents=True, exist_ok=True)
    for f in paths.bundled.iterdir():
        if f.name == ".gitkeep":
            continue
        if f.is_file():
            f.unlink()
        else:
            shutil.rmtree(f, ignore_errors=True)
    (paths.bundled / ".gitkeep").touch()
    if paths.properties.exists():
        paths.properties.unlink()
    restore_icons(paths)


# ---------------------------------------------------------------------------
# prepare
# ---------------------------------------------------------------------------
def load_input(folder: Path, code: str) -> dict:
    f = folder / "customer_input.json"
    if not f.is_file():
        raise E.BuildError(f"missing {f}")
    try:
        data = json.loads(f.read_text(encoding="utf-8-sig"))
    except json.JSONDecodeError as e:
        raise E.BuildError(f"customer_input.json is not valid JSON: {e}") from e
    if not isinstance(data, dict):
        raise E.BuildError("customer_input.json must be a JSON object")
    if str(data.get("customer_code", "")).strip() != code:
        raise E.BuildError(f'customer_code in customer_input.json must be "{code}"')
    if not CODE_RE.match(code):
        raise E.BuildError("customer code may only use letters, digits, - and _ (2-40 chars)")
    name = str(data.get("display_name", "")).strip()
    if not name or len(name) > 80:
        raise E.BuildError("display_name is required (max 80 characters)")
    data["display_name"] = name
    try:
        data["mobile"] = E.normalize_mobile(str(data.get("mobile", "")))
    except ValueError as e:
        raise E.BuildError(f"mobile: {e}") from e
    return data


def read_credentials(folder: Path) -> dict:
    f = folder / "credentials.txt"
    out: dict = {}
    if f.is_file():
        for line in f.read_text(encoding="utf-8").splitlines():
            if ":" in line:
                k, v = line.split(":", 1)
                out[k.strip().lower()] = v.strip()
    return out


# ---------------------------------------------------------------------------
# validity (the APK stops working after expires_at)
# ---------------------------------------------------------------------------
IST = timezone(timedelta(hours=5, minutes=30))
MAX_VALIDITY_DAYS = 5 * 366


def add_months(d: date, n: int) -> date:
    """Calendar months later; a day that does not exist there becomes the month's last day."""
    m = d.month - 1 + n
    y, m = d.year + m // 12, m % 12 + 1
    last = (date(y + (m == 12), m % 12 + 1, 1) - timedelta(days=1)).day
    return date(y, m, min(d.day, last))


def format_valid_till(d: date) -> str:
    return f"{d.day} {d:%b %Y}"


def resolve_validity(data: dict, now: datetime | None = None) -> dict:
    """expires_at = 23:59:59 IST on the end date (customer.json text, also part of the key) and
    built_at = the build time. The end date comes from `valid_until` (YYYY-MM-DD) or
    `validity_months` (calendar months from today, IST); one of them is required."""
    now = (now or datetime.now(IST)).astimezone(IST).replace(microsecond=0)
    today = now.date()
    raw_until = str(data.get("valid_until") or "").strip()
    months = data.get("validity_months")
    if raw_until:
        try:
            end = date.fromisoformat(raw_until)
        except ValueError:
            raise E.BuildError(f'valid_until "{raw_until}" is not a date (use YYYY-MM-DD)')
    elif months not in (None, ""):
        try:
            n = int(months)
        except (TypeError, ValueError):
            raise E.BuildError("validity_months must be a whole number")
        if not 1 <= n <= 60:
            raise E.BuildError("validity_months must be between 1 and 60")
        end = add_months(today, n)
    else:
        raise E.BuildError("Validity is missing: set valid_until (YYYY-MM-DD) or validity_months "
                           "(1, 2, 3, 6 ...) in customer_input.json")
    if end < today:
        raise E.BuildError(f"The end date {end.isoformat()} is in the past (today is {today.isoformat()})")
    if (end - today).days > MAX_VALIDITY_DAYS:
        raise E.BuildError("The end date is more than 5 years away")
    expires = datetime(end.year, end.month, end.day, 23, 59, 59, tzinfo=IST)
    return {"expires_at": expires.isoformat(), "built_at": now.isoformat(),
            "valid_until": end.isoformat(), "valid_till": format_valid_till(end)}


def write_credentials(folder: Path, data: dict, password: str, ds: dict,
                      validity: dict | None = None) -> None:
    (folder / "credentials.txt").write_text(
        "ElecSarthi customer login (keep private; give to the agent)\n"
        f"Customer code : {data['customer_code']}\n"
        f"Name          : {data['display_name']}\n"
        f"Mobile        : {data['mobile']}\n"
        f"Password      : {password}\n"
        f"Dataset       : {ds['dataset_id']} (version {ds['dataset_version']})\n"
        + (f"Valid till    : {validity['valid_till']} (23:59:59 IST)\n" if validity else "")
        + f"Written       : {datetime.now():%Y-%m-%d %H:%M}\n",
        encoding="utf-8")


VERSION_EPOCH = datetime(2026, 1, 1, tzinfo=timezone.utc)


def next_build_number(folder: Path) -> int:
    """This customer's own build number: v1, v2, v3 ... (customers/<CODE>/.build_number).

    It only names the APK (ElecSarthi_<CODE>_v<n>.apk) and the app's version name (1.0.<n>).
    """
    f = folder / ".build_number"
    try:
        n = int(f.read_text().strip())
    except (OSError, ValueError):
        n = 0
    n += 1
    f.write_text(str(n))
    return n


def version_code(now: datetime | None = None) -> int:
    """Android's internal versionCode: minutes since 2026-01-01 (UTC).

    Always rises with time, on every PC and for every customer, so a phone never refuses an
    update. Flutter adds up to 4000 for the ABI; 2,100,000,000 is Android's limit (4,000 years away
    at one code per minute: the code stays below 6 million for the next ten years).
    """
    now = now or datetime.now(timezone.utc)
    return max(1, int((now - VERSION_EPOCH).total_seconds() // 60))

def prepare(paths: Paths, code: str, generate: bool = False) -> dict:
    folder = paths.customers / code
    if not folder.is_dir():
        raise E.BuildError(f"customer folder not found: {folder}")
    data = load_input(folder, code)
    theme = normalize_color(data.get("theme_color"))
    label = check_app_label(data.get("app_label"))
    ds = E.validate_plain_db(folder / "data.db")
    validity = resolve_validity(data)
    lang, lang_warning = app_language(data, folder / "data.db")

    # ---- password: given > reused from credentials.txt > generated
    creds = read_credentials(folder)
    given = str(data.get("password") or "").strip()
    generated = False
    if given and given.lower() != "generate" and not generate:
        password = given
        E.check_password_strength(password)  # refuse weak passwords
    elif (not generate and creds.get("mobile") == data["mobile"] and creds.get("password")):
        password = creds["password"]  # rebuild/update: same login as before
    else:
        password = E.generate_password()
        generated = True

    # ---- logo first (so a broken logo stops the build before anything is written)
    # photo2 = login photo / logo (old customer folders call it "logo")
    logo_bytes, logo_ext, logo_info = None, None, None
    photo2_src = str(data.get("photo2") or data.get("logo") or "").strip()
    if photo2_src:
        logo_bytes, logo_ext, logo_info = process_logo(folder / photo2_src, folder)
    # photo1 = full-screen splash, optional
    fit = str(data.get("photo1_fit") or "fill").strip().lower()
    if fit not in ("fill", "fit"):
        raise E.BuildError('photo1_fit must be "fill" or "fit"')
    p1_bytes, p1_ext, p1_info = None, None, None
    photo1_src = str(data.get("photo1") or "").strip()
    if photo1_src:
        p1_bytes, p1_ext, p1_info = process_photo1(folder / photo1_src, folder)

    # slip design (print layout): texts + leader photo + party symbol, all optional
    texts = slip_texts(data)
    slip_style = str(data.get("slip_default_style") or "photo").strip().lower()
    if slip_style not in ("photo", "details"):
        raise E.BuildError('slip_default_style must be "photo" or "details"')
    slip_images: dict[str, tuple[bytes, str, dict]] = {}
    for key, fn in (("slip_leader_photo", process_slip_leader), ("slip_symbol", process_slip_symbol)):
        src = str(data.get(key) or "").strip()
        if src:
            slip_images[key] = fn(folder / src, folder)

    # ---- encrypt + verify
    salt = E.generate_salt_hex()
    clear_bundled(paths)
    backup_icons(paths)
    try:
        enc_path = paths.bundled / ENC_NAME
        with tempfile.TemporaryDirectory() as tmp:
            patched = Path(tmp) / "data.db"
            shutil.copyfile(folder / "data.db", patched)
            apply_slip_layout(patched)
            LG.apply_language(patched, lang)
            if CD.is_compact_file(patched):
                pass                           # made by ac_to_db.py: keys are inside already
            elif ds["voters"] > CD.COMPACT_ABOVE:
                # a big file in the ward format: store it in the small, fast format
                small = Path(tmp) / "compact.db"
                try:
                    CD.compact(patched, small)
                except ValueError as e:
                    raise E.BuildError(f"Could not make the compact file: {e}") from e
                patched = small
            else:
                SK.add_search_keys(patched)    # sound-alike name keys (see search_keys.py)
            write_rows_id(patched)
            CD.strip_indexes(patched)          # the phone makes them again at the first login
            info = E.encrypt_and_verify(patched, enc_path, data["mobile"], password, salt,
                                       validity["expires_at"])
        customer_json = {
            "salt": salt, "display_name": data["display_name"],
            "dataset_id": ds["dataset_id"], "dataset_version": ds["dataset_version"],
            "dataset_name": ds["dataset_name"], "theme_color": theme,
            "expires_at": validity["expires_at"], "built_at": validity["built_at"],
            "language": lang,
        }
        if logo_bytes is not None:
            logo_name = f"photo2.{logo_ext}"
            (paths.bundled / logo_name).write_bytes(logo_bytes)
            customer_json["photo2"] = logo_name
        if p1_bytes is not None:
            p1_name = f"photo1.{p1_ext}"
            (paths.bundled / p1_name).write_bytes(p1_bytes)
            customer_json["photo1"] = p1_name
            customer_json["photo1_fit"] = fit
        customer_json.update(texts)
        if slip_style != "photo":   # "photo" is the app's default: nothing to write
            customer_json["slip_default_style"] = slip_style
        slip_files: dict[str, str] = {}
        for key, (img_bytes, img_ext, _info) in slip_images.items():
            name = ("slip_leader" if key == "slip_leader_photo" else "slip_symbol") + f".{img_ext}"
            (paths.bundled / name).write_bytes(img_bytes)
            customer_json[key] = name
            slip_files[key] = name
        (paths.bundled / "customer.json").write_text(
            json.dumps(customer_json, ensure_ascii=False, indent=2), encoding="utf-8")
        paths.properties.write_text(
            f"appLabel={properties_escape(label)}\nthemeColor={theme}\n", encoding="ascii")
        icon_note = "default icon kept (no logo)"
        if logo_bytes is not None:
            make_icons(logo_bytes, theme, paths.res)
            icon_note = "launcher icon generated from the logo"
    except BaseException:
        clear_bundled(paths)
        raise
    write_credentials(folder, data, password, ds, validity)
    build_number = next_build_number(folder)
    return {
        "customer_code": code, "display_name": data["display_name"],
        "mobile": data["mobile"], "app_label": label, "theme_color": theme,
        "language": lang, "language_name": "English + " + LG.LANGUAGES[lang],
        "language_warning": lang_warning,
        "logo": logo_info, "icon": icon_note,
        "photo2_file": f"photo2.{logo_ext}" if logo_bytes is not None else "",
        "photo1": p1_info, "photo1_fit": fit if p1_bytes is not None else "",
        "photo1_file": f"photo1.{p1_ext}" if p1_bytes is not None else "",
        "slip_texts": texts,
        "slip_leader": slip_images["slip_leader_photo"][2] if "slip_leader_photo" in slip_images else None,
        "slip_symbol": slip_images["slip_symbol"][2] if "slip_symbol" in slip_images else None,
        "slip_files": sorted(slip_files.values()),
        "dataset_id": ds["dataset_id"], "dataset_name": ds["dataset_name"],
        "dataset_version": ds["dataset_version"], "voters": ds["voters"],
        "encrypted_bytes": info["encrypted_bytes"], "checks": info["checks"],
        "salt": salt, "build_number": build_number, "version_code": version_code(),
        "expires_at": validity["expires_at"], "built_at": validity["built_at"],
        "valid_until": validity["valid_until"], "valid_till": validity["valid_till"],
        "password_generated": generated,
        "password": password if generated else None,
        "encrypted_sha256": hashlib.sha256(enc_path.read_bytes()).hexdigest(),
    }


# ---------------------------------------------------------------------------
# verify-apk
# ---------------------------------------------------------------------------
def find_apksigner() -> Path | None:
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if not sdk:
        return None
    for name in ("apksigner.bat", "apksigner"):
        hits = sorted(Path(sdk, "build-tools").glob(f"*/{name}"))
        if hits:
            return hits[-1]
    return None


def find_aapt() -> Path | None:
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if not sdk:
        local = DEFAULT_ROOT / "android" / "local.properties"
        if local.is_file():
            m = re.search(r"^sdk\.dir=(.+)$", local.read_text(encoding="utf-8"), re.M)
            if m:
                sdk = m.group(1).replace("\\\\", "\\").replace("\\:", ":")
    if not sdk:
        return None
    for name in ("aapt2.exe", "aapt.exe", "aapt2", "aapt"):
        hits = sorted(Path(sdk, "build-tools").glob(f"*/{name}"))
        if hits:
            return hits[-1]
    return None


def verify_apk(apk: Path, password: str, mobile: str, salt_hex: str, expires_at: str,
               expected_sha256: str, expected_rows: int, expected_logo: str | None,
               expected_photo1: str | None = None,
               expected_slip_files: list[str] | None = None) -> list[str]:
    """Raises BuildError on the first problem. Returns the list of passed checks."""
    passed: list[str] = []
    if not apk.is_file():
        raise E.BuildError(f"APK not found: {apk}")
    key = E.derive_key(mobile, password, salt_hex, expires_at)
    needles = {
        "the password": password.encode("utf-8"),
        "the derived key (hex)": key.hex().encode(),
        "the derived key (HEX)": key.hex().upper().encode(),
        "the derived key (raw bytes)": key,
    }
    with zipfile.ZipFile(apk) as z:
        names = z.namelist()
        enc_name = "assets/flutter_assets/assets/bundled/" + ENC_NAME
        if enc_name not in names:
            raise E.BuildError(f"{ENC_NAME} is not inside the APK")
        enc = z.read(enc_name)
        info = z.getinfo(enc_name)
        # 1. encrypted, not plain
        if enc.startswith(b"SQLite format 3"):
            raise E.BuildError("APK CHECK FAILED: the bundled database is a PLAIN SQLite file")
        if hashlib.sha256(enc).hexdigest() != expected_sha256:
            raise E.BuildError("APK CHECK FAILED: the bundled file is not the verified encrypted copy")
        passed.append("bundled database has no 'SQLite format 3' header and is byte-identical "
                      "to the verified encrypted copy")
        passed.append("bundled database is stored uncompressed"
                      if info.compress_type == zipfile.ZIP_STORED
                      else "WARNING: bundled database is compressed (works, but slower copy)")
        # 2. plain sqlite3 cannot open it, the right key can, a wrong key cannot
        with tempfile.TemporaryDirectory() as tmp:
            f = Path(tmp) / "x.enc"
            f.write_bytes(enc)
            import sqlite3
            try:
                c = sqlite3.connect(f"file:{f.as_posix()}?mode=ro", uri=True)
                try:
                    c.execute("SELECT count(*) FROM sqlite_master").fetchone()
                finally:
                    c.close()
                raise E.BuildError("APK CHECK FAILED: plain sqlite3 opened the bundled database")
            except sqlite3.DatabaseError:
                pass
            c = E._open_encrypted(f, key)
            try:
                rows = c.execute("SELECT COUNT(*) FROM voters").fetchone()[0]
            except Exception as e:
                raise E.BuildError("APK CHECK FAILED: the bundled database does not open with "
                                   f"this customer's credentials: {e}") from e
            finally:
                c.close()
            if rows != expected_rows:
                raise E.BuildError(f"APK CHECK FAILED: {rows} rows inside, expected {expected_rows}")
            bad = bytearray(key)
            bad[0] ^= 1
            c = E._open_encrypted(f, bytes(bad))
            try:
                c.execute("SELECT count(*) FROM sqlite_master").fetchone()
                raise E.BuildError("APK CHECK FAILED: opened with a WRONG key")
            except E.BuildError:
                raise
            except Exception:
                pass
            finally:
                c.close()
        passed.append(f"extracted from the APK: plain sqlite3 cannot open it; the customer's "
                      f"credentials open it ({rows:,} voters); a wrong key fails")
        # 3. customer.json holds only the allowed public fields
        cj_name = "assets/flutter_assets/assets/bundled/customer.json"
        if cj_name not in names:
            raise E.BuildError("customer.json is not inside the APK")
        cj = json.loads(z.read(cj_name).decode("utf-8"))
        extra = set(cj) - CUSTOMER_JSON_KEYS
        if extra:
            raise E.BuildError(f"APK CHECK FAILED: customer.json has unexpected fields: {sorted(extra)}")
        if cj.get("expires_at") != expires_at or not cj.get("built_at"):
            raise E.BuildError("APK CHECK FAILED: customer.json has a different (or no) expires_at / built_at")
        passed.append(f"customer.json expires_at {expires_at} is the one the key was made with")
        passed.append("customer.json contains only: " + ", ".join(sorted(cj)))
        for what, fname in (("photo2 (login photo)", expected_logo),
                            ("photo1 (splash)", expected_photo1)):
            if fname:
                if "assets/flutter_assets/assets/bundled/" + fname not in names:
                    raise E.BuildError(f"{what} is missing from the APK")
                passed.append(f"{what} {fname} is inside the APK")
        for key in ("photo1", "photo2"):
            if key in cj and cj[key] not in (expected_photo1, expected_logo):
                raise E.BuildError(f"APK CHECK FAILED: customer.json {key} does not match the build")
        slip_expected = sorted(expected_slip_files or [])
        for fname in slip_expected:
            if "assets/flutter_assets/assets/bundled/" + fname not in names:
                raise E.BuildError(f"slip design image {fname} is missing from the APK")
            passed.append(f"slip design image {fname} is inside the APK")
        in_json = sorted(cj[k] for k in SLIP_IMAGE_KEYS if k in cj)
        if in_json != slip_expected:
            raise E.BuildError("APK CHECK FAILED: customer.json slip images do not match the build")
        # 4. nothing anywhere in the APK contains a secret or a plain database
        scanned = 0
        for n in names:
            if n.endswith("/"):
                continue
            data = z.read(n)
            scanned += 1
            for what, needle in needles.items():
                if needle and needle in data:
                    raise E.BuildError(f"APK CHECK FAILED: {what} found inside {n}")
            if data.startswith(b"SQLite format 3"):
                raise E.BuildError(f"APK CHECK FAILED: plain SQLite database found: {n}")
            if n.lower().endswith((".db", ".sqlite", ".sqlite3")):
                raise E.BuildError(f"APK CHECK FAILED: database file in the APK: {n}")
        passed.append(f"scanned all {scanned} files in the APK: no password, no derived key, "
                      "no plain SQLite database")
        # 4b. every native library the app needs is there for the APK's ABI(s)
        abis = sorted({n.split("/")[1] for n in names if n.startswith("lib/") and n.count("/") >= 2})
        if not abis:
            raise E.BuildError("APK CHECK FAILED: the APK has no native libraries (lib/<abi>/)")
        for abi in abis:
            for lib in ("libflutter.so", "libapp.so", "libsqlcipher.so"):
                if f"lib/{abi}/{lib}" not in names:
                    raise E.BuildError(f"APK CHECK FAILED: {lib} is missing for {abi}")
        passed.append(f"native libraries present for {', '.join(abis)} (flutter, app, sqlcipher)")
    # 5. permissions
    aapt = find_aapt()
    if aapt:
        out = subprocess.run([str(aapt), "dump", "permissions", str(apk)],
                             capture_output=True, text=True).stdout
        if "android.permission.INTERNET" in out:
            raise E.BuildError("APK CHECK FAILED: the APK requests the INTERNET permission")
        if "android.permission.RECORD_AUDIO" in out:
            raise E.BuildError("APK CHECK FAILED: the APK requests the RECORD_AUDIO permission "
                               "(voice search must use the Google app, not our own microphone access)")
        passed.append("APK does not request the INTERNET or RECORD_AUDIO permission")
    else:
        passed.append("WARNING: aapt not found, INTERNET permission not checked")
    # 6. signed with the release key (not the debug key)
    signer = find_apksigner()
    if signer:
        out = subprocess.run([str(signer), "verify", "-v", "--print-certs", str(apk)],
                             capture_output=True, text=True)
        text = out.stdout + out.stderr
        if out.returncode != 0 or "Verifies" not in text:
            raise E.BuildError("APK CHECK FAILED: the APK signature does not verify")
        if "android debug" in text.lower():
            raise E.BuildError("APK CHECK FAILED: the APK is signed with the DEBUG key")
        passed.append("APK signature verifies and is not the debug key")
    else:
        passed.append("WARNING: apksigner not found, signature not checked")
    return passed


# ---------------------------------------------------------------------------
def _cli() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("prepare")
    p.add_argument("--customer", required=True)
    p.add_argument("--generate-password", action="store_true")
    p = sub.add_parser("verify-apk")
    p.add_argument("--customer", required=True)
    p.add_argument("--apk", required=True)
    p.add_argument("--mobile", required=True)
    p.add_argument("--salt-hex", required=True)
    p.add_argument("--expires-at", required=True)
    p.add_argument("--sha256", required=True)
    p.add_argument("--rows", type=int, required=True)
    p.add_argument("--logo", default="")
    p.add_argument("--photo1", default="")
    p.add_argument("--slip-files", default="", help="comma-separated slip design image file names")
    sub.add_parser("clear")
    args = ap.parse_args()
    paths = Paths()
    try:
        if args.cmd == "prepare":
            print(json.dumps(prepare(paths, args.customer, args.generate_password),
                             ensure_ascii=False))
        elif args.cmd == "clear":
            clear_bundled(paths)
            print(json.dumps({"cleared": True}))
        elif args.cmd == "verify-apk":
            # the password comes from credentials.txt (written by prepare), never argv
            password = read_credentials(paths.customers / args.customer).get("password", "")
            if not password:
                raise E.BuildError("credentials.txt has no password for this customer")
            checks = verify_apk(Path(args.apk), password, args.mobile, args.salt_hex,
                                args.expires_at, args.sha256, args.rows, args.logo or None,
                                args.photo1 or None,
                                [x for x in args.slip_files.split(",") if x])
            print(json.dumps({"checks": checks}, ensure_ascii=False))
    except (E.BuildError, ValueError) as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    for s in (sys.stdout, sys.stderr):
        try:
            s.reconfigure(encoding="utf-8")
        except Exception:
            pass
    sys.exit(_cli())
