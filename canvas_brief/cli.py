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
from . import config, drivescan, render, store
from .canvas import Canvas, CanvasError

REPO_ROOT = Path(__file__).resolve().parent.parent
LAUNCH_AGENT_LABEL = "com.canvasbrief.app"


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
    base_url = cfg.get("canvas_base_url")
    token = config.get_token()

    if not base_url:
        print("No Canvas URL configured. Run: canvas-brief config set --base-url <school.instructure.com>")
        return 2
    if not token:
        print("No Canvas token. Run the Keychain command in the README.")
        return 2

    client = Canvas(base_url, token, verbose=args.verbose)
    conn = store.connect()
    store.init(conn)
    run_id = store.start_sync(conn)

    now = datetime.now(timezone.utc)
    start = (now - timedelta(days=30)).date().isoformat()
    end = (now + timedelta(days=90)).date().isoformat()

    counts: Dict[str, int] = {}
    problems: List[str] = []

    try:
        courses = client.courses()
        counts["courses"] = store.upsert_courses(conn, courses)
        print("courses           {}".format(counts["courses"]))

        total_assignments = 0
        for index, course in enumerate(courses, start=1):
            course_id = course.get("id")
            if course_id is None:
                continue
            try:
                assignments = client.assignments(course_id)
                total_assignments += store.upsert_assignments(conn, course_id, assignments)
                print(
                    "  [{}/{}] {:<38} {} assignments".format(
                        index, len(courses), str(course.get("name"))[:38], len(assignments)
                    )
                )
            except CanvasError as exc:
                problems.append("assignments for {}: {}".format(course_id, exc))
        counts["assignments"] = total_assignments

        try:
            items = client.planner_items(start, end)
            counts["planner"] = store.upsert_planner(conn, items)
            print("planner items     {}".format(counts["planner"]))
        except CanvasError as exc:
            problems.append("planner: {}".format(exc))
            print("planner           unavailable ({})".format(exc.status))

        try:
            todo = client.todo()
            counts["todo"] = store.upsert_planner(conn, todo)
        except CanvasError as exc:
            problems.append("todo: {}".format(exc))

        # Canvas' own list of work with nothing submitted is the authoritative
        # "overdue" signal. Everything else past its due date is just history.
        try:
            missing = client.missing_submissions()
            store.clear_missing(conn)
            ids = [item.get("id") for item in missing if isinstance(item, dict)]
            counts["missing"] = store.mark_missing(conn, ids)
            print("missing flagged   {}".format(counts["missing"]))
        except CanvasError as exc:
            problems.append("missing_submissions: {}".format(exc))

        docs_dirs = cfg.get("docs_dirs") or []
        if docs_dirs and not args.skip_docs:
            print("scanning documents (read-only)...")
            docs = drivescan.scan(docs_dirs, store.doc_hashes(conn))
            counts["docs"] = store.upsert_docs(conn, docs)
            print("documents         {}".format(counts["docs"]))

        config.mark_token_registered(cfg)
        cfg["last_sync_at"] = time.time()
        config.save(cfg)
        store.set_meta(conn, "last_sync", now.isoformat())

        store.finish_sync(conn, run_id, "ok", ", ".join("{}={}".format(k, v) for k, v in counts.items()))
    except CanvasError as exc:
        store.finish_sync(conn, run_id, "error", str(exc))
        print("sync failed: {}".format(exc))
        return 1
    finally:
        conn.close()

    if problems:
        print("-" * 46)
        for problem in problems:
            print("warning: {}".format(problem))

    print("-" * 46)
    print("done {}".format(json.dumps(counts, sort_keys=True)))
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


def cmd_daily(args: argparse.Namespace) -> int:
    """Sync then render. This is what the scheduled job runs."""
    code = cmd_sync(args)
    if code != 0:
        return code
    return cmd_brief(argparse.Namespace(output=None, open=False))


def cmd_schedule(args: argparse.Namespace) -> int:
    plist_name = LAUNCH_AGENT_LABEL + ".plist"
    target = Path.home() / "Library" / "LaunchAgents" / plist_name

    if args.remove:
        if target.exists():
            subprocess.run(["launchctl", "unload", str(target)], capture_output=True)
            target.unlink()
            print("removed {}".format(target))
        else:
            print("nothing scheduled")
        return 0

    hour = int(args.hour)
    minute = int(args.minute)
    python = sys.executable or "/usr/bin/python3"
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
        label=LAUNCH_AGENT_LABEL,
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
    schedule.add_argument("--remove", action="store_true")
    schedule.set_defaults(func=cmd_schedule)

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
