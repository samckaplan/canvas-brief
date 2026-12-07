from __future__ import annotations

import json
import sqlite3
import time
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional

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
"""


def connect(path: Optional[Path] = None) -> sqlite3.Connection:
    from .config import db_path

    target = path or db_path()
    target.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(target))
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute("PRAGMA foreign_keys=ON;")
    return conn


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
            excerpt=excluded.excerpt,
            signals=excluded.signals,
            updated_at=excluded.updated_at
        """,
        rows,
    )
    conn.commit()
    return len(rows)


def doc_hashes(conn: sqlite3.Connection) -> Dict[str, str]:
    return {row["path"]: row["sha256"] for row in conn.execute("SELECT path, sha256 FROM docs")}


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

    No aggressive LIMIT here: an earlier version capped at 200 rows sorted
    oldest-first, which silently dropped recent assignments off the end.
    """
    sql = """
        SELECT a.*, c.name AS course_name, c.current_score AS course_score
        FROM assignments a
        LEFT JOIN courses c ON c.id = a.course_id
        WHERE a.due_at != ''
    """
    params: List[Any] = []
    if since:
        sql += " AND a.due_at >= ?"
        params.append(since)
    sql += " ORDER BY a.due_at ASC LIMIT ?"
    params.append(limit)
    return list(conn.execute(sql, params))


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


# ---------------------------------------------------------------- internals


def _current_enrollment(course: Dict[str, Any]) -> Dict[str, Any]:
    enrollments = course.get("enrollments")
    if isinstance(enrollments, list):
        for enrollment in enrollments:
            if isinstance(enrollment, dict):
                return enrollment
    return {}


def _as_float(value: Any) -> Optional[float]:
    if value is None or value == "":
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None
