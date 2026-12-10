from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
import webbrowser
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional

from . import briefing as briefing_mod
from . import config, docmatch, drivescan, render, store, syncer, views
from .canvas import Canvas, CanvasError

REPO_ROOT = Path(__file__).resolve().parent.parent
# Default launchd label. Overridable via config so a fork does not collide with
# an existing install, and so no personal identifier ships in the source.
DEFAULT_LAUNCH_LABEL = "com.canvasbrief.app"


def launch_label(cfg: Optional[Dict[str, Any]] = None) -> str:
    if cfg is None:
        cfg = config.load()
    return str(cfg.get("launch_agent_label") or DEFAULT_LAUNCH_LABEL)


# --------------------------------------------------------------------- doctor


def cmd_doctor(args: argparse.Namespace) -> int:
    cfg = config.load()
    ok = True
    print("canvas-brief doctor")
    print("-" * 46)
    print("python            {}".format(sys.version.split()[0]))
    print("config            {}".format(cfg.get("_path")))
    print("database          {}".format(config.db_path()))

    base_url = cfg.get("canvas_base_url") or ""
    if base_url:
        print("canvas url        {}".format(base_url))
    else:
        print("canvas url        MISSING  (run: canvas-brief config set --base-url <url>)")
        ok = False

    token = config.get_token()
    if token:
        source = "env" if os.environ.get("CANVAS_TOKEN") else "keychain"
        print("canvas token      found ({} chars, from {})".format(len(token), source))
    else:
        print("canvas token      MISSING  (see README for the Keychain command)")
        ok = False

    age = config.token_age_days(cfg)
    if age is not None:
        note = "renew soon" if age >= 25 else "ok"
        print("token age         {} days ({})".format(age, note))

    docs_dirs = cfg.get("docs_dirs") or []
    if docs_dirs:
        for directory in docs_dirs:
            path = Path(directory).expanduser()
            if path.is_dir():
                count = sum(
                    1
                    for _current, _dirs, files in os.walk(str(path))
                    for name in files
                    if Path(name).suffix.lower() in drivescan.docio.DOC_EXTENSIONS
                )
                print("docs dir          {} ({} documents)".format(path, count))
            else:
                print("docs dir          {} NOT FOUND".format(path))
                ok = False
    else:
        print("docs dir          none configured (optional)")

    # What is actually indexed, not what is merely on disk. These can differ:
    # Google-native stubs and zero-length cloud placeholders have no text.
    try:
        check = store.connect()
        store.init(check)
        try:
            indexed = len(store.doc_search_rows(check))
        finally:
            check.close()
        print("docs indexed      {} (searchable: canvas-brief find <words>)".format(indexed))
        recovered = store.last_recovery()
        if recovered:
            print("database          RECOVERED: a corrupt file was moved to {}".format(recovered))
    except Exception:  # noqa: BLE001 - doctor must never crash
        pass

    if base_url and token:
        print("-" * 46)
        try:
            client = Canvas(base_url, token)
            user = client.self_user()
            print("authenticated as  {} ({})".format(user.get("name"), user.get("id")))
            courses = client.courses()
            print("active courses    {}".format(len(courses)))
            for course in courses[:8]:
                print("                  - {}".format(course.get("name")))
            now = datetime.now(timezone.utc)
            items = client.planner_items(
                (now - timedelta(days=1)).date().isoformat(),
                (now + timedelta(days=14)).date().isoformat(),
            )
            print("planner items     {} (next 14 days)".format(len(items)))
            print("rate limit left   {}".format(client.rate_remaining))
            config.mark_token_registered(cfg)
            config.save(cfg)
        except CanvasError as exc:
            print("canvas check      FAILED: {}".format(exc))
            ok = False

    print("-" * 46)
    print("result            {}".format("ready" if ok else "needs attention"))
    return 0 if ok else 1


# ----------------------------------------------------------------------- sync


def cmd_sync(args: argparse.Namespace) -> int:
    cfg = config.load()
    conn = store.connect()
    store.init(conn)
    try:
        result = syncer.run(
            conn,
            cfg,
            verbose=getattr(args, "verbose", False),
            skip_docs=getattr(args, "skip_docs", False),
            progress=lambda message: print(message),
        )
    except syncer.SyncError as exc:
        print("sync failed: {}".format(exc))
        return 1
    finally:
        conn.close()

    for problem in result.get("problems") or []:
        print("warning: {}".format(problem))
    print("done {}".format(json.dumps(result.get("counts") or {}, sort_keys=True)))
    return 0


# ---------------------------------------------------------------------- brief


def cmd_brief(args: argparse.Namespace) -> int:
    cfg = config.load()
    conn = store.connect()
    store.init(conn)

    now = datetime.now(timezone.utc)
    data = briefing_mod.assemble(conn, cfg, now=now)

    warnings: List[str] = []
    age = config.token_age_days(cfg)
    if age is not None and age >= 28:
        warnings.append(
            "Your Canvas token is {} days old and Canvas expires these at 30 days. "
            "Generate a new one before the next sync.".format(age)
        )

    last_sync_raw = store.get_meta(conn, "last_sync")
    last_sync_text = None
    if last_sync_raw:
        try:
            last_sync_text = datetime.fromisoformat(last_sync_raw).astimezone().strftime(
                "%a %d %b, %H:%M"
            )
        except ValueError:
            last_sync_text = last_sync_raw

    if not data["all_items"] and not data["courses"]:
        warnings.append(
            "Nothing synced yet. Run: canvas-brief sync"
        )

    page = render.build(data, cfg, last_sync=last_sync_text, token_age=age, warnings=warnings)
    target = Path(args.output) if args.output else config.brief_path()
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(page, encoding="utf-8")
    conn.close()

    print("brief written to {}".format(target))
    if args.open:
        webbrowser.open(target.as_uri())
    return 0


# ------------------------------------------------------------------- schedule


def _summarize(briefing: Dict[str, Any]) -> str:
    """One short line for a notification: the single next thing, then counts."""
    top = briefing.get("top") or []
    overdue = int(briefing.get("overdue_count") or 0)
    urgent = len(briefing.get("urgent") or [])
    parts = []
    if top:
        first = top[0]
        hours = first.get("hours")
        when = ""
        if hours is not None:
            if hours < -48:
                when = " ({:.0f}d late)".format(-hours / 24)
            elif hours < 0:
                when = " ({:.0f}h late)".format(-hours)
            elif hours < 48:
                when = " (in {:.0f}h)".format(hours)
            else:
                when = " (in {:.0f}d)".format(hours / 24)
        parts.append("{}: {}{}".format(first.get("course") or "Next", first.get("title") or "", when))
    tally = []
    if overdue:
        tally.append("{} overdue".format(overdue))
    if urgent:
        tally.append("{} due in 48h".format(urgent))
    if tally:
        parts.append(" · ".join(tally))
    return " — ".join(parts) or "Nothing urgent right now."


def cmd_daily(args: argparse.Namespace) -> int:
    """Sync then render. This is what the scheduled job runs."""
    code = cmd_sync(args)
    if code != 0:
        return code
    code = cmd_brief(argparse.Namespace(output=None, open=False))
    if code != 0:
        return code

    # The scheduled run is the one that has to reach the student, so it — not
    # just the in-app Refresh — posts the reminder. Local only, no network.
    cfg = config.load()
    if not cfg.get("notify", True):
        return 0
    conn = store.connect()
    store.init(conn)
    try:
        briefing = briefing_mod.assemble(conn, cfg)
    finally:
        conn.close()
    message = _summarize(briefing)
    script = "display notification {} with title {}".format(
        json.dumps(message), json.dumps("Today's school work")
    )
    try:
        subprocess.run(["osascript", "-e", script], capture_output=True, timeout=10)
        print("notified: {}".format(message))
    except (OSError, subprocess.SubprocessError):
        pass
    return 0


def cmd_ingest(args: argparse.Namespace) -> int:
    """Copy documents from a synced cloud folder into a local one.

    The destination should be somewhere macOS does not protect (a home-root
    folder), so the scheduled rescan can read it without any permission grant.
    """
    from . import ingest as ingest_mod

    cfg = config.load()
    sources = args.source or cfg.get("ingest_from") or []
    if not sources:
        print("Nothing to ingest. Pass --source /path, or set ingest_from in config.")
        return 0
    dest = args.dest or cfg.get("ingest_to") or str(Path.home() / "School")

    result = ingest_mod.copy_documents(sources, dest, progress=print)
    for message in result["failed"][:10]:
        print("  ! {}".format(message))

    conn = store.connect()
    store.init(conn)
    try:
        # Index the Google-native files as links, so Docs/Sheets/Slides show up
        # even though they are pointers, not files.
        links = views.index_drive_links(conn, cfg)
        print("drive links indexed: {}".format(links))

        # Index what we just copied, so the briefing reflects it immediately.
        if not args.no_scan:
            report = syncer.scan_documents(conn, cfg, note=print if args.verbose else None)
            print(
                "rescan: {} files | new {} | changed {} | removed {}".format(
                    report["scanned"], len(report["new"]), len(report["changed"]), len(report["removed"])
                )
            )
    finally:
        conn.close()
    return 0


def cmd_export_ics(args: argparse.Namespace) -> int:
    """Write the suggested work sessions to an .ics file. No calendar is touched."""
    conn = store.connect()
    store.init(conn)
    try:
        result = views.export_sessions(conn, config.load(), open_file=bool(args.open))
    finally:
        conn.close()
    if not result.get("ok"):
        print("export failed: {}".format(result.get("error")))
        return 1
    print("wrote {} session(s) to {}".format(result["count"], result["path"]))
    print("Import it into Calendar when you're ready; nothing was added automatically.")
    return 0


def cmd_find(args: argparse.Namespace) -> int:
    """Search the local document index. Read-only, offline, no Canvas."""
    conn = store.connect()
    store.init(conn)
    try:
        docs = store.doc_search_rows(conn)
        results = docmatch.search(docs, args.query, limit=args.limit)
    finally:
        conn.close()

    if not results:
        print("no file matches '{}' ({} indexed)".format(args.query, len(docs)))
        return 1
    print("{} match(es) for '{}' of {} indexed\n".format(len(results), args.query, len(docs)))
    for hit in results:
        print("{}  {}".format(hit["kind"].upper().ljust(6), hit["title"]))
        folder = hit["folder"].replace(str(Path.home()), "~")
        print("      {}".format(folder))
        if args.text and hit.get("snippet"):
            print("      {}".format(hit["snippet"]))
    return 0


def cmd_rescan(args: argparse.Namespace) -> int:
    """Rescan local document folders only.

    Deliberately does not contact Canvas: this is the job that can run every
    few minutes without burning API calls or hitting rate limits. It detects
    new, changed and deleted files, and reports them.
    """
    cfg = config.load()
    conn = store.connect()
    store.init(conn)
    try:
        if not (cfg.get("docs_dirs") or []):
            print("no document folders configured (add one in Settings)")
            return 0
        report = syncer.scan_documents(conn, cfg, note=print if args.verbose else None)
    finally:
        conn.close()

    print(
        "rescan: {} files | new {} | changed {} | removed {}".format(
            report["scanned"], len(report["new"]), len(report["changed"]), len(report["removed"])
        )
    )
    if report.get("cloud_only"):
        print(
            "note: {} file(s) are in Drive but not downloaded to this Mac".format(
                len(report["cloud_only"])
            )
        )
    if report.get("errors"):
        print("WARNING: {} folder(s) could not be read; index left intact:".format(len(report["errors"])))
        for message in report["errors"][:5]:
            print("  ! {}".format(message))
    for label, paths in (("new", report["new"]), ("changed", report["changed"]), ("removed", report["removed"])):
        for path in paths:
            print("  {}: {}".format(label, path))
    return 0


def _write_docs_plist(minutes: int, python: str, log_dir: Path, base_label: str) -> Path:
    """A second launchd job that only rescans documents, on an interval."""
    label = base_label + ".docs"
    target = Path.home() / "Library" / "LaunchAgents" / (label + ".plist")
    plist = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>{label}</string>
  <key>ProgramArguments</key>
  <array>
    <string>{python}</string>
    <string>-m</string>
    <string>canvas_brief</string>
    <string>rescan</string>
  </array>
  <key>WorkingDirectory</key><string>{root}</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PYTHONPATH</key><string>{root}</string>
  </dict>
  <key>StartInterval</key><integer>{seconds}</integer>
  <key>StandardOutPath</key><string>{logs}/rescan.log</string>
  <key>StandardErrorPath</key><string>{logs}/rescan.err</string>
</dict>
</plist>
""".format(
        label=label,
        python=python,
        root=REPO_ROOT,
        seconds=int(minutes) * 60,
        logs=log_dir,
    )
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(plist, encoding="utf-8")
    subprocess.run(["launchctl", "unload", str(target)], capture_output=True)
    subprocess.run(["launchctl", "load", str(target)], capture_output=True)
    return target


def cmd_google_auth(args: argparse.Namespace) -> int:
    """Connect Google Drive using the device flow. No local server, no port."""
    from . import gdrive

    client_id = (args.client_id or os.environ.get("CANVAS_BRIEF_GOOGLE_CLIENT_ID") or "").strip()
    client_secret = (
        args.client_secret or os.environ.get("CANVAS_BRIEF_GOOGLE_CLIENT_SECRET") or ""
    ).strip()
    if not client_id or not client_secret:
        print("Need an OAuth client id and secret from a Google Cloud project.")
        print("See README -> 'Reading Google Docs'. Then either pass them:")
        print("  canvas-brief google-auth --client-id ID --client-secret SECRET")
        print("or set CANVAS_BRIEF_GOOGLE_CLIENT_ID / CANVAS_BRIEF_GOOGLE_CLIENT_SECRET.")
        return 2

    try:
        device = gdrive.request_device_code(client_id)
    except gdrive.GoogleError as exc:
        print("Could not start Google sign-in: {}".format(exc))
        return 1

    url = device.get("verification_url") or device.get("verification_uri") or "https://google.com/device"
    code = device.get("user_code") or ""
    print()
    print("  1. Open:  {}".format(url))
    print("  2. Enter: {}".format(code))
    print()
    print("Waiting for you to approve...")

    try:
        payload = gdrive.poll_for_token(
            client_id,
            client_secret,
            device["device_code"],
            interval=int(device.get("interval") or 5),
            expires_in=int(device.get("expires_in") or 1800),
            on_notice=lambda message: print(message),
        )
    except gdrive.GoogleError as exc:
        print("Sign-in failed: {}".format(exc))
        return 1

    refresh = payload.get("refresh_token")
    if not refresh:
        print("Google did not return a refresh token. Try again and approve fresh access.")
        return 1

    gdrive.save_credentials(
        {"client_id": client_id, "client_secret": client_secret, "refresh_token": refresh}
    )
    print("Connected. Credentials are in your Keychain (service '{}').".format(
        gdrive.GOOGLE_KEYCHAIN_SERVICE
    ))

    cfg = config.load()
    if not cfg.get("google_enabled"):
        cfg["google_enabled"] = True
        config.save(cfg)
        print("Google export enabled for future syncs.")
    return 0


def cmd_google_sync(args: argparse.Namespace) -> int:
    from . import gdrive

    conn = store.connect()
    store.init(conn)
    try:
        result = gdrive.sync(conn, config.load(), progress=print, max_files=args.limit or None)
    except gdrive.GoogleError as exc:
        print("google sync failed: {}".format(exc))
        return 1
    finally:
        conn.close()

    print(
        "google: {} documents | {} exported | {} unchanged".format(
            result["total"], result["exported"], result["unchanged"]
        )
    )
    for message in result["failed"][:10]:
        print("  ! {}".format(message))
    return 0


def cmd_google_forget(args: argparse.Namespace) -> int:
    from . import gdrive

    conn = store.connect()
    store.init(conn)
    try:
        removed = gdrive.forget(conn)
    finally:
        conn.close()
    cfg = config.load()
    cfg["google_enabled"] = False
    config.save(cfg)
    print("removed {} exported document(s); credentials deleted from Keychain".format(removed))
    return 0


def cmd_schedule(args: argparse.Namespace) -> int:
    cfg = config.load()
    base_label = launch_label(cfg)
    plist_name = base_label + ".plist"
    target = Path.home() / "Library" / "LaunchAgents" / plist_name
    docs_target = Path.home() / "Library" / "LaunchAgents" / (base_label + ".docs.plist")

    if args.remove:
        for path in (target, docs_target):
            if path.exists():
                subprocess.run(["launchctl", "unload", str(path)], capture_output=True)
                path.unlink()
                print("removed {}".format(path))
        return 0

    hour = int(args.hour)
    minute = int(args.minute)
    # The scheduled job imports only the standard library (no pywebview), so
    # prefer a system interpreter: if it points at the app's virtualenv, the job
    # dies the day that venv is rebuilt or moved. The app itself can still use
    # the venv.
    python = sys.executable or "/usr/bin/python3"
    if ".venv" in python:
        for candidate in (
            "/Library/Developer/CommandLineTools/usr/bin/python3",
            "/usr/local/bin/python3",
            "/opt/homebrew/bin/python3",
        ):
            if Path(candidate).exists():
                python = candidate
                break
    log_dir = config.home() / "logs"
    log_dir.mkdir(parents=True, exist_ok=True)

    plist = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>{label}</string>
  <key>ProgramArguments</key>
  <array>
    <string>{python}</string>
    <string>-m</string>
    <string>canvas_brief</string>
    <string>daily</string>
  </array>
  <key>WorkingDirectory</key><string>{root}</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PYTHONPATH</key><string>{root}</string>
  </dict>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key><integer>{hour}</integer>
    <key>Minute</key><integer>{minute}</integer>
  </dict>
  <key>StandardOutPath</key><string>{logs}/sync.log</string>
  <key>StandardErrorPath</key><string>{logs}/sync.err</string>
</dict>
</plist>
""".format(
        label=base_label,
        python=python,
        root=REPO_ROOT,
        hour=hour,
        minute=minute,
        logs=log_dir,
    )

    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(plist, encoding="utf-8")
    subprocess.run(["launchctl", "unload", str(target)], capture_output=True)
    result = subprocess.run(["launchctl", "load", str(target)], capture_output=True, text=True)
    if result.returncode != 0:
        print("launchctl load failed: {}".format(result.stderr.strip()))
        return 1
    print("scheduled daily at {:02d}:{:02d} -> {}".format(hour, minute, target))

    every = int(getattr(args, "docs_every", 0) or 0)
    if every > 0:
        docs_path = _write_docs_plist(every, python, log_dir, base_label)
        print("rescanning documents every {} min -> {}".format(every, docs_path))
    else:
        if docs_target.exists():
            subprocess.run(["launchctl", "unload", str(docs_target)], capture_output=True)
            docs_target.unlink()
            print("removed document rescan job")
    return 0


# --------------------------------------------------------------------- config


def cmd_config(args: argparse.Namespace) -> int:
    cfg = config.load()

    if args.show or (not args.base_url and not args.docs_dir and not args.clear_docs):
        print(json.dumps({k: v for k, v in cfg.items() if not k.startswith("_")}, indent=2))
        return 0

    if args.base_url:
        cfg["canvas_base_url"] = config.normalize_base_url(args.base_url)
        print("canvas_base_url = {}".format(cfg["canvas_base_url"]))

    if args.docs_dir:
        existing = list(cfg.get("docs_dirs") or [])
        for directory in args.docs_dir:
            resolved = str(Path(directory).expanduser().resolve())
            if resolved not in existing:
                existing.append(resolved)
                print("docs_dirs += {}".format(resolved))
        cfg["docs_dirs"] = existing

    if args.clear_docs:
        cfg["docs_dirs"] = []
        print("docs_dirs cleared")

    config.save(cfg)
    return 0


# ------------------------------------------------------------------------ main


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="canvas-brief",
        description="Local-first daily study briefing from Canvas + your own files.",
    )
    sub = parser.add_subparsers(dest="command")

    doctor = sub.add_parser("doctor", help="check token, URL, network and permissions")
    doctor.set_defaults(func=cmd_doctor)

    sync = sub.add_parser("sync", help="pull Canvas data and scan documents")
    sync.add_argument("--verbose", action="store_true")
    sync.add_argument("--skip-docs", action="store_true", help="don't scan local folders")
    sync.set_defaults(func=cmd_sync)

    daily = sub.add_parser("daily", help="sync then render (used by the scheduler)")
    daily.add_argument("--verbose", action="store_true")
    daily.add_argument("--skip-docs", action="store_true")
    daily.set_defaults(func=cmd_daily)

    brief = sub.add_parser("brief", help="render today's briefing from the local database")
    brief.add_argument("--open", action="store_true", help="open it in the browser")
    brief.add_argument("--output", help="write somewhere other than the default path")
    brief.set_defaults(func=cmd_brief)

    schedule = sub.add_parser("schedule", help="install the daily launchd job")
    schedule.add_argument("--hour", type=int, default=7)
    schedule.add_argument("--minute", type=int, default=30)
    schedule.add_argument(
        "--docs-every",
        type=int,
        default=0,
        metavar="MINUTES",
        help="also rescan document folders every N minutes (0 disables)",
    )
    schedule.add_argument("--remove", action="store_true")
    schedule.set_defaults(func=cmd_schedule)

    rescan = sub.add_parser("rescan", help="rescan local document folders only (no Canvas)")
    rescan.add_argument("--verbose", action="store_true")
    rescan.set_defaults(func=cmd_rescan)

    find = sub.add_parser("find", help="search your indexed documents (offline, read-only)")
    find.add_argument("query", help="words to look for; all must appear")
    find.add_argument("--limit", type=int, default=25)
    find.add_argument("--text", action="store_true", help="show a snippet from the file")
    find.set_defaults(func=cmd_find)

    export_ics = sub.add_parser(
        "export-ics", help="write suggested work sessions to an .ics file (nothing is added to a calendar)"
    )
    export_ics.add_argument("--open", action="store_true", help="also hand the file to the system")
    export_ics.set_defaults(func=cmd_export_ics)

    ingest = sub.add_parser(
        "ingest", help="copy documents out of a synced cloud folder into a local one"
    )
    ingest.add_argument("--source", action="append", help="folder to copy from (repeatable)")
    ingest.add_argument("--dest", help="local folder to copy into (default ~/School)")
    ingest.add_argument("--no-scan", action="store_true", help="copy only, do not rescan")
    ingest.add_argument("--verbose", action="store_true")
    ingest.set_defaults(func=cmd_ingest)

    google_auth = sub.add_parser(
        "google-auth", help="connect Google Drive (exports Docs to text, read-only)"
    )
    google_auth.add_argument("--client-id")
    google_auth.add_argument("--client-secret")
    google_auth.set_defaults(func=cmd_google_auth)

    google_sync = sub.add_parser("google-sync", help="export Google Docs/Sheets/Slides now")
    google_sync.add_argument("--limit", type=int, default=0)
    google_sync.set_defaults(func=cmd_google_sync)

    google_forget = sub.add_parser(
        "google-forget", help="delete exported Google documents and credentials"
    )
    google_forget.set_defaults(func=cmd_google_forget)

    conf = sub.add_parser("config", help="view or change configuration")
    conf.add_argument("--base-url", help="e.g. school.instructure.com")
    conf.add_argument("--docs-dir", action="append", help="folder of course documents (repeatable)")
    conf.add_argument("--clear-docs", action="store_true")
    conf.add_argument("--show", action="store_true")
    conf.set_defaults(func=cmd_config)

    return parser


def main(argv: Optional[List[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if not getattr(args, "func", None):
        parser.print_help()
        return 0
    return int(args.func(args))


if __name__ == "__main__":
    sys.exit(main())
