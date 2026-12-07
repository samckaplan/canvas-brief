from __future__ import annotations

import json
import sqlite3
import time
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional

from .priority import parse_when

SCHEMA = """
CREATE TABLE IF NOT EXISTS courses (
    id TEXT PRIMARY KEY,
    name TEXT,
    course_code TEXT,
    workflow_state TEXT,
    current_score REAL,
    current_grade TEXT,
    term TEXT,
    raw_json TEXT,
    updated_at REAL
);

CREATE TABLE IF NOT EXISTS assignments (
    id TEXT PRIMARY KEY,
    course_id TEXT,
    name TEXT,
    due_at TEXT,
    points_possible REAL,
    assignment_group_id TEXT,
    html_url TEXT,
    submission_types TEXT,
    has_submitted INTEGER,
    missing INTEGER,
    graded INTEGER,
    score REAL,
    updated_at REAL
);
CREATE INDEX IF NOT EXISTS idx_assignments_course ON assignments(course_id);
CREATE INDEX IF NOT EXISTS idx_assignments_due ON assignments(due_at);

CREATE TABLE IF NOT EXISTS planner (
    id TEXT PRIMARY KEY,
    course_id TEXT,
    plannable_type TEXT,
    plannable_id TEXT,
    title TEXT,
    due_at TEXT,
    html_url TEXT,
    raw_json TEXT,
    updated_at REAL
);
CREATE INDEX IF NOT EXISTS idx_planner_due ON planner(due_at);

CREATE TABLE IF NOT EXISTS docs (
    path TEXT PRIMARY KEY,
    title TEXT,
    mtime REAL,
    size INTEGER,
    sha256 TEXT,
    excerpt TEXT,
    signals TEXT,
    updated_at REAL
);

CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT
);

CREATE TABLE IF NOT EXISTS sync_runs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    started_at REAL,
    finished_at REAL,
    status TEXT,
    detail TEXT
);

-- Marked done or hidden by you in the app. Canvas is never modified.
CREATE TABLE IF NOT EXISTS user_actions (
    assignment_id TEXT PRIMARY KEY,
    action TEXT NOT NULL,
    created_at REAL NOT NULL
);

-- Suggested work sessions. Local only; never written to your real calendar.
CREATE TABLE IF NOT EXISTS work_sessions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    assignment_id TEXT,
    course TEXT,
    title TEXT,
    start_at TEXT NOT NULL,
    end_at TEXT NOT NULL,
    status TEXT DEFAULT 'suggested',
    created_at REAL
);
CREATE INDEX IF NOT EXISTS idx_sessions_start ON work_sessions(start_at);
"""


def _open(target: Path) -> sqlite3.Connection:
    conn = sqlite3.connect(str(target), timeout=5.0)
    conn.row_factory = sqlite3.Row
    # WAL lets the app read while the scheduled job writes. busy_timeout makes a
    # competing writer wait instead of failing with "database is locked".
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute("PRAGMA busy_timeout=5000;")
    conn.execute("PRAGMA foreign_keys=ON;")
    return conn


def _quarantine(target: Path) -> Optional[str]:
    """Move a corrupt database aside so a fresh one can be created.

    The bytes are preserved (renamed, never deleted): a corrupt file is already
    unusable, but it is still the user's data and might be salvageable by hand.
    The -wal and -shm sidecars must move with it or SQLite will try to replay a
    journal that does not belong to the new file.
    """
    stamp = time.strftime("%Y%m%d-%H%M%S")
    salvaged = target.with_name("{}.corrupt-{}".format(target.name, stamp))
    # Two recoveries in the same second must not overwrite each other.
    counter = 1
    while salvaged.exists():
        salvaged = target.with_name("{}.corrupt-{}-{}".format(target.name, stamp, counter))
        counter += 1
    try:
        target.rename(salvaged)
    except OSError:
        return None
    for suffix in ("-wal", "-shm"):
        sidecar = Path(str(target) + suffix)
        if sidecar.exists():
            try:
                sidecar.rename(str(salvaged) + suffix)
            except OSError:
                pass
    return str(salvaged)


# Set when connect() had to quarantine a corrupt database, so the UI can say so.
_last_recovery: Optional[str] = None


def last_recovery() -> Optional[str]:
    """Path of a corrupt database moved aside during connect(), if any."""
    return _last_recovery


def connect(path: Optional[Path] = None) -> sqlite3.Connection:
    from .config import db_path

    global _last_recovery
    target = path or db_path()
    target.parent.mkdir(parents=True, exist_ok=True)
    _last_recovery = None
    try:
        return _open(target)
    except sqlite3.DatabaseError:
        # The file is not a usable database (truncated, overwritten, half a
        # write). Rather than crash every command, move it aside and start over.
        salvaged = _quarantine(target)
        if salvaged is None:
            raise
        _last_recovery = salvaged
        return _open(target)


def init(conn: sqlite3.Connection) -> None:
    conn.executescript(SCHEMA)
    conn.commit()


# ------------------------------------------------------------------- courses


def upsert_courses(conn: sqlite3.Connection, courses: Iterable[Dict[str, Any]]) -> int:
    rows = []
    now = time.time()
    for course in courses:
        if not isinstance(course, dict):
            continue
        enrollment = _current_enrollment(course)
        rows.append(
            (
                str(course.get("id")),
                course.get("name") or course.get("course_code") or "",
                course.get("course_code") or "",
                course.get("workflow_state") or "",
                _as_float(enrollment.get("computed_current_score")),
                enrollment.get("computed_current_grade") or "",
                (course.get("term") or {}).get("name", "") if isinstance(course.get("term"), dict) else "",
                json.dumps(course),
                now,
            )
        )
    if not rows:
        return 0
    conn.executemany(
        """
        INSERT INTO courses (id, name, course_code, workflow_state, current_score,
                             current_grade, term, raw_json, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name=excluded.name,
            course_code=excluded.course_code,
            workflow_state=excluded.workflow_state,
            current_score=excluded.current_score,
            current_grade=excluded.current_grade,
            term=excluded.term,
            raw_json=excluded.raw_json,
            updated_at=excluded.updated_at
        """,
        rows,
    )
    conn.commit()
    return len(rows)


# --------------------------------------------------------------- assignments


def upsert_assignments(
    conn: sqlite3.Connection, course_id: Any, assignments: Iterable[Dict[str, Any]]
) -> int:
    rows = []
    now = time.time()
    for item in assignments:
        if not isinstance(item, dict) or item.get("id") is None:
            continue
        submission = item.get("submission") if isinstance(item.get("submission"), dict) else {}
        rows.append(
            (
                str(item.get("id")),
                str(course_id),
                item.get("name") or "",
                item.get("due_at") or "",
                _as_float(item.get("points_possible")),
                str(item.get("assignment_group_id") or ""),
                item.get("html_url") or "",
                json.dumps(item.get("submission_types") or []),
                1 if submission.get("submitted_at") else 0,
                1 if submission.get("missing") else 0,
                1 if submission.get("graded_at") else 0,
                _as_float(submission.get("score")),
                now,
            )
        )
    if not rows:
        return 0
    conn.executemany(
        """
        INSERT INTO assignments (id, course_id, name, due_at, points_possible,
                                 assignment_group_id, html_url, submission_types,
                                 has_submitted, missing, graded, score, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name=excluded.name,
            due_at=excluded.due_at,
            points_possible=excluded.points_possible,
            html_url=excluded.html_url,
            submission_types=excluded.submission_types,
            has_submitted=excluded.has_submitted,
            missing=excluded.missing,
            graded=excluded.graded,
            score=excluded.score,
            updated_at=excluded.updated_at
        """,
        rows,
    )
    conn.commit()
    return len(rows)


# ------------------------------------------------------------------- planner


def upsert_planner(conn: sqlite3.Connection, items: Iterable[Dict[str, Any]]) -> int:
    rows = []
    now = time.time()
    for item in items:
        if not isinstance(item, dict):
            continue
        plannable = item.get("plannable") if isinstance(item.get("plannable"), dict) else {}
        title = (
            plannable.get("name")
            or plannable.get("title")
            or item.get("plannable_type")
            or "Untitled"
        )
        key = "{}:{}".format(item.get("plannable_type") or "item", item.get("plannable_id"))
        rows.append(
            (
                key,
                str(item.get("course_id") or ""),
                item.get("plannable_type") or "",
                str(item.get("plannable_id") or ""),
                title,
                item.get("plannable_date") or "",
                item.get("html_url") or item.get("context_name") or "",
                json.dumps(item),
                now,
            )
        )
    if not rows:
        return 0
    conn.executemany(
        """
        INSERT INTO planner (id, course_id, plannable_type, plannable_id, title,
                             due_at, html_url, raw_json, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            title=excluded.title,
            due_at=excluded.due_at,
            html_url=excluded.html_url,
            raw_json=excluded.raw_json,
            updated_at=excluded.updated_at
        """,
        rows,
    )
    conn.commit()
    return len(rows)


# ---------------------------------------------------------------------- docs


def upsert_docs(conn: sqlite3.Connection, docs: Iterable[Dict[str, Any]]) -> int:
    rows = []
    now = time.time()
    for doc in docs:
        rows.append(
            (
                doc["path"],
                doc.get("title") or "",
                float(doc.get("mtime") or 0),
                int(doc.get("size") or 0),
                doc.get("sha256") or "",
                (doc.get("excerpt") or "")[:4000],
                json.dumps(doc.get("signals") or []),
                now,
            )
        )
    if not rows:
        return 0
    conn.executemany(
        """
        INSERT INTO docs (path, title, mtime, size, sha256, excerpt, signals, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(path) DO UPDATE SET
            title=excluded.title,
            mtime=excluded.mtime,
            size=excluded.size,
            sha256=excluded.sha256,
            -- Unchanged files come back with excerpt '' and no signals (we did not
            -- re-open them). Keep the text we already extracted rather than
            -- blanking it; only replace when the content actually changed.
            excerpt=CASE WHEN excluded.sha256 = docs.sha256 THEN docs.excerpt ELSE excluded.excerpt END,
            signals=CASE WHEN excluded.sha256 = docs.sha256 THEN docs.signals ELSE excluded.signals END,
            updated_at=excluded.updated_at
        """,
        rows,
    )
    conn.commit()
    return len(rows)


def doc_hashes(conn: sqlite3.Connection) -> Dict[str, str]:
    return {row["path"]: row["sha256"] for row in conn.execute("SELECT path, sha256 FROM docs")}


def doc_index(conn: sqlite3.Connection) -> Dict[str, Dict[str, Any]]:
    """path -> {sha256, mtime, size}, so the scanner can skip unchanged files.

    Passing mtime and size lets drivescan avoid re-reading (and, on a cloud
    folder, re-downloading) files that have not moved.
    """
    return {
        row["path"]: {"sha256": row["sha256"], "mtime": row["mtime"], "size": row["size"]}
        for row in conn.execute("SELECT path, sha256, mtime, size FROM docs")
    }


def count_google_docs(conn: sqlite3.Connection) -> int:
    """How many exported Google documents are indexed (path scheme gdrive://)."""
    row = conn.execute("SELECT COUNT(*) FROM docs WHERE path LIKE 'gdrive://%'").fetchone()
    return int(row[0]) if row else 0


def prune_docs(
    conn: sqlite3.Connection,
    keep_paths: Any,
    scope_prefixes: Optional[Any] = None,
) -> List[str]:
    """Drop rows for files that no longer exist in the scanned folders.

    Without this, deleting or renaming a file on disk would leave a stale row
    behind forever, and the "changed" detection below would report a phantom
    change on the next run.

    Two safety rules:

    * Rows with a URL-style scheme (gdrive://...) are exported Google documents,
      not local files. They are never in a folder scan's results, so they are
      excluded here or every rescan would delete them.
    * When `scope_prefixes` is given, only rows under those folders are
      considered. A folder that could not be read this time is simply left
      alone, instead of being treated as emptied.
    """
    keep = set(keep_paths)
    # An empty list means "nothing was fully scanned" and must prune nothing.
    # Only None means "no scoping requested".
    prefixes = tuple(scope_prefixes) if scope_prefixes is not None else None
    gone = []
    for row in conn.execute("SELECT path FROM docs"):
        path = row["path"]
        if path in keep or "://" in path:
            continue
        if prefixes is not None and not path.startswith(prefixes):
            continue
        gone.append(path)
    if gone:
        conn.executemany("DELETE FROM docs WHERE path = ?", [(path,) for path in gone])
        conn.commit()
    return gone


# ---------------------------------------------------------------------- meta


def set_meta(conn: sqlite3.Connection, key: str, value: Any) -> None:
    conn.execute(
        "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        (key, json.dumps(value)),
    )
    conn.commit()


def get_meta(conn: sqlite3.Connection, key: str, default: Any = None) -> Any:
    row = conn.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
    if not row:
        return default
    try:
        return json.loads(row["value"])
    except (TypeError, ValueError):
        return default


# ----------------------------------------------------------------- sync runs


def start_sync(conn: sqlite3.Connection) -> int:
    cursor = conn.execute(
        "INSERT INTO sync_runs (started_at, status) VALUES (?, ?)", (time.time(), "running")
    )
    conn.commit()
    return int(cursor.lastrowid)


def finish_sync(conn: sqlite3.Connection, run_id: int, status: str, detail: str = "") -> None:
    conn.execute(
        "UPDATE sync_runs SET finished_at = ?, status = ?, detail = ? WHERE id = ?",
        (time.time(), status, detail[:2000], run_id),
    )
    conn.commit()


# ------------------------------------------------------------- query helpers


def assignments_between(
    conn: sqlite3.Connection, since: Optional[str] = None, limit: int = 5000
) -> List[sqlite3.Row]:
    """Assignments due after `since`, oldest first.

    Filtering and ordering are done on *parsed* datetimes, not on the raw
    strings. Comparing ISO strings works only while every timestamp shares one
    format and offset; a naive value or a non-UTC offset would silently
    mis-filter or mis-sort. Canvas sends UTC "Z" today, but the cost of parsing
    a few hundred rows is nothing and the failure mode is invisible.

    No aggressive LIMIT in SQL either: an earlier version capped rows sorted
    oldest-first and silently dropped recent assignments off the end.
    """
    rows = list(
        conn.execute(
            """
            SELECT a.*, c.name AS course_name, c.current_score AS course_score
            FROM assignments a
            LEFT JOIN courses c ON c.id = a.course_id
            WHERE a.due_at != ''
            """
        )
    )
    since_dt = parse_when(since) if since else None
    dated: List[Any] = []
    for row in rows:
        due = parse_when(row["due_at"])
        if due is None:
            continue
        if since_dt is not None and due < since_dt:
            continue
        dated.append((due, row))
    dated.sort(key=lambda item: item[0])
    return [row for _due, row in dated[:limit]]


def assignment_ids(conn: sqlite3.Connection) -> set:
    return {str(row[0]) for row in conn.execute("SELECT id FROM assignments")}


def done_assignment_ids(conn: sqlite3.Connection) -> set:
    """Assignments that are finished: submitted, graded, or holding a score.

    Canvas's own grading state is the authority here. Treating "past the due
    date" as "overdue" produced a briefing full of work that was already done.
    """
    return {
        str(row[0])
        for row in conn.execute(
            """
            SELECT id FROM assignments
            WHERE has_submitted = 1 OR graded = 1 OR score IS NOT NULL
            """
        )
    }


def clear_missing(conn: sqlite3.Connection) -> None:
    conn.execute("UPDATE assignments SET missing = 0")
    conn.commit()


def mark_missing(conn: sqlite3.Connection, ids: Iterable[Any]) -> int:
    """Flag assignments that Canvas' missing_submissions endpoint reports."""
    clean = [str(item) for item in ids if item not in (None, "")]
    if not clean:
        return 0
    placeholders = ",".join("?" for _ in clean)
    cursor = conn.execute(
        "UPDATE assignments SET missing = 1 WHERE id IN ({})".format(placeholders), clean
    )
    conn.commit()
    return int(cursor.rowcount or 0)


def upcoming_assignments(conn: sqlite3.Connection, limit: int = 5000) -> List[sqlite3.Row]:
    return assignments_between(conn, limit=limit)


def upcoming_planner(conn: sqlite3.Connection, limit: int = 300) -> List[sqlite3.Row]:
    return list(
        conn.execute(
            """
            SELECT p.*, c.name AS course_name, c.current_score AS course_score
            FROM planner p
            LEFT JOIN courses c ON c.id = p.course_id
            WHERE p.due_at != ''
            ORDER BY p.due_at ASC
            LIMIT ?
            """,
            (limit,),
        )
    )


def course_rows(conn: sqlite3.Connection) -> List[sqlite3.Row]:
    return list(conn.execute("SELECT * FROM courses ORDER BY name"))


def doc_rows(conn: sqlite3.Connection, limit: int = 200) -> List[sqlite3.Row]:
    return list(
        conn.execute(
            "SELECT * FROM docs ORDER BY mtime DESC LIMIT ?",
            (limit,),
        )
    )


def doc_search_rows(conn: sqlite3.Connection) -> List[Dict[str, Any]]:
    """Everything the matcher needs, in one read.

    The excerpt is trimmed: matches are decided by the first few thousand
    characters anyway, and this keeps a 900-file library at a couple of
    megabytes in memory instead of tens.
    """
    rows = conn.execute(
        "SELECT path, title, substr(coalesce(excerpt, ''), 1, 4000) AS excerpt, mtime FROM docs"
    )
    return [dict(row) for row in rows]


def doc_by_path(conn: sqlite3.Connection, path: str) -> Optional[Dict[str, Any]]:
    row = conn.execute("SELECT path, title FROM docs WHERE path = ?", (path,)).fetchone()
    return dict(row) if row else None


# ---------------------------------------------------------------- internals


def _current_enrollment(course: Dict[str, Any]) -> Dict[str, Any]:
    enrollments = course.get("enrollments")
    if isinstance(enrollments, list):
        for enrollment in enrollments:
            if isinstance(enrollment, dict):
                return enrollment
    return {}


# ------------------------------------------------------------- user actions


def get_actions(conn: sqlite3.Connection) -> Dict[str, str]:
    """Map assignment id -> 'done' | 'hidden'."""
    return {
        str(row["assignment_id"]): str(row["action"])
        for row in conn.execute("SELECT assignment_id, action FROM user_actions")
    }


def set_action(conn: sqlite3.Connection, assignment_id: Any, action: str) -> None:
    if action not in ("done", "hidden"):
        raise ValueError("action must be 'done' or 'hidden'")
    conn.execute(
        """
        INSERT INTO user_actions (assignment_id, action, created_at)
        VALUES (?, ?, ?)
        ON CONFLICT(assignment_id) DO UPDATE SET action=excluded.action, created_at=excluded.created_at
        """,
        (str(assignment_id), action, time.time()),
    )
    conn.commit()


def clear_action(conn: sqlite3.Connection, assignment_id: Any) -> None:
    conn.execute("DELETE FROM user_actions WHERE assignment_id = ?", (str(assignment_id),))
    conn.commit()


# ------------------------------------------------------------ work sessions


def list_sessions(conn: sqlite3.Connection, include_dismissed: bool = False) -> List[Dict[str, Any]]:
    sql = "SELECT * FROM work_sessions"
    if not include_dismissed:
        sql += " WHERE status != 'dismissed'"
    sql += " ORDER BY start_at ASC"
    return [dict(row) for row in conn.execute(sql)]


def add_session(
    conn: sqlite3.Connection,
    assignment_id: Any,
    course: str,
    title: str,
    start_at: str,
    end_at: str,
    status: str = "suggested",
) -> int:
    cursor = conn.execute(
        """
        INSERT INTO work_sessions (assignment_id, course, title, start_at, end_at, status, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        """,
        (str(assignment_id), course, title, start_at, end_at, status, time.time()),
    )
    conn.commit()
    return int(cursor.lastrowid)


def update_session(conn: sqlite3.Connection, session_id: int, start_at: str, end_at: str) -> None:
    conn.execute(
        "UPDATE work_sessions SET start_at = ?, end_at = ?, status = 'moved' WHERE id = ?",
        (start_at, end_at, session_id),
    )
    conn.commit()


def set_session_status(conn: sqlite3.Connection, session_id: int, status: str) -> None:
    conn.execute("UPDATE work_sessions SET status = ? WHERE id = ?", (status, session_id))
    conn.commit()


def sessions_for(conn: sqlite3.Connection, assignment_id: Any) -> List[Dict[str, Any]]:
    return [
        dict(row)
        for row in conn.execute(
            "SELECT * FROM work_sessions WHERE assignment_id = ? AND status != 'dismissed'",
            (str(assignment_id),),
        )
    ]


def clear_sessions(conn: sqlite3.Connection) -> int:
    cursor = conn.execute("DELETE FROM work_sessions")
    conn.commit()
    return int(cursor.rowcount or 0)


# ------------------------------------------------------------ data inventory


def grade_estimates(conn: sqlite3.Connection) -> Dict[str, Dict[str, Any]]:
    """Course percentage computed from graded work.

    Some teachers never publish a running course total (Canvas returns
    current_score = null). The individual scores are still there, so a
    points-earned / points-possible figure can be derived. It is an estimate:
    it ignores assignment-group weighting and drops ungraded work.
    """
    estimates: Dict[str, Dict[str, Any]] = {}
    for row in conn.execute(
        """
        SELECT course_id,
               SUM(score) AS earned,
               SUM(points_possible) AS possible,
               COUNT(*) AS graded
        FROM assignments
        WHERE score IS NOT NULL AND points_possible > 0
        GROUP BY course_id
        """
    ):
        possible = float(row["possible"] or 0)
        if possible <= 0:
            continue
        earned = float(row["earned"] or 0)
        estimates[str(row["course_id"])] = {
            "earned": round(earned, 2),
            "possible": round(possible, 2),
            "percent": round(100.0 * earned / possible, 1),
            "graded": int(row["graded"] or 0),
        }
    return estimates


def counts(conn: sqlite3.Connection) -> Dict[str, int]:
    def one(sql: str) -> int:
        row = conn.execute(sql).fetchone()
        return int(row[0]) if row else 0

    return {
        "courses": one("SELECT COUNT(*) FROM courses"),
        "assignments": one("SELECT COUNT(*) FROM assignments"),
        "planner": one("SELECT COUNT(*) FROM planner"),
        "docs": one("SELECT COUNT(*) FROM docs"),
        "sessions": one("SELECT COUNT(*) FROM work_sessions"),
        "actions": one("SELECT COUNT(*) FROM user_actions"),
        "syncs": one("SELECT COUNT(*) FROM sync_runs"),
    }


def clear_synced_data(conn: sqlite3.Connection) -> None:
    """Drop everything pulled from Canvas. Settings and Keychain are untouched."""
    conn.executescript(
        """
        DELETE FROM assignments;
        DELETE FROM planner;
        DELETE FROM courses;
        DELETE FROM sync_runs;
        DELETE FROM meta;
        DELETE FROM user_actions;
        DELETE FROM work_sessions;
        """
    )
    conn.commit()


def _as_float(value: Any) -> Optional[float]:
    if value is None or value == "":
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None
