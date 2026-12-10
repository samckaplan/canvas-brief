"""View models and actions for the desktop app.

Pure Python on top of the existing store/priority/syncer modules. No HTTP, no
server, no network. The pywebview bridge calls these functions directly and
receives plain JSON-able dicts.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import time
import webbrowser
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional

from . import config, docmatch, ingest, store, syncer
from .priority import classify, hours_until, parse_when, score_item

LOCAL_TZ = datetime.now().astimezone().tzinfo

SESSION_MINUTES = 45
MAX_SUGGESTED_TASKS = 8


# --------------------------------------------------------------------- utils


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _local(value: datetime) -> datetime:
    return value.astimezone(LOCAL_TZ)


def _fmt(due: Optional[datetime]) -> str:
    if due is None:
        return ""
    return _local(due).strftime("%a %d %b · %H:%M")


def _scan_text(scan: Dict[str, Any]) -> Optional[str]:
    moment = scan.get("at")
    if not moment:
        return None
    try:
        local = _local(datetime.fromtimestamp(float(moment), tz=timezone.utc))
    except (TypeError, ValueError, OSError):
        return None
    today = _local(_now()).date()
    if local.date() == today:
        return "today at {}".format(local.strftime("%H:%M"))
    return local.strftime("%d %b, %H:%M")


def _count_docs(path: Path, limit: int = 20000) -> int:
    """Count readable document files under a folder, cheaply.

    Used only for display in Settings. Applies the same extension list *and the
    same skip rules* as drivescan, so the number shown matches what a rescan
    would actually pick up (hidden files, Office lock files and the like are not
    counted).
    """
    from . import docs as docio
    from .drivescan import SKIP_DIRS, SKIP_SUFFIXES, is_cloud_placeholder

    total = 0
    for current, dirnames, filenames in os.walk(str(path)):
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS and not d.startswith(".")]
        for name in filenames:
            if name.startswith("~$") or name.startswith("."):
                continue
            suffix = Path(name).suffix.lower()
            if suffix not in docio.DOC_EXTENSIONS or suffix in SKIP_SUFFIXES:
                continue
            # Count cloud-only items too, so the number matches what a rescan
            # reports (it lists them as "not downloaded", not as missing).
            entry = Path(current) / name
            if not entry.is_file() and not is_cloud_placeholder(entry):
                continue
            total += 1
            if total >= limit:
                return total
    return total


def _last_sync_text(conn: Any) -> Optional[str]:
    raw = store.get_meta(conn, "last_sync")
    if not raw:
        return None
    try:
        moment = datetime.fromisoformat(raw)
    except (TypeError, ValueError):
        return str(raw)
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=timezone.utc)
    local = _local(moment)
    today = _local(_now()).date()
    if local.date() == today:
        return "Today at {}".format(local.strftime("%H:%M"))
    if local.date() == today - timedelta(days=1):
        return "Yesterday at {}".format(local.strftime("%H:%M"))
    return local.strftime("%a %d %b at %H:%M")


def _context(conn: Any) -> Dict[str, Any]:
    courses = [dict(row) for row in store.course_rows(conn)]
    names = {str(c.get("id")): (c.get("name") or "") for c in courses}
    estimates = store.grade_estimates(conn)
    scores: Dict[str, float] = {}
    estimated: set = set()
    for course in courses:
        course_id = str(course.get("id"))
        value = course.get("current_score")
        if isinstance(value, (int, float)):
            scores[course_id] = float(value)
        elif course_id in estimates:
            # Canvas publishes no total for this course; derive one and flag it.
            scores[course_id] = estimates[course_id]["percent"]
            estimated.add(course_id)

    actions = store.get_actions(conn)
    done = store.done_assignment_ids(conn) | {
        key for key, action in actions.items() if action == "done"
    }
    hidden = {key for key, action in actions.items() if action == "hidden"}
    return {
        "courses": courses,
        "names": names,
        "scores": scores,
        "estimated": estimated,
        "estimates": estimates,
        "done": done,
        "hidden": hidden,
    }


def _task(
    row: Dict[str, Any],
    context: Dict[str, Any],
    now: datetime,
) -> Optional[Dict[str, Any]]:
    due = parse_when(row.get("due_at"))
    if due is None:
        return None
    hours = hours_until(due, now)
    if hours is None:
        return None
    course_id = str(row.get("course_id") or "")
    return {
        "id": str(row.get("id")),
        "title": row.get("name") or "Untitled",
        "course": context["names"].get(course_id, ""),
        "course_id": course_id,
        "due": due.isoformat(),
        "due_local": _fmt(due),
        "date": _local(due).date().isoformat(),
        "hours": round(hours, 2),
        "points": row.get("points_possible"),
        "missing": bool(row.get("missing")),
        "url": row.get("html_url") or "",
        "kind": classify("assignment", row.get("name") or ""),
        "course_score": context["scores"].get(course_id),
    }


def _open_tasks(conn: Any, context: Dict[str, Any], now: datetime, days_back: int = 21) -> List[Dict[str, Any]]:
    since = (now - timedelta(days=days_back)).isoformat()
    tasks: List[Dict[str, Any]] = []
    for row in store.assignments_between(conn, since=since):
        record = dict(row)
        identifier = str(record.get("id"))
        if identifier in context["done"] or identifier in context["hidden"]:
            continue
        task = _task(record, context, now)
        if task:
            tasks.append(task)
    tasks.sort(key=lambda item: item["due"])
    return tasks


def _attach_files(tasks: List[Dict[str, Any]], docs: List[Dict[str, Any]]) -> None:
    """Put the student's own files on every task they plausibly belong to.

    Matching happens once per task rather than once per rendered list, so a
    document cannot appear twice with different snippets in the same view.
    """
    if not docs:
        for task in tasks:
            task["files"] = []
        return
    cache: Dict[str, List[Dict[str, Any]]] = {}
    for task in tasks:
        key = task.get("title") or ""
        if key not in cache:
            cache[key] = docmatch.match(docs, key, task.get("course") or "", limit=3)
        task["files"] = cache[key]


# ------------------------------------------------------------------ documents


def search_docs(conn: Any, query: str, limit: int = 25) -> Dict[str, Any]:
    """Search the local document index. Empty query returns nothing, not all."""
    docs = store.doc_search_rows(conn)
    results = docmatch.search(docs, query or "", limit=limit)
    return {
        "query": query or "",
        "indexed": len(docs),
        "results": results,
    }


def reveal_doc(conn: Any, path: str) -> Dict[str, Any]:
    """Show a file in Finder, or open a Google-native file in the browser.

    Only paths we indexed are ever touched. For a ``gdrive://`` pointer there is
    no local file: the real document lives in Drive, so we open its URL in the
    student's browser (already signed in) instead of pretending a file exists.
    """
    from . import native

    if native.is_native_path(path):
        url = native.url_for(path)
        if not url:
            return {"ok": False, "error": "That Drive link is not one we can build."}
        webbrowser.open(url)
        return {"ok": True, "opened": url}

    row = store.doc_by_path(conn, path)
    if not row:
        return {"ok": False, "error": "That file is not in the index any more."}
    target = Path(path)
    if not target.exists():
        return {"ok": False, "error": "That file has moved or been deleted since the last scan."}
    subprocess.run(["open", "-R", str(target)], check=False)
    return {"ok": True}


# ------------------------------------------------------------------ reminders


def reminders(conn: Any, cfg: Dict[str, Any]) -> Dict[str, Any]:
    """The blunt, first thing you see: what you owe, biggest and nearest first.

    Deliberately not the dashboard. This view answers one question — "what do I
    have to do?" — in plain urgency buckets, with no course breakdown, no grades
    and no stats to read past. The first item is singled out as the focus.
    """
    now = _now()
    context = _context(conn)
    tasks = _open_tasks(conn, context, now)
    docs = store.doc_search_rows(conn)
    _attach_files(tasks, docs)

    today = _local(now).date()
    tomorrow = (today + timedelta(days=1)).isoformat()

    def urgency(task: Dict[str, Any]) -> Optional[str]:
        hours = task["hours"]
        if task["missing"] and hours < 0:
            return "late"
        if task["date"] == today.isoformat() and hours >= -12:
            return "today"
        if task["date"] == tomorrow:
            return "tomorrow"
        if hours is not None and 0 <= hours <= 7 * 24:
            return "soon"
        return None

    order = {"late": 0, "today": 1, "tomorrow": 2, "soon": 3}
    items = []
    for task in tasks:
        label = urgency(task)
        if not label:
            continue
        items.append(
            {
                **task,
                "urgency": label,
                "late_by": round(-task["hours"] / 24) if label == "late" else 0,
            }
        )
    items.sort(key=lambda item: (order[item["urgency"]], item["due"]))

    counts: Dict[str, int] = {"late": 0, "today": 0, "tomorrow": 0, "soon": 0}
    for item in items:
        counts[item["urgency"]] += 1

    due_count = counts["late"] + counts["today"]
    if due_count:
        headline = "You have {} thing{} to do right now".format(
            due_count, "" if due_count == 1 else "s"
        )
    elif counts["tomorrow"]:
        headline = "Nothing due today. {} for tomorrow".format(counts["tomorrow"])
    else:
        headline = "You're clear right now"

    return {
        "generated": _local(now).strftime("%A %d %B, %H:%M"),
        "last_sync": _last_sync_text(conn),
        "headline": headline,
        "counts": counts,
        "total": len(items),
        "items": items,
        "focus": items[0] if items else None,
    }


# ----------------------------------------------------------------- dashboard


def dashboard(conn: Any, cfg: Dict[str, Any]) -> Dict[str, Any]:
    now = _now()
    context = _context(conn)
    tasks = _open_tasks(conn, context, now)

    docs = store.doc_search_rows(conn)
    _attach_files(tasks, docs)

    today_local = _local(now).date()
    due_today = [
        task for task in tasks if task["date"] == today_local.isoformat() and task["hours"] >= -12
    ]
    overdue = [task for task in tasks if task["missing"] and task["hours"] < 0]
    missing = [task for task in tasks if task["missing"]]
    upcoming = [task for task in tasks if 0 <= task["hours"] <= 14 * 24][:20]
    this_week = [task for task in tasks if 0 <= task["hours"] <= 7 * 24]

    course_rows = []
    for course in context["courses"]:
        course_id = str(course.get("id"))
        mine = [task for task in tasks if task["course_id"] == course_id]
        estimate = context["estimates"].get(course_id) or {}
        course_rows.append(
            {
                "id": course_id,
                "name": course.get("name") or "Course",
                "score": context["scores"].get(course_id),
                "estimated": course_id in context["estimated"],
                "graded": estimate.get("graded", 0),
                "open": len(mine),
                "missing": len([t for t in mine if t["missing"]]),
                "next": mine[0]["due_local"] if mine else "",
            }
        )
    course_rows.sort(key=lambda item: (-item["missing"], item["name"]))

    return {
        "last_sync": _last_sync_text(conn),
        "generated": _local(now).strftime("%A %d %B, %H:%M"),
        "stats": {
            "due_today": len(due_today),
            "this_week": len(this_week),
            "missing": len(missing),
        },
        "due_today": due_today,
        "overdue": overdue,
        "missing": missing,
        "upcoming": upcoming,
        "courses": course_rows,
        "recommendations": recommend(conn, cfg, limit=3, docs=docs),
        "library": {
            "indexed": len(docs),
            "kinds": docmatch.count_indexed(docs),
            "drive": store.count_google_docs(conn),
        },
    }


# ------------------------------------------------------------- recommendations


def recommend(conn: Any, cfg: Dict[str, Any], limit: int = 3, docs: Optional[List[Dict[str, Any]]] = None) -> List[Dict[str, Any]]:
    """Rank what to do next. Explainable arithmetic, no model, no guessing."""
    now = _now()
    context = _context(conn)
    tasks = _open_tasks(conn, context, now)
    if docs is None:
        docs = store.doc_search_rows(conn)

    scored: List[Dict[str, Any]] = []
    for task in tasks:
        if task["hours"] is not None and task["hours"] > 21 * 24:
            continue
        # Past due with no missing flag means Canvas doesn't consider it owed —
        # usually collected in class. Never let those crowd out real work.
        if task["hours"] is not None and task["hours"] < 0 and not task["missing"]:
            continue
        due = parse_when(task["due"])
        if due is None:
            continue
        result = score_item(
            title=task["title"],
            kind="assignment",
            due=due,
            points_possible=task.get("points"),
            course_score=task.get("course_score"),
            missing=task["missing"],
            now=now,
        )
        reasons = [reason for reason in result["reasons"] if reason]
        if not reasons:
            if task["hours"] < 0:
                reasons = ["past due and not marked done"]
            elif task["hours"] <= 24:
                reasons = ["due within a day"]
            else:
                reasons = ["next deadline in this course"]

        scored.append(
            {
                **task,
                "score": result["score"],
                "work_type": result["work_type"],
                "reason": " · ".join(reasons[:2]),
            }
        )

    scored.sort(key=lambda item: (-float(item["score"]), item["due"]))
    top = scored[:limit]
    _attach_files(top, docs)
    return top


# --------------------------------------------------------------------- planner


def planner(conn: Any, cfg: Dict[str, Any], week_start: Optional[str] = None) -> Dict[str, Any]:
    """One week of deadlines, exams and suggested work sessions."""
    now = _now()
    context = _context(conn)
    tasks = _open_tasks(conn, context, now, days_back=7)

    if week_start:
        try:
            start_date = datetime.fromisoformat(week_start).date()
        except ValueError:
            start_date = _local(now).date()
    else:
        start_date = _local(now).date()
    start_date = start_date - timedelta(days=start_date.weekday())
    end_date = start_date + timedelta(days=7)

    events = [
        task
        for task in tasks
        if start_date.isoformat() <= task["date"] < end_date.isoformat()
    ]

    sessions = [
        session
        for session in store.list_sessions(conn)
        if start_date.isoformat() <= session["start_at"][:10] < end_date.isoformat()
    ]

    days = []
    for offset in range(7):
        day = start_date + timedelta(days=offset)
        day_iso = day.isoformat()
        day_events = [event for event in events if event["date"] == day_iso]
        day_sessions = [item for item in sessions if item["start_at"][:10] == day_iso]
        days.append(
            {
                "date": day_iso,
                "weekday": day.strftime("%a"),
                "day": day.day,
                "month": day.strftime("%b"),
                "is_today": day == _local(now).date(),
                "events": day_events,
                "sessions": [
                    {
                        **item,
                        "time": item["start_at"][11:16],
                    }
                    for item in day_sessions
                ],
            }
        )

    return {
        "start": start_date.isoformat(),
        "end": (end_date - timedelta(days=1)).isoformat(),
        "label": "{} – {}".format(
            start_date.strftime("%d %b"), (end_date - timedelta(days=1)).strftime("%d %b %Y")
        ),
        "prev": (start_date - timedelta(days=7)).isoformat(),
        "next": (start_date + timedelta(days=7)).isoformat(),
        "days": days,
        "session_count": len(sessions),
        "last_sync": _last_sync_text(conn),
    }


# -------------------------------------------------------------------- sessions


def suggest_sessions(conn: Any, cfg: Dict[str, Any]) -> Dict[str, Any]:
    """Propose work sessions before each deadline.

    Local only. Nothing is ever written to Calendar without explicit action.
    """
    now = _now()
    context = _context(conn)
    tasks = _open_tasks(conn, context, now)

    existing = store.list_sessions(conn, include_dismissed=False)
    covered = {str(item["assignment_id"]) for item in existing}
    occupied = [
        (
            parse_when(item["start_at"]),
            parse_when(item["end_at"]),
        )
        for item in existing
    ]
    occupied = [(a, b) for a, b in occupied if a and b]

    candidates = [task for task in tasks if 0 <= task["hours"] <= 10 * 24]
    candidates.sort(key=lambda item: item["due"])

    created = 0
    for task in candidates[:MAX_SUGGESTED_TASKS]:
        if task["id"] in covered:
            continue

        due = parse_when(task["due"])
        if due is None:
            continue
        hours = task["hours"]
        count = 1 if hours <= 24 else 2 if hours <= 72 else 3
        slots = _plan_slots(due, now, count, occupied)
        for start, end in slots:
            store.add_session(
                conn,
                task["id"],
                task["course"],
                task["title"],
                start.isoformat(),
                end.isoformat(),
            )
            occupied.append((start, end))
            created += 1

    return {"created": created, "total": len(store.list_sessions(conn))}


def _plan_slots(
    due: datetime,
    now: datetime,
    count: int,
    occupied: List[Any],
) -> List[Any]:
    """Pick `count` free 45-minute evening slots between now and the deadline."""
    slots: List[Any] = []
    due_local = _local(due)
    cursor = _local(now)
    earliest = cursor + timedelta(minutes=30)

    day = cursor.date()
    last_day = due_local.date()
    if last_day < day:
        return slots

    while len(slots) < count and day <= last_day:
        for hour in (16, 17, 18, 19, 20):
            start = datetime.combine(day, datetime.min.time(), tzinfo=LOCAL_TZ).replace(hour=hour)
            if start < earliest:
                continue
            end = start + timedelta(minutes=SESSION_MINUTES)
            if end > due_local:
                continue
            if any(_overlaps(start, end, a, b) for a, b in occupied):
                continue
            slots.append((start, end))
            break
        day = day + timedelta(days=1)
        if day > last_day and not slots:
            break
    return slots


def _overlaps(start_a: datetime, end_a: datetime, start_b: datetime, end_b: datetime) -> bool:
    return start_a < end_b and start_b < end_a


def move_session(conn: Any, session_id: int, new_start: str) -> Dict[str, Any]:
    start = parse_when(new_start)
    if start is None:
        raise ValueError("Invalid start time")
    end = start + timedelta(minutes=SESSION_MINUTES)
    store.update_session(conn, int(session_id), start.isoformat(), end.isoformat())
    return {"ok": True}


def dismiss_session(conn: Any, session_id: int) -> Dict[str, Any]:
    store.set_session_status(conn, int(session_id), "dismissed")
    return {"ok": True}


def export_sessions(conn: Any, cfg: Dict[str, Any], open_file: bool = False) -> Dict[str, Any]:
    """Write the suggested work sessions to an .ics file.

    The app never writes to Calendar itself. This is the deliberate, explicit
    path the student takes when they *want* the sessions in their calendar;
    everything else about sessions stays local.
    """
    from . import ics

    sessions = store.list_sessions(conn)
    if not sessions:
        return {"ok": False, "error": "No work sessions to export yet. Suggest some first."}
    document = ics.build(sessions)
    target = config.home() / "Canvas-Brief-sessions.ics"
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(document, encoding="utf-8")
    except OSError as exc:
        return {"ok": False, "error": str(exc)}
    if open_file:
        # Hand it to the system so the student can import with one click. No
        # calendar is modified without that confirmation.
        subprocess.run(["open", str(target)], check=False)
    return {"ok": True, "path": str(target), "count": len(sessions)}


# --------------------------------------------------------------------- actions


def set_action(conn: Any, assignment_id: str, action: str) -> Dict[str, Any]:
    if action == "clear":
        store.clear_action(conn, assignment_id)
    else:
        store.set_action(conn, assignment_id, action)
    return {"ok": True}


# -------------------------------------------------------------------- settings


def settings(conn: Any, cfg: Dict[str, Any]) -> Dict[str, Any]:
    token = config.get_token()
    age = config.token_age_days(cfg)
    data_files = []
    for label, path in (
        ("Database", config.db_path()),
        ("Settings", config.config_path()),
        ("Briefing page", config.brief_path()),
        ("Logs", config.home() / "logs"),
    ):
        data_files.append(
            {
                "label": label,
                "path": str(path),
                "exists": Path(path).exists(),
                "size": _size_text(path),
            }
        )

    docs_dirs = [str(item) for item in (cfg.get("docs_dirs") or [])]
    dir_details = []
    for item in docs_dirs:
        path = Path(item)
        exists = path.is_dir()
        count = 0
        if exists:
            try:
                count = _count_docs(path)
            except OSError:
                count = 0
        dir_details.append({"path": item, "exists": exists, "count": count})

    scan = store.get_meta(conn, "docs_scan") or {}
    indexed_docs = store.doc_search_rows(conn)

    return {
        "canvas_url": cfg.get("canvas_base_url") or "",
        "docs_dirs": docs_dirs,
        "docs": dir_details,
        "indexed": len(indexed_docs),
        "indexed_kinds": docmatch.count_indexed(indexed_docs),
        "drive_links": store.count_google_docs(conn),
        "drive": drive_status(conn, cfg),
        "recovered": store.last_recovery(),
        "docs_rescan_minutes": int(cfg.get("docs_rescan_minutes", 0)),
        "last_scan": _scan_text(scan),
        "scan_new": int(scan.get("new", 0)),
        "scan_changed": int(scan.get("changed", 0)),
        "scan_errors": int(scan.get("errors", 0)),
        "scan_cloud": int(scan.get("cloud_only", 0)),
        "google": google_status(conn, cfg),
        "schedule_hour": int(cfg.get("schedule_hour", 7)),
        "schedule_minute": int(cfg.get("schedule_minute", 30)),
        "notify": bool(cfg.get("notify", True)),
        "token_present": bool(token),
        "token_age": age,
        "token_expiring": age is not None and age >= 25,
        "counts": store.counts(conn),
        "data": data_files,
        "home": str(config.home()),
        "last_sync": _last_sync_text(conn),
    }


def save_settings(conn: Any, cfg: Dict[str, Any], payload: Dict[str, Any]) -> Dict[str, Any]:
    if "canvas_url" in payload:
        cfg["canvas_base_url"] = config.normalize_base_url(payload.get("canvas_url") or "")
    if "docs_dirs" in payload:
        cleaned = []
        for item in payload.get("docs_dirs") or []:
            path = Path(str(item)).expanduser()
            if path.is_dir():
                cleaned.append(str(path))
        cfg["docs_dirs"] = cleaned
    if "notify" in payload:
        cfg["notify"] = bool(payload["notify"])
    if "docs_rescan_minutes" in payload:
        try:
            minutes = int(payload["docs_rescan_minutes"])
        except (TypeError, ValueError):
            minutes = 0
        cfg["docs_rescan_minutes"] = max(0, min(24 * 60, minutes))
    if "google_enabled" in payload:
        cfg["google_enabled"] = bool(payload["google_enabled"])
    if "google_max_files" in payload:
        try:
            limit = int(payload["google_max_files"])
        except (TypeError, ValueError):
            limit = 2000
        cfg["google_max_files"] = max(0, min(20000, limit))
    if "schedule_hour" in payload:
        try:
            cfg["schedule_hour"] = max(0, min(23, int(payload["schedule_hour"])))
        except (TypeError, ValueError):
            pass
    if "schedule_minute" in payload:
        try:
            cfg["schedule_minute"] = max(0, min(59, int(payload["schedule_minute"])))
        except (TypeError, ValueError):
            pass
    config.save(cfg)
    return {"ok": True}


def rescan_docs(conn: Any, cfg: Dict[str, Any]) -> Dict[str, Any]:
    """Rescan local folders from the app. Canvas is not contacted."""
    if not (cfg.get("docs_dirs") or []):
        return {"ok": False, "error": "No document folders configured yet."}
    try:
        report = syncer.scan_documents(conn, cfg)
    except Exception as exc:  # noqa: BLE001 - report filesystem errors to the UI
        return {"ok": False, "error": str(exc)}
    return {
        "ok": True,
        "scanned": report["scanned"],
        "new": len(report["new"]),
        "changed": len(report["changed"]),
        "removed": len(report["removed"]),
        "cloud_only": len(report.get("cloud_only") or []),
        "errors": report.get("errors") or [],
        "new_files": [Path(p).name for p in report["new"]][:20],
        "changed_files": [Path(p).name for p in report["changed"]][:20],
    }


def ingest_documents(conn: Any, cfg: Dict[str, Any]) -> Dict[str, Any]:
    """Pull new uploads from the cloud folder into the local one, then rescan.

    This is the app-side counterpart of the ``ingest`` command. It matters
    because the *launchd* job cannot read ``~/Library/CloudStorage`` — macOS
    refuses it — but the app runs in the user's own session, where the Drive
    mount is readable. So opening the app (or pressing Refresh) is what actually
    pulls newly uploaded PDFs, DOCX, etc. into ``~/School``, where the scheduler
    can then keep them indexed.

    It also indexes the Google-native files (Docs/Sheets/Slides) as *links*, so
    the briefing can point at the real document in Drive. Those are never
    downloaded: the stub on disk carries the document id, and the student opens
    the live document in their browser.
    """
    sources = [str(s) for s in (cfg.get("ingest_from") or [])]
    dest = cfg.get("ingest_to")
    if not sources:
        return {
            "ok": False,
            "skipped": True,
            "reason": "no Drive folder configured",
            "mounted": False,
            "reachable": [],
        }

    # A FileProvider mount can take a few seconds to come up after login. Treat
    # "none of the roots exist yet" as "not ready", not as "empty Drive", so the
    # caller can retry rather than concluding there is nothing there.
    reachable = [r for r in sources if Path(r).is_dir()]
    if not reachable:
        return {
            "ok": False,
            "ready": False,
            "mounted": False,
            "reason": "Drive is not mounted yet",
            "sources": sources,
            "links": 0,
        }

    # 1. Google-native files -> links (always current, nothing downloaded).
    links = index_drive_links(conn, cfg)

    # A mount can exist but not be populated yet while Drive is still starting.
    # Reporting "0 files" then would be wrong and would wipe the good status, so
    # treat "was populated, now empty" as "not ready" and let the caller retry.
    known = store.count_google_docs(conn)
    if links == 0 and known > 0:
        return {
            "ok": False,
            "ready": False,
            "mounted": True,
            "reason": "Drive has no files yet — it may still be starting",
            "links": known,
        }

    # 2. Everything else -> a local copy, when a destination is configured.
    copied = 0
    failed = 0
    skipped_cloud = 0
    skipped_same = 0
    error = ""
    if dest:
        try:
            result = ingest.copy_documents(
                sources, str(dest), max_files=int(cfg.get("google_max_files") or 2000)
            )
            copied = result.get("copied", 0)
            failed = len(result.get("failed") or [])
            skipped_cloud = result.get("cloud_only", 0)
            skipped_same = result.get("unchanged", 0)
        except Exception as exc:  # noqa: BLE001
            error = str(exc)

    scan = rescan_docs(conn, cfg) if (cfg.get("docs_dirs") or []) else {}

    # Remember the outcome so the UI can show "Drive synced 12:03 · 1,179 links"
    # without doing the work again just to display it.
    store.set_meta(
        conn,
        "drive_sync",
        {
            "at": time.time(),
            "links": links,
            "copied": copied,
            "reachable": reachable,
            "ok": not error,
        },
    )

    return {
        "ok": not error,
        "error": error or None,
        "ready": True,
        "mounted": True,
        "copied": copied,
        "skipped_same": skipped_same,
        "skipped_cloud": skipped_cloud,
        "failed": failed,
        "links": links,
        "scanned": scan.get("scanned"),
        "new": scan.get("new"),
        "at": time.time(),
    }


def drive_status(conn: Any, cfg: Dict[str, Any]) -> Dict[str, Any]:
    """What the last Drive sync did, and whether Drive is reachable right now."""
    sources = [str(s) for s in (cfg.get("ingest_from") or [])]
    meta = store.get_meta(conn, "drive_sync") or {}
    reachable = [r for r in sources if Path(r).is_dir()]
    return {
        "configured": bool(sources),
        "mounted": bool(reachable),
        "reachable": reachable,
        "links": store.count_google_docs(conn),
        "last_at": meta.get("at"),
        "last_links": meta.get("links"),
        "last_copied": meta.get("copied"),
        "last_text": _scan_text({"at": meta.get("at")}) if meta.get("at") else None,
    }


def index_drive_links(conn: Any, cfg: Dict[str, Any]) -> int:
    """Index Google-native files (Docs/Sheets/Slides) as openable Drive links.

    Reads only the tiny stub each file sits behind, so this is instant and needs
    no network. Returns how many links are now indexed.
    """
    from . import native

    roots = [str(s) for s in (cfg.get("ingest_from") or [])]
    if not roots:
        return 0
    documents = native.scan(roots)
    if documents:
        store.upsert_docs(conn, documents)
    return len(documents)


def google_status(conn: Any, cfg: Dict[str, Any]) -> Dict[str, Any]:
    from . import gdrive

    last = store.get_meta(conn, "google_sync") or {}
    return {
        "connected": gdrive.connected(),
        "enabled": bool(cfg.get("google_enabled")),
        "max_files": int(cfg.get("google_max_files") or 2000),
        "exported": store.count_google_docs(conn),
        "last_at": _scan_text({"at": last.get("at")}) if last.get("at") else None,
        "last_total": int(last.get("total", 0)),
        "last_exported": int(last.get("exported", 0)),
        "last_failed": int(last.get("failed", 0)),
    }


def google_begin(client_id: str, client_secret: str) -> Dict[str, Any]:
    """Start the device flow. Returns the code and URL for the user to visit."""
    from . import gdrive

    client_id = (client_id or "").strip()
    client_secret = (client_secret or "").strip()
    if not client_id or not client_secret:
        return {"ok": False, "error": "Paste your Google OAuth client id and secret first."}
    try:
        device = gdrive.request_device_code(client_id)
    except gdrive.GoogleError as exc:
        return {"ok": False, "error": str(exc)}
    return {
        "ok": True,
        "device_code": device.get("device_code", ""),
        "user_code": device.get("user_code", ""),
        "url": device.get("verification_url") or device.get("verification_uri") or "https://google.com/device",
        "interval": int(device.get("interval") or 5),
        "expires_in": int(device.get("expires_in") or 1800),
    }


def google_finish(
    client_id: str,
    client_secret: str,
    device_code: str,
    interval: int = 5,
    expires_in: int = 1800,
) -> Dict[str, Any]:
    """Wait for approval, then store the credentials in the Keychain."""
    from . import gdrive

    try:
        payload = gdrive.poll_for_token(
            (client_id or "").strip(),
            (client_secret or "").strip(),
            device_code,
            interval=interval,
            expires_in=expires_in,
        )
    except gdrive.GoogleError as exc:
        return {"ok": False, "error": str(exc)}

    refresh = payload.get("refresh_token")
    if not refresh:
        return {"ok": False, "error": "Google returned no refresh token. Try connecting again."}
    try:
        gdrive.save_credentials(
            {
                "client_id": (client_id or "").strip(),
                "client_secret": (client_secret or "").strip(),
                "refresh_token": refresh,
            }
        )
    except gdrive.GoogleError as exc:
        return {"ok": False, "error": str(exc)}

    cfg = config.load()
    cfg["google_enabled"] = True
    config.save(cfg)
    return {"ok": True}


def google_sync_now(conn: Any, cfg: Dict[str, Any]) -> Dict[str, Any]:
    from . import gdrive

    if not gdrive.connected():
        return {"ok": False, "error": "Not connected to Google."}
    try:
        result = gdrive.sync(conn, cfg)
    except gdrive.GoogleError as exc:
        return {"ok": False, "error": str(exc)}
    return {
        "ok": True,
        "total": result["total"],
        "exported": result["exported"],
        "unchanged": result["unchanged"],
        "failed": len(result["failed"]),
    }


def google_disconnect(conn: Any, cfg: Dict[str, Any]) -> Dict[str, Any]:
    from . import gdrive

    removed = gdrive.forget(conn)
    cfg["google_enabled"] = False
    config.save(cfg)
    return {"ok": True, "removed": removed}


def apply_schedule(conn: Any, cfg: Dict[str, Any]) -> Dict[str, Any]:
    """Rewrite the launchd plists. This is the only thing that touches the scheduler."""
    from . import cli

    try:
        code = cli.cmd_schedule(
            argparse.Namespace(
                hour=int(cfg.get("schedule_hour", 7)),
                minute=int(cfg.get("schedule_minute", 30)),
                docs_every=int(cfg.get("docs_rescan_minutes", 0)),
                remove=False,
            )
        )
    except Exception as exc:  # noqa: BLE001 - surface any failure to the UI
        return {"ok": False, "error": str(exc)}
    return {"ok": code == 0}


def save_token(token: str) -> Dict[str, Any]:
    """Store a Canvas token in the login Keychain.

    This runs as you, on your machine. The token is passed to `security` on
    stdin-free argv and never written to disk by this app.
    """
    token = (token or "").strip()
    if not token:
        return {"ok": False, "error": "Empty token"}
    try:
        subprocess.run(
            [
                "security",
                "add-generic-password",
                "-a",
                os.environ.get("USER", ""),
                "-s",
                config.KEYCHAIN_SERVICE,
                "-w",
                token,
                "-U",
            ],
            check=True,
            capture_output=True,
            timeout=20,
        )
    except (subprocess.CalledProcessError, OSError, subprocess.SubprocessError) as exc:
        return {"ok": False, "error": str(exc)}
    return {"ok": True}


# ------------------------------------------------------------------------ data


def delete_data(conn: Any, cfg: Dict[str, Any], scope: str = "synced") -> Dict[str, Any]:
    """Erase locally stored data. The Keychain token is never touched here."""
    removed: List[str] = []

    if scope == "synced":
        store.clear_synced_data(conn)
        removed.append("Canvas data")
    elif scope == "all":
        store.clear_synced_data(conn)
        try:
            config.db_path().unlink(missing_ok=True)
            removed.append("Database")
        except OSError:
            pass
        try:
            config.config_path().unlink(missing_ok=True)
            removed.append("Settings")
        except OSError:
            pass
        logs = config.home() / "logs"
        if logs.exists():
            shutil.rmtree(logs, ignore_errors=True)
            removed.append("Logs")

    brief = config.brief_path()
    if brief.exists():
        try:
            brief.unlink()
            removed.append("Briefing page")
        except OSError:
            pass

    # Recreate schema when the app keeps running.
    store.init(conn)
    return {"ok": True, "removed": removed}


def _size_text(path: Path) -> str:
    try:
        if path.is_file():
            size = path.stat().st_size
        elif path.is_dir():
            size = sum(
                item.stat().st_size
                for item in path.rglob("*")
                if item.is_file()
            )
        else:
            return "—"
    except OSError:
        return "—"
    for unit in ("B", "KB", "MB", "GB"):
        if size < 1024:
            return "{:.0f} {}".format(size, unit)
        size /= 1024.0
    return "{:.1f} TB".format(size)


# ----------------------------------------------------------------------- misc


# Hosts we will open for the Google device sign-in, and nothing else.
GOOGLE_SIGNIN_HOSTS = {"google.com", "www.google.com", "accounts.google.com"}


def allowed_url(url: str, cfg: Dict[str, Any]) -> bool:
    """Only open links that belong to this Canvas instance, or Google's sign-in.

    The window never navigates itself; this gate exists so that if a Canvas page
    ever contained a hostile link, clicking it here cannot be turned into an
    open-anything primitive.
    """
    from urllib.parse import urlparse

    try:
        parsed = urlparse(url)
    except ValueError:
        return False
    if parsed.scheme not in ("http", "https"):
        return False
    host = (parsed.netloc or "").lower()
    if not host:
        return False
    if host in GOOGLE_SIGNIN_HOSTS:
        return True
    base = urlparse(cfg.get("canvas_base_url") or "").netloc.lower()
    if base and host == base:
        return True
    return host.endswith(".instructure.com")


def open_url(url: str, cfg: Dict[str, Any]) -> Dict[str, Any]:
    if not allowed_url(url, cfg):
        return {"ok": False, "error": "Refused to open a non-Canvas link."}
    webbrowser.open(url)
    return {"ok": True}


def refresh(conn: Any, cfg: Dict[str, Any], skip_docs: bool = False) -> Dict[str, Any]:
    result = syncer.run(conn, cfg, skip_docs=skip_docs)
    if cfg.get("notify", True):
        _notify(
            "Canvas brief updated",
            "{} courses · {} assignments".format(
                result["counts"].get("courses", 0), result["counts"].get("assignments", 0)
            ),
        )
    return result


def _notify(title: str, message: str) -> None:
    """A local macOS notification. No network involved."""
    script = 'display notification {} with title {}'.format(
        json.dumps(message), json.dumps(title)
    )
    try:
        subprocess.run(["osascript", "-e", script], capture_output=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        pass
