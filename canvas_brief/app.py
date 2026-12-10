"""Desktop shell for canvas-brief.

pywebview renders a local HTML file inside macOS's own WKWebView. There is no
HTTP server, no socket and no port: JavaScript calls Python directly through the
in-process bridge. `http_server=False` is asserted at startup.

The bridge object deliberately exposes only these methods. The window only ever
loads `ui/index.html` from disk, and every outbound link is routed through
`open_url()`, which refuses anything that is not this Canvas instance — so a
remote page can never end up holding a reference to this bridge.
"""

from __future__ import annotations

import json
import sys
import threading
import time
import traceback
from pathlib import Path
from typing import Any, Dict, List, Optional

import webview

from . import config, store, views

UI_DIR = Path(__file__).resolve().parent / "ui"
INDEX = UI_DIR / "index.html"

APP_TITLE = "Canvas Brief"
WINDOW_WIDTH = 1180
WINDOW_HEIGHT = 830


def _page() -> str:
    """Inline the UI into one HTML string.

    Why: pywebview starts its built-in HTTP server whenever a window is given a
    local URL, and does so even with http_server=False — see the condition in
    webview/__init__.py:

        if (http.global_server is None) and (http_server or has_local_urls):

    Loading via `html=` instead means has_local_urls is False, so no server is
    created and no socket is opened. Verified by inspecting the process with
    lsof while the window is open.
    """
    html = INDEX.read_text(encoding="utf-8")
    css = (UI_DIR / "app.css").read_text(encoding="utf-8")
    js = (UI_DIR / "app.js").read_text(encoding="utf-8")
    html = html.replace(
        '<link rel="stylesheet" href="app.css">',
        "<style>\n" + css + "\n</style>",
    )
    html = html.replace(
        '<script src="app.js"></script>',
        "<script>\n" + js + "\n</script>",
    )
    return html


class Api:
    def __init__(self) -> None:
        self.window: Optional[Any] = None
        self._lock = threading.Lock()
        # Google device-flow state, kept in memory only while signing in.
        self._google_pending: Optional[Dict[str, Any]] = None
        self._google_client_id = ""
        self._google_client_secret = ""

    # Each call opens its own SQLite connection. Cheap with WAL, and it keeps
    # the bridge thread-safe without sharing a connection across threads.
    def _conn(self):
        conn = store.connect()
        store.init(conn)
        return conn

    def _guard(self, func, *args, **kwargs) -> Dict[str, Any]:
        try:
            return func(*args, **kwargs)
        except Exception as exc:  # noqa: BLE001 - report to the UI, never crash
            traceback.print_exc()
            return {"error": "{}: {}".format(type(exc).__name__, exc)}

    # ------------------------------------------------------------- read side

    def bootstrap(self) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                cfg = config.load()
                return {
                    "dashboard": views.dashboard(conn, cfg),
                    "settings": views.settings(conn, cfg),
                    "version": _version(),
                }
            finally:
                conn.close()

        return self._guard(run)

    def dashboard(self) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                cfg = config.load()
                return views.dashboard(conn, cfg)
            finally:
                conn.close()

        return self._guard(run)

    def reminders(self) -> Dict[str, Any]:
        """The blunt first screen: what you owe, biggest and nearest first."""
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.reminders(conn, config.load())
            finally:
                conn.close()

        return self._guard(run)

    def planner_week(self, week_start: Optional[str] = None) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.planner(conn, config.load(), week_start)
            finally:
                conn.close()

        return self._guard(run)

    def settings(self) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.settings(conn, config.load())
            finally:
                conn.close()

        return self._guard(run)

    # ------------------------------------------------------------ write side

    def refresh(self) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                result = views.refresh(conn, config.load())
                return {
                    "ok": True,
                    "counts": result.get("counts", {}),
                    # Partial failures (a course that would not load, a folder
                    # that could not be read) are reported, not swallowed.
                    "problems": result.get("problems", []),
                }
            finally:
                conn.close()

        with self._lock:
            return self._guard(run)

    def rescan_docs(self) -> Dict[str, Any]:
        """Rescan local document folders only. No Canvas traffic."""
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.rescan_docs(conn, config.load())
            finally:
                conn.close()

        with self._lock:
            return self._guard(run)

    def search_docs(self, query: str) -> Dict[str, Any]:
        """Search the local file index. Read-only, nothing leaves the Mac."""
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.search_docs(conn, query)
            finally:
                conn.close()

        return self._guard(run)

    def ingest_documents(self) -> Dict[str, Any]:
        """Pull new uploads from the cloud folder into the local one, then scan.

        Runs in the user's session, where the Drive mount is readable — unlike
        the launchd job, which macOS refuses. Copy-only; nothing is deleted.
        """
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.ingest_documents(conn, config.load())
            finally:
                conn.close()

        with self._lock:
            return self._guard(run)

    def drive_status(self) -> Dict[str, Any]:
        """Whether Drive is reachable and when it was last synced."""
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.drive_status(conn, config.load())
            finally:
                conn.close()

        return self._guard(run)

    def reveal_doc(self, path: str) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.reveal_doc(conn, path)
            finally:
                conn.close()

        return self._guard(run)

    # ------------------------------------------------------------- google

    def google_begin(self, client_id: str, client_secret: str) -> Dict[str, Any]:
        result = self._guard(views.google_begin, client_id, client_secret)
        if isinstance(result, dict) and result.get("ok"):
            # Held in memory only, for the few minutes the sign-in takes. The
            # client id/secret are only persisted (to Keychain) on success.
            self._google_pending = result
            self._google_client_id = (client_id or "").strip()
            self._google_client_secret = (client_secret or "").strip()
        return result

    def google_finish(self) -> Dict[str, Any]:
        pending = getattr(self, "_google_pending", None)
        if not pending:
            return {"ok": False, "error": "Start the Google connect step first."}
        client_id = getattr(self, "_google_client_id", "")
        client_secret = getattr(self, "_google_client_secret", "")
        result = self._guard(
            views.google_finish,
            client_id,
            client_secret,
            pending.get("device_code", ""),
            int(pending.get("interval") or 5),
            int(pending.get("expires_in") or 1800),
        )
        if isinstance(result, dict) and result.get("ok"):
            self._google_pending = None
            self._google_client_id = ""
            self._google_client_secret = ""
        return result

    def google_sync(self) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.google_sync_now(conn, config.load())
            finally:
                conn.close()

        with self._lock:
            return self._guard(run)

    def google_disconnect(self) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.google_disconnect(conn, config.load())
            finally:
                conn.close()

        with self._lock:
            return self._guard(run)

    def suggest_sessions(self) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.suggest_sessions(conn, config.load())
            finally:
                conn.close()

        return self._guard(run)

    def move_session(self, session_id: int, start: str) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.move_session(conn, session_id, start)
            finally:
                conn.close()

        return self._guard(run)

    def dismiss_session(self, session_id: int) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.dismiss_session(conn, session_id)
            finally:
                conn.close()

        return self._guard(run)

    def export_sessions(self, open_file: bool = False) -> Dict[str, Any]:
        """Write the suggested sessions to an .ics the student can import.

        Only ever a file plus (optionally) a system 'open'. Nothing is added to
        a calendar without the student confirming it in the app that opens.
        """
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.export_sessions(conn, config.load(), open_file=bool(open_file))
            finally:
                conn.close()

        return self._guard(run)

    def set_action(self, assignment_id: str, action: str) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.set_action(conn, assignment_id, action)
            finally:
                conn.close()

        return self._guard(run)

    def save_settings(self, payload: Dict[str, Any]) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.save_settings(conn, config.load(), payload or {})
            finally:
                conn.close()

        return self._guard(run)

    def apply_schedule(self) -> Dict[str, Any]:
        def run() -> Dict[str, Any]:
            conn = self._conn()
            try:
                return views.apply_schedule(conn, config.load())
            finally:
                conn.close()

        return self._guard(run)

    def save_token(self, token: str) -> Dict[str, Any]:
        return self._guard(views.save_token, token)

    def delete_data(self, scope: str = "synced") -> Dict[str, Any]:
        with self._lock:
            def run() -> Dict[str, Any]:
                conn = self._conn()
                try:
                    return views.delete_data(conn, config.load(), scope)
                finally:
                    conn.close()

            return self._guard(run)

    # --------------------------------------------------------------- helpers

    def open_url(self, url: str) -> Dict[str, Any]:
        return self._guard(views.open_url, url, config.load())

    def choose_folder(self) -> Dict[str, Any]:
        """Native folder picker. Local only."""
        try:
            if self.window is None:
                return {"ok": False, "error": "No window"}
            result = self.window.create_file_dialog(webview.FOLDER_DIALOG)
            if not result:
                return {"ok": False, "cancelled": True}
            folder = result[0] if isinstance(result, (list, tuple)) else result
            return {"ok": True, "path": str(folder)}
        except Exception as exc:  # noqa: BLE001
            return {"ok": False, "error": str(exc)}

    def reveal(self, path: str) -> Dict[str, Any]:
        """Show a local path in Finder."""
        try:
            target = Path(path).expanduser()
            if not target.exists():
                return {"ok": False, "error": "Not found"}
            import subprocess

            subprocess.run(["open", "-R", str(target)], check=False)
            return {"ok": True}
        except Exception as exc:  # noqa: BLE001
            return {"ok": False, "error": str(exc)}


def _version() -> str:
    try:
        from . import __version__

        return __version__
    except Exception:  # noqa: BLE001
        return "0.0.0"


def _selftest(window: Any) -> None:
    """Headless-ish end-to-end check: click refresh through the real UI."""
    deadline = time.time() + 60
    while time.time() < deadline:
        try:
            if window.evaluate_js("window.__ready === true"):
                break
        except Exception:  # noqa: BLE001
            pass
        time.sleep(0.5)

    try:
        window.evaluate_js("window.__selftestStart()")
        state = None
        deadline = time.time() + 120
        while time.time() < deadline:
            state = window.evaluate_js("window.__selftestState")
            if state in ("done", "error"):
                break
            time.sleep(0.5)

        last_sync = window.evaluate_js(
            "document.getElementById('lastSync') ? document.getElementById('lastSync').textContent : ''"
        )
        cards = window.evaluate_js(
            "document.querySelectorAll('#recommendations .rec-card').length"
        )
        print(
            "SELFTEST "
            + json.dumps(
                {"state": state, "last_sync": last_sync, "rec_cards": cards}, ensure_ascii=False
            )
        )
    except Exception:  # noqa: BLE001
        traceback.print_exc()
        print("SELFTEST {\"state\": \"exception\"}")
    finally:
        try:
            window.destroy()
        except Exception:  # noqa: BLE001
            pass


def main(argv: Optional[List[str]] = None) -> int:
    args = list(argv if argv is not None else sys.argv[1:])
    selftest = "--selftest" in args
    debug = "--debug" in args

    if not INDEX.exists():
        print("Missing UI files at {}".format(INDEX), file=sys.stderr)
        return 2

    api = Api()
    window = webview.create_window(
        APP_TITLE,
        html=_page(),
        js_api=api,
        width=WINDOW_WIDTH,
        height=WINDOW_HEIGHT,
        min_size=(920, 620),
        background_color="#fbfaf8",
        text_select=True,
    )
    api.window = window

    if selftest:
        threading.Thread(target=_selftest, args=(window,), daemon=True).start()

    # http_server=False => no Bottle/Tornado server, no listening socket.
    webview.start(
        debug=debug,
        http_server=False,
        private_mode=True,
        gui="cocoa",
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
