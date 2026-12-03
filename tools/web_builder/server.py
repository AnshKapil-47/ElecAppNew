"""ElecSarthi web builder: one local page to make a customer APK.

    py -3 tools\\web_builder\\server.py        (or double-click start_builder.bat)

Safety:
  * listens on 127.0.0.1 only; requests from any other address, or with a Host header
    that is not localhost, are refused (also stops "DNS rebinding" from other web pages);
  * every /api call needs a random token that only the page served by this process knows
    (stops other web pages from driving the builder);
  * uploads are streamed straight to disk (no whole file in memory), size-limited, and
    saved under fixed names inside customers\\.staging\\ until the build moves them to
    customers\\<CODE>\\;
  * the password is never put in a URL, a log line or browser storage.
"""
from __future__ import annotations

import hmac
import logging
import os
import secrets
import sys
import threading
import webbrowser
from pathlib import Path
from typing import Callable

from flask import Flask, Response, abort, jsonify, request, send_file

sys.path.insert(0, str(Path(__file__).resolve().parent))
import core  # noqa: E402
from core import C, E  # noqa: E402

HERE = Path(__file__).resolve().parent
# the same bundled font the app prints slips with: the page's preview must shape Hindi like the app
SLIP_FONT = HERE.parent.parent / "assets" / "fonts" / "NotoSansDevanagari-Variable.ttf"
STATIC = HERE / "static"
CHUNK = 1024 * 1024


def create_app(dirs: core.Dirs | None = None, runner=core.run_powershell,
               port: int | None = None, token: str | None = None,
               logo_max: int = core.LOGO_MAX_BYTES, db_max: int = core.DB_MAX_BYTES,
               photo1_max: int = core.PHOTO1_MAX_BYTES,
               slip_image_max: int = core.SLIP_IMAGE_MAX_BYTES,
               threaded_build: bool = True,
               checker: Callable[[bool], dict] | None = None) -> Flask:
    app = Flask(__name__, static_folder=None)
    app.logger.setLevel(logging.ERROR)
    logging.getLogger("werkzeug").setLevel(logging.ERROR)   # no per-request log lines at all
    dirs = dirs or core.Dirs()
    state = core.BuildState()
    check_system = checker or (lambda refresh=False: core.cached_system_check(refresh))
    app.config.update(DIRS=dirs, STATE=state, TOKEN=token or secrets.token_urlsafe(24))
    allowed_hosts = {"127.0.0.1", "localhost"}
    core.clean_old_staging(dirs)

    # ------------------------------------------------------------ protection
    @app.before_request
    def guard():
        if request.remote_addr not in ("127.0.0.1", "::1"):
            abort(403)
        host = (request.host or "").rsplit(":", 1)[0].strip("[]")
        if host not in allowed_hosts:
            abort(403)
        if request.path.startswith("/api/"):
            sent = request.headers.get("X-Builder-Token", "")
            if not hmac.compare_digest(sent, app.config["TOKEN"]):
                abort(403)

    @app.after_request
    def headers(resp: Response):
        resp.headers["Cache-Control"] = "no-store"
        resp.headers["X-Content-Type-Options"] = "nosniff"
        resp.headers["Content-Security-Policy"] = (
            "default-src 'self'; img-src 'self' blob: data:; style-src 'self' 'unsafe-inline'; "
            "script-src 'self'; connect-src 'self'; frame-ancestors 'none'")
        return resp

    def err(message: str, code: int = 400, **extra):
        return jsonify({"ok": False, "error": message, **extra}), code

    # ------------------------------------------------------------ pages
    @app.get("/")
    def index():
        html = (STATIC / "index.html").read_text(encoding="utf-8")
        return Response(html.replace("__TOKEN__", app.config["TOKEN"]),
                        mimetype="text/html; charset=utf-8")

    @app.get("/favicon.ico")
    def favicon():
        return Response(status=204)

    @app.get("/font/slip.ttf")
    def slip_font():
        if not SLIP_FONT.is_file():
            abort(404)
        return send_file(SLIP_FONT, mimetype="font/ttf")

    @app.get("/static/<path:name>")
    def static_file(name: str):
        f = (STATIC / name).resolve()
        if STATIC.resolve() not in f.parents or not f.is_file():
            abort(404)
        return send_file(f)

    # ------------------------------------------------------------ small API
    @app.post("/api/session")
    def session():
        sid = secrets.token_urlsafe(18)
        dirs.staging(sid).mkdir(parents=True, exist_ok=True)
        return jsonify({"ok": True, "session": sid})

    @app.post("/api/password")
    def new_password():
        return jsonify({"ok": True, "password": E.generate_password()})

    @app.post("/api/validate")
    def validate():
        data = request.get_json(silent=True) or {}
        return jsonify(core.validate_form(data))

    @app.get("/api/exists")
    def exists():
        code = request.args.get("code", "")
        if not core.CODE_RE.match(code):
            return jsonify({"exists": False, "can_keep_password": False})
        folder = dirs.customer(code)
        mobile = request.args.get("mobile", "")
        try:
            mobile = E.normalize_mobile(mobile) if mobile else None
        except ValueError:
            mobile = None
        return jsonify({
            "exists": folder.exists(),
            "can_keep_password": bool(folder.exists() and
                                      core.read_credentials_password(folder, mobile)),
        })

    # ------------------------------------------------------------ uploads
    def stream_to(dest: Path, limit: int) -> int | None:
        """Streams the request body to [dest]. Returns bytes written, or None if over the limit."""
        declared = request.content_length
        if declared is None:
            abort(411)
        if declared == 0:
            return 0
        if declared > limit:
            return None
        written = 0
        dest.parent.mkdir(parents=True, exist_ok=True)
        try:
            with dest.open("wb") as out:
                while True:
                    chunk = request.stream.read(CHUNK)
                    if not chunk:
                        break
                    written += len(chunk)
                    if written > limit:
                        raise OverflowError
                    out.write(chunk)
        except OverflowError:
            dest.unlink(missing_ok=True)
            return None
        except Exception:
            dest.unlink(missing_ok=True)
            raise
        return written

    def stage(kind: str) -> Path:
        try:
            return dirs.staging(request.headers.get("X-Session", ""))
        except ValueError:
            abort(400)

    @app.post("/api/upload/db")
    def upload_db():
        folder = stage("db")
        if not folder.exists():
            return err("Session expired. Reload the page.")
        part = folder / "data.db.part"
        n = stream_to(part, db_max)
        if n is None:
            return err(f"The .db file is larger than {db_max // (1024 ** 3)} GB.", 413)
        if n == 0:
            part.unlink(missing_ok=True)
            return err("The file is empty.")
        info = core.inspect_db(part)
        if not info.get("valid"):
            part.unlink(missing_ok=True)
            (folder / "data.db").unlink(missing_ok=True)
            return jsonify({"ok": True, **info})
        (folder / "data.db").unlink(missing_ok=True)
        part.replace(folder / "data.db")
        info["size_mb"] = round(n / (1024 * 1024), 1)
        return jsonify({"ok": True, **info})

    def upload_photo(kind: str, limit: int, process):
        folder = stage(kind)
        if not folder.exists():
            return err("Session expired. Reload the page.")
        part = folder / (kind + "_upload.part")
        n = stream_to(part, limit)
        if n is None:
            return err(f"The photo is larger than {limit // (1024 * 1024)} MB.", 413)
        try:
            data, _, info = process(part, folder)   # refuses broken / non-PNG-JPG files
        except E.BuildError as e:
            part.unlink(missing_ok=True)
            return err(str(e))
        # name by the ORIGINAL format (the real build processes the original bytes again)
        ext = "png" if info.get("original_format") == "PNG" else "jpg"
        for old in folder.glob(kind + ".*"):
            old.unlink(missing_ok=True)
        # keep the ORIGINAL bytes; the real build processes them again
        part.replace(folder / f"{kind}.{ext}")
        return jsonify({"ok": True, "ext": ext, "original_kb": round(info["original_bytes"] / 1024),
                        "final_kb": round(info["final_bytes"] / 1024),
                        "width": info["final_size"][0], "height": info["final_size"][1],
                        "original_width": info["original_size"][0],
                        "original_height": info["original_size"][1]})

    @app.post("/api/upload/photo1")
    def upload_photo1():
        return upload_photo("photo1", photo1_max, C.process_photo1)

    @app.post("/api/upload/photo2")
    def upload_photo2():
        return upload_photo("photo2", logo_max, C.process_logo)

    @app.post("/api/upload/slip_leader")
    def upload_slip_leader():
        return upload_photo("slip_leader", slip_image_max, C.process_slip_leader)

    @app.post("/api/upload/slip_symbol")
    def upload_slip_symbol():
        return upload_photo("slip_symbol", slip_image_max, C.process_slip_symbol)

    @app.post("/api/slip_image/remove")
    def remove_slip_image():
        kind = (request.get_json(silent=True) or {}).get("kind")
        if kind not in ("slip_leader", "slip_symbol"):
            return err("Unknown image.")
        for old in stage(kind).glob(kind + ".*"):
            old.unlink(missing_ok=True)
        return jsonify({"ok": True})

    @app.post("/api/photo1/remove")
    def remove_photo1():
        folder = stage("photo1")
        for old in folder.glob("photo1.*"):
            old.unlink(missing_ok=True)
        return jsonify({"ok": True})

    # ------------------------------------------------------------ build
    @app.get("/api/system")
    def system():
        return jsonify(check_system(request.args.get("refresh") == "1"))

    @app.post("/api/build")
    def build():
        data = request.get_json(silent=True) or {}
        sysc = check_system(False)
        if not sysc["ok"]:
            return err("This PC is not ready to build. " + core.system_problems_text(sysc)
                       + " " + core.SETUP_FIX, 412, system=sysc)
        if not state.lock.acquire(blocking=False):
            return err("A build is already running. Wait for it to finish.", 409)
        started = False
        try:
            if state.state == "running":
                return err("A build is already running. Wait for it to finish.", 409)
            try:
                prepared = core.prepare_customer_folder(
                    dirs, data, str(data.get("session", "")), bool(data.get("overwrite")))
            except FileExistsError:
                return err("Customer exists", 409, exists=True)
            except (E.BuildError, ValueError) as e:
                return err(str(e))
            code = data["code"].strip()
            state.reset()
            state.code = code
            state.state = "running"
            state.step = 1

            def work():
                try:
                    core.run_build(dirs, state, code, [prepared["password"]], runner)
                finally:
                    state.lock.release()

            started = True
            if threaded_build:
                threading.Thread(target=work, daemon=True).start()
            else:
                work()
            return jsonify({"ok": True})
        finally:
            if not started:
                state.lock.release()

    @app.get("/api/status")
    def status():
        return jsonify(state.snapshot())

    @app.get("/api/result")
    def result():
        if state.state != "done" or not state.result:
            return err("No finished build.", 404)
        return jsonify({"ok": True, **state.result})

    @app.get("/api/download")
    def download():
        if state.state != "done" or not state.result:
            return err("No finished build.", 404)
        key = "apk32_path" if request.args.get("abi") == "32" else "apk_path"
        if not state.result.get(key):
            abort(404)
        apk = Path(state.result[key]).resolve()
        releases = dirs.paths.releases.resolve()
        if releases not in apk.parents or not apk.is_file():
            abort(404)
        return send_file(apk, as_attachment=True, download_name=apk.name,
                         mimetype="application/vnd.android.package-archive")

    return app


def main() -> None:
    from werkzeug.serving import make_server

    app = create_app()
    server = None
    for port in (8765, 0):
        try:
            server = make_server("127.0.0.1", port, app, threaded=True)
            break
        except OSError:
            continue
    assert server is not None
    port = server.server_port
    url = f"http://127.0.0.1:{port}/"
    print(f"ElecSarthi web builder running at {url}", flush=True)
    print("Only this computer can open it. Close this window to stop it.", flush=True)
    if not os.environ.get("ELECSARTHI_NO_BROWSER"):   # the end-to-end test drives its own browser
        threading.Timer(0.8, lambda: webbrowser.open(url)).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
