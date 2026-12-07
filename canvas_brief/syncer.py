from __future__ import annotations

import os
import time
from datetime import datetime, timedelta, timezone
from typing import Any, Callable, Dict, List, Optional

from . import config, drivescan, store
from .canvas import Canvas, CanvasError


class SyncError(Exception):
    pass


def scan_documents(
    conn: Any,
    cfg: Dict[str, Any],
    note: Optional[Callable[[str], None]] = None,
) -> Dict[str, Any]:
    """Rescan the configured folders and report what actually changed.

    Unchanged files are re-hashed (cheap: sequential read) but their extracted
    text is kept from the last run, so scanning a large folder repeatedly does
    not re-parse every PDF. A file counts as changed only when its sha256 moves,
    which ignores pure mtime churn from the sync client.

    Returns lists, not counts, so the caller can show *which* files are new.
    """
    note = note or (lambda message: None)
    dirs = [d for d in (cfg.get("docs_dirs") or []) if d]
    if not dirs:
        return {"scanned": 0, "new": [], "changed": [], "removed": [], "dirs": []}

    note("Scanning documents (read-only)...")
    index = store.doc_index(conn)
    errors: List[str] = []
    cloud_only: List[str] = []
    roots_ok: List[str] = []
    documents = drivescan.scan(
        dirs, index, errors=errors, cloud_only=cloud_only, roots_ok=roots_ok
    )
    seen = {doc["path"] for doc in documents}

    new_files = [doc["path"] for doc in documents if doc["path"] not in index]
    changed_files = [
        doc["path"]
        for doc in documents
        if doc["path"] in index and index[doc["path"]].get("sha256") != doc["sha256"]
    ]

    # Prune only inside folders we fully read this time. A folder we could not
    # read (denied by macOS privacy, unmounted cloud drive, network hiccup)
    # looks exactly like one whose files were all deleted, and a cloud-only file
    # exists in Drive even though it is not on this disk. Neither may be
    # mistaken for a deletion.
    removed = store.prune_docs(
        conn,
        seen | set(cloud_only),
        scope_prefixes=[os.path.join(root, "") for root in roots_ok],
    )
    store.upsert_docs(conn, documents)

    if cloud_only:
        note("Documents: {} file(s) not downloaded from Drive yet".format(len(cloud_only)))

    report = {
        "scanned": len(documents),
        "new": sorted(new_files),
        "changed": sorted(changed_files),
        "removed": sorted(removed),
        "cloud_only": sorted(cloud_only),
        "dirs": dirs,
        "errors": errors,
    }
    # Remember the outcome so Settings can show "last scan" without rescanning.
    store.set_meta(
        conn,
        "docs_scan",
        {
            "at": time.time(),
            "scanned": report["scanned"],
            "new": len(report["new"]),
            "changed": len(report["changed"]),
            "removed": len(report["removed"]),
            "cloud_only": len(cloud_only),
            "errors": len(errors),
            "error_detail": errors[:3],
        },
    )
    return report


def run(
    conn: Any,
    cfg: Dict[str, Any],
    verbose: bool = False,
    skip_docs: bool = False,
    progress: Optional[Callable[[str], None]] = None,
) -> Dict[str, Any]:
    """Pull Canvas data and scan local documents.

    Shared by the CLI (`canvas-brief sync`), the launchd job (`daily`) and the
    desktop app's Refresh button, so there is exactly one sync implementation.

    Every Canvas call is a GET. Nothing is written back to Canvas.
    """
    base_url = cfg.get("canvas_base_url") or ""
    token = config.get_token()

    if not base_url:
        raise SyncError("No Canvas URL configured. Set it in Settings.")
    if not token:
        raise SyncError("No Canvas token found in Keychain.")

    def note(message: str) -> None:
        if progress:
            progress(message)
        if verbose:
            print(message)

    client = Canvas(base_url, token, verbose=verbose)
    now = datetime.now(timezone.utc)
    start = (now - timedelta(days=30)).date().isoformat()
    end = (now + timedelta(days=120)).date().isoformat()

    counts: Dict[str, int] = {}
    problems: List[str] = []
    run_id = store.start_sync(conn)

    try:
        note("Fetching courses...")
        courses = client.courses()
        counts["courses"] = store.upsert_courses(conn, courses)

        total = 0
        for index, course in enumerate(courses, start=1):
            course_id = course.get("id")
            if course_id is None:
                continue
            note(
                "Assignments {}/{}: {}".format(
                    index, len(courses), str(course.get("name"))[:40]
                )
            )
            try:
                assignments = client.assignments(course_id)
                total += store.upsert_assignments(conn, course_id, assignments)
            except CanvasError as exc:
                problems.append("assignments for {}: {}".format(course_id, exc))
        counts["assignments"] = total

        note("Fetching planner...")
        try:
            items = client.planner_items(start, end)
            counts["planner"] = store.upsert_planner(conn, items)
        except CanvasError as exc:
            problems.append("planner: {}".format(exc))

        note("Fetching to-do list...")
        try:
            counts["todo"] = store.upsert_planner(conn, client.todo())
        except CanvasError as exc:
            problems.append("todo: {}".format(exc))

        # Canvas' own missing list is the authority on what you actually owe.
        note("Checking missing work...")
        try:
            missing = client.missing_submissions()
            store.clear_missing(conn)
            counts["missing"] = store.mark_missing(
                conn, [item.get("id") for item in missing if isinstance(item, dict)]
            )
        except CanvasError as exc:
            problems.append("missing_submissions: {}".format(exc))

        docs_dirs = cfg.get("docs_dirs") or []
        if docs_dirs and not skip_docs:
            report = scan_documents(conn, cfg, note)
            counts["docs"] = report["scanned"]
            counts["docs_new"] = len(report["new"])
            counts["docs_changed"] = len(report["changed"])
            counts["docs_removed"] = len(report["removed"])
            # A folder that could not be read is a real problem: it means part
            # of the library is invisible. Surface it instead of reporting a
            # clean sync.
            for detail in report.get("errors") or []:
                problems.append("documents: {}".format(detail))

        # Google Docs are not files, so they never appear in a folder scan. If
        # the user connected Drive, export them here. Failures are recorded as
        # problems rather than aborting the whole sync.
        if cfg.get("google_enabled") and not skip_docs:
            from . import gdrive

            if gdrive.connected():
                note("Exporting Google Docs, Sheets and Slides...")
                try:
                    result = gdrive.sync(conn, cfg, progress=note)
                    counts["google_total"] = result["total"]
                    counts["google_exported"] = result["exported"]
                    for message in result["failed"][:3]:
                        problems.append("google: {}".format(message))
                except gdrive.GoogleError as exc:
                    problems.append("google: {}".format(exc))
            else:
                problems.append("google: enabled but not connected")

        config.mark_token_registered(cfg)
        cfg["last_sync_at"] = time.time()
        config.save(cfg)
        store.set_meta(conn, "last_sync", now.isoformat())

        store.finish_sync(conn, run_id, "ok", str(counts))
        return {
            "ok": True,
            "counts": counts,
            "problems": problems,
            "finished_at": now.isoformat(),
            "rate_remaining": client.rate_remaining,
        }
    except CanvasError as exc:
        store.finish_sync(conn, run_id, "error", str(exc))
        raise SyncError(str(exc))
    except Exception as exc:
        store.finish_sync(conn, run_id, "error", "{}: {}".format(type(exc).__name__, exc))
        raise
