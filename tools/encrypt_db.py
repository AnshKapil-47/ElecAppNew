#!/usr/bin/env python
"""Build-side crypto for ElecSarthi: key derivation + SQLCipher encryption + checks.

Everything here MUST stay identical to the Flutter app (lib/services/key_derivation.dart):

  mobile normalisation : see normalize_mobile()
  key material         : UTF-8 of  "<10-digit mobile>:<password>"   (password used exactly as typed)
  salt                 : 16 random bytes, stored as 32 hex chars in customer.json
  KDF                  : PBKDF2-HMAC-SHA256 over "<mobile>:<password>:<expires_at>", 200,000 iterations, 32-byte output
  database key         : the raw 32-byte key, given to SQLCipher as  x'<64 hex>'
                         (raw key => SQLCipher does NOT run its own KDF on top)
  SQLCipher            : version 4 defaults (AES-256-CBC, HMAC-SHA512, 4096-byte pages).
                         No cipher_* pragma is changed on either side.

Requires:  pip install sqlcipher3-wheels
Never prints or stores the password or the key outside the values the caller asks for.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import secrets
import sqlite3
import string
import sys
from pathlib import Path

PBKDF2_ITERATIONS = 200_000
KEY_BYTES = 32
SALT_BYTES = 16
MIN_PASSWORD_LENGTH = 10
SQLITE_HEADER = b"SQLite format 3\x00"
REQUIRED_TABLES = ("voters", "app_config", "app_meta")
sys.path.insert(0, str(Path(__file__).resolve().parent))
import ward_schema as W  # noqa: E402  (the final ward data format)


class BuildError(Exception):
    """Anything that must stop the build. The message is shown to the user."""


# --------------------------------------------------------------------------
# Mobile number + password rules
# --------------------------------------------------------------------------
def normalize_mobile(raw: str) -> str:
    """Return exactly 10 digits, or raise ValueError.

    1. Remove spaces, dashes, dots and brackets.
    2. A leading "+91" is removed. Any other "+" is rejected.
    3. Only digits may remain.
    4. 12 digits starting "91" -> drop the "91";  11 digits starting "0" -> drop the "0".
    5. The result must be exactly 10 digits.
    """
    s = re.sub(r"[\s\-.()]", "", raw or "")
    if s.startswith("+91"):
        s = s[3:]
    if not s.isdigit() or not s.isascii():
        raise ValueError("mobile number must contain only digits")
    if len(s) == 12 and s.startswith("91"):
        s = s[2:]
    elif len(s) == 11 and s.startswith("0"):
        s = s[1:]
    if len(s) != 10:
        raise ValueError("mobile number must be exactly 10 digits")
    return s


def check_password_strength(password: str) -> None:
    if len(password) < MIN_PASSWORD_LENGTH:
        raise BuildError(f"Password too weak: minimum {MIN_PASSWORD_LENGTH} characters.")
    if not any(c.isalpha() for c in password) or not any(c.isdigit() for c in password):
        raise BuildError("Password too weak: it must contain both letters and numbers.")


def generate_password(length: int = 16) -> str:
    """Random password with letters + digits only (easy to read out / type on a phone)."""
    alphabet = "".join(c for c in string.ascii_letters + string.digits if c not in "0OIl1o")
    while True:
        pw = "".join(secrets.choice(alphabet) for _ in range(length))
        if any(c.isalpha() for c in pw) and any(c.isdigit() for c in pw):
            return pw


def generate_salt_hex() -> str:
    return secrets.token_bytes(SALT_BYTES).hex()


# --------------------------------------------------------------------------
# Key derivation
# --------------------------------------------------------------------------
def derive_key(mobile: str, password: str, salt_hex: str, expires_at: str,
               iterations: int = PBKDF2_ITERATIONS) -> bytes:
    """PBKDF2 over "<mobile>:<password>:<expires_at>" (expires_at = the exact text of customer.json,
    e.g. 2026-12-31T23:59:59+05:30). Editing the date in the APK therefore makes the data
    undecryptable. Must equal deriveDatabaseKey() in lib/services/key_derivation.dart."""
    if not str(expires_at).strip():
        raise BuildError("expires_at is required for the key")
    salt = bytes.fromhex(salt_hex)
    if len(salt) != SALT_BYTES:
        raise BuildError("salt must be 16 bytes (32 hex characters)")
    material = f"{normalize_mobile(mobile)}:{password}:{expires_at}".encode("utf-8")
    return hashlib.pbkdf2_hmac("sha256", material, salt, iterations, KEY_BYTES)


def key_pragma_value(key: bytes) -> str:
    """The text given to PRAGMA key: a raw hex key in SQLCipher's x'..' form."""
    return "x'" + key.hex() + "'"


# --------------------------------------------------------------------------
# SQLCipher access
# --------------------------------------------------------------------------
def _sqlcipher():
    try:
        from sqlcipher3 import dbapi2 as sqlcipher  # type: ignore
    except ImportError as e:  # pragma: no cover
        raise BuildError(
            "The Python package 'sqlcipher3-wheels' is missing. Install it with:\n"
            "    py -3 -m pip install sqlcipher3-wheels"
        ) from e
    return sqlcipher


def cipher_version() -> str:
    c = _sqlcipher().connect(":memory:")
    try:
        c.execute(f"PRAGMA key = \"{key_pragma_value(bytes(KEY_BYTES))}\"")
        return c.execute("PRAGMA cipher_version").fetchone()[0]
    finally:
        c.close()


def ward_format_problems(c: sqlite3.Connection) -> str:
    """'' when the open database follows the final ward format (tools/ward_schema.py),
    else a message that lists the missing columns."""
    have = [r[1] for r in c.execute("PRAGMA table_info(voters)")]
    missing = [col for col in W.REQUIRED_VOTER_COLUMNS if col not in have]
    if missing:
        return ("This file is not in the ElecSarthi ward format (made by tools/excel_to_db.py). "
                'Missing columns in "voters": ' + ", ".join(missing) + ".")
    cfg = [r[1] for r in c.execute("PRAGMA table_info(app_config)")]
    missing = [col for col in W.REQUIRED_CONFIG_COLUMNS if col not in cfg]
    if missing:
        return ("This file is not in the ElecSarthi ward format (made by tools/excel_to_db.py). "
                'Missing columns in "app_config": ' + ", ".join(missing) + ".")
    return ""


def validate_plain_db(path: Path) -> dict:
    """Check data.db is plain SQLite with the 3 tables and a dataset_id.

    Returns {dataset_id, dataset_name, dataset_version, voters}.
    """
    if not path.is_file():
        raise BuildError(f"Database not found: {path}")
    with path.open("rb") as f:
        if f.read(16) != SQLITE_HEADER:
            raise BuildError(f"{path.name} is not a plain SQLite file "
                             "(already encrypted, or not a database).")
    try:
        c = sqlite3.connect(f"file:{path.as_posix()}?mode=ro", uri=True)
        try:
            tables = {r[0] for r in c.execute(
                "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')")}   # compact files: a view
            missing = [t for t in REQUIRED_TABLES if t not in tables]
            if missing:
                raise BuildError(f"{path.name} is missing table(s): {', '.join(missing)}")
            problems = ward_format_problems(c)
            if problems:
                raise BuildError(problems)
            meta = dict(c.execute("SELECT key, value FROM app_meta").fetchall())
            if not (meta.get("dataset_id") or "").strip():
                raise BuildError("app_meta has no dataset_id.")
            voters = c.execute("SELECT COUNT(*) FROM voters").fetchone()[0]
            if voters == 0:
                raise BuildError("The voters table is empty.")
            return {
                "dataset_id": meta["dataset_id"].strip(),
                "dataset_name": meta.get("dataset_name", ""),
                "dataset_version": int(meta.get("dataset_version") or 1),
                "voters": voters,
            }
        finally:
            c.close()
    except sqlite3.DatabaseError as e:
        raise BuildError(f"{path.name} is not a valid SQLite database: {e}") from e


def encrypt_database(src: Path, dst: Path, key: bytes) -> None:
    """Write an encrypted copy of src to dst (dst must not exist). src is untouched."""
    if dst.exists():
        dst.unlink()
    sqlcipher = _sqlcipher()
    # Open the plain source read-only through SQLCipher (no key => plain), attach the
    # new encrypted file and let SQLCipher copy schema, data and indexes into it.
    conn = sqlcipher.connect(f"file:{src.as_posix()}?mode=ro", uri=True)
    try:
        user_version = conn.execute("PRAGMA user_version").fetchone()[0]
        conn.execute("ATTACH DATABASE ? AS encrypted KEY ?",
                     (str(dst), key_pragma_value(key)))
        conn.execute("SELECT sqlcipher_export('encrypted')")
        conn.execute(f"PRAGMA encrypted.user_version = {int(user_version)}")
        conn.execute("DETACH DATABASE encrypted")
    finally:
        conn.close()


def _open_encrypted(path: Path, key: bytes):
    sqlcipher = _sqlcipher()
    c = sqlcipher.connect(f"file:{path.as_posix()}?mode=ro", uri=True)
    # A deliberately wrong key makes SQLCipher log "ERROR CORE ..." lines; silence them.
    c.execute("PRAGMA cipher_log_level = NONE")
    c.execute(f"PRAGMA key = \"{key_pragma_value(key)}\"")
    return c


def verify_encrypted(original: Path, encrypted: Path, key: bytes) -> list[str]:
    """Run every safety check. Returns a list of passed-check descriptions.

    Raises BuildError at the first failed check, so the caller must stop the build.
    """
    passed: list[str] = []

    # 1. Not a plain SQLite file.
    with encrypted.open("rb") as f:
        head = f.read(16)
    if head == SQLITE_HEADER or head.startswith(b"SQLite format"):
        raise BuildError("CHECK FAILED: encrypted file still has the plain SQLite header.")
    passed.append("file does not start with the 'SQLite format 3' header")

    # 2. Python's normal sqlite3 cannot open it (what any ordinary tool would do).
    try:
        c = sqlite3.connect(f"file:{encrypted.as_posix()}?mode=ro", uri=True)
        try:
            c.execute("SELECT count(*) FROM sqlite_master").fetchone()
        finally:
            c.close()
        raise BuildError("CHECK FAILED: plain sqlite3 could read the encrypted file.")
    except sqlite3.DatabaseError:
        pass
    passed.append("plain sqlite3 cannot open it ('file is not a database')")

    # 3. Opens with the right key; same rows as the original in every table.
    orig = sqlite3.connect(f"file:{original.as_posix()}?mode=ro", uri=True)
    try:
        enc = _open_encrypted(encrypted, key)
        try:
            for table in REQUIRED_TABLES:
                n_orig = orig.execute(f'SELECT COUNT(*) FROM "{table}"').fetchone()[0]
                try:
                    n_enc = enc.execute(f'SELECT COUNT(*) FROM "{table}"').fetchone()[0]
                except Exception as e:
                    raise BuildError(f"CHECK FAILED: cannot read '{table}' with the key: {e}")
                if n_orig != n_enc:
                    raise BuildError(
                        f"CHECK FAILED: '{table}' has {n_enc} rows, original has {n_orig}.")
            voters = orig.execute("SELECT COUNT(*) FROM voters").fetchone()[0]
            # First/last row must be byte-identical too, not just the counts.
            for order in ("ASC", "DESC"):
                q = f"SELECT * FROM voters ORDER BY id {order} LIMIT 1"
                if orig.execute(q).fetchone() != enc.execute(q).fetchone():
                    raise BuildError("CHECK FAILED: a voter row differs after encryption.")
            integrity = enc.execute("PRAGMA cipher_integrity_check").fetchall()
            if integrity:
                raise BuildError(f"CHECK FAILED: SQLCipher integrity check: {integrity[:3]}")
            quick = enc.execute("PRAGMA quick_check").fetchone()[0]
            if quick != "ok":
                raise BuildError(f"CHECK FAILED: quick_check says {quick}")
        finally:
            enc.close()
    finally:
        orig.close()
    passed.append(f"opens with the derived key; all 3 tables match the original "
                  f"({voters:,} voters), integrity check OK")

    # 4. A wrong key (flip one bit) must fail.
    bad = bytearray(key)
    bad[0] ^= 0x01
    wrong = _open_encrypted(encrypted, bytes(bad))
    try:
        wrong.execute("SELECT count(*) FROM sqlite_master").fetchone()
        raise BuildError("CHECK FAILED: the database opened with a WRONG key.")
    except BuildError:
        raise
    except Exception:
        pass
    finally:
        wrong.close()
    passed.append("fails to open with a wrong key")

    # 5. Plain-text leak scan: a few real values from the original must not appear raw.
    sample_values = _sample_text_values(original)
    raw = encrypted.read_bytes()
    for v in sample_values:
        if v.encode("utf-8") in raw:
            raise BuildError(f"CHECK FAILED: plain text '{v}' found inside the encrypted file.")
    passed.append(f"{len(sample_values)} sample voter values not found in the raw file")
    return passed


def _sample_text_values(original: Path, limit: int = 40) -> list[str]:
    c = sqlite3.connect(f"file:{original.as_posix()}?mode=ro", uri=True)
    try:
        out: list[str] = []
        cols = [r[1] for r in c.execute("PRAGMA table_info(voters)")
                if (r[2] or "").upper() in ("TEXT", "")]
        for col in cols:
            for (v,) in c.execute(f'SELECT DISTINCT "{col}" FROM voters '
                                  f'WHERE "{col}" IS NOT NULL LIMIT 6'):
                if isinstance(v, str) and len(v.strip()) >= 5:
                    out.append(v)
            if len(out) >= limit:
                break
        return out[:limit]
    finally:
        c.close()


def encrypt_and_verify(src: Path, dst: Path, mobile: str, password: str,
                       salt_hex: str, expires_at: str) -> dict:
    """The whole build-side step. Deletes dst again if any check fails."""
    info = validate_plain_db(src)
    check_password_strength(password)
    key = derive_key(mobile, password, salt_hex, expires_at)
    try:
        encrypt_database(src, dst, key)
        checks = verify_encrypted(src, dst, key)
    except BaseException:
        if dst.exists():
            dst.unlink()
        raise
    info["checks"] = checks
    info["encrypted_bytes"] = dst.stat().st_size
    return info


# --------------------------------------------------------------------------
# Command line (used by build_customer.ps1 and for manual testing)
# --------------------------------------------------------------------------
def _cli() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("encrypt", help="encrypt + verify a database")
    p.add_argument("--src", required=True)
    p.add_argument("--dst", required=True)
    p.add_argument("--mobile", required=True)
    p.add_argument("--salt-hex", required=True)
    p.add_argument("--expires-at", required=True)
    p.add_argument("--password-env", default="ELECSARTHI_PASSWORD",
                   help="environment variable holding the password (never put it on the command line)")

    sub.add_parser("genpass", help="print a random 16-character password")
    sub.add_parser("gensalt", help="print a random salt (32 hex chars)")
    sub.add_parser("version", help="print the SQLCipher version")

    p = sub.add_parser("validate", help="validate a plain data.db, print JSON")
    p.add_argument("--src", required=True)

    args = ap.parse_args()
    try:
        if args.cmd == "genpass":
            print(generate_password())
        elif args.cmd == "gensalt":
            print(generate_salt_hex())
        elif args.cmd == "version":
            print(cipher_version())
        elif args.cmd == "validate":
            print(json.dumps(validate_plain_db(Path(args.src)), ensure_ascii=False))
        elif args.cmd == "encrypt":
            password = os.environ.get(args.password_env, "")
            info = encrypt_and_verify(Path(args.src), Path(args.dst), args.mobile,
                                      password, args.salt_hex, args.expires_at)
            print(json.dumps(info, ensure_ascii=False))
    except (BuildError, ValueError) as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8")
        except Exception:
            pass
    sys.exit(_cli())
