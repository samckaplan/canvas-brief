from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone
from typing import Any, Dict, List, Optional, Set

from . import docmatch, store
from .priority import hours_until, parse_when, score_item

# Planner entry types that are not work you can do anything about.
IGNORED_PLANNER_TYPES = {"announcement", ""}

# How far back to look for genuinely-missing work. Canvas keeps old missing
# submissions around forever; we care about recent ones.
MISSING_LOOKBACK_DAYS = 21

# A past-due item with no submission and no grade is ambiguous: the teacher may
# simply not collect it online. We keep it, but muted, never in "start here".
STALE_LIMIT = 8


def assemble(
    conn: Any,
    cfg: Dict[str, Any],
    now: Optional[datetime] = None,
) -> Dict[str, Any]:
    """Turn database rows into the ranked structure the briefing renders.

    The distinction that matters: a *past due date* is not the same as *work you
    owe*. Canvas grades most assignments, so anything graded or submitted is done
    and disappears. What is left is either explicitly flagged missing by Canvas
    or ambiguous, and those are treated very differently.
    """
    reference = now or datetime.now(timezone.utc)
    horizon_days = int(cfg.get("week_days") or 7)
    urgent_hours = int(cfg.get("urgent_hours") or 48)
    horizon = reference + timedelta(days=horizon_days)
    lookback = reference - timedelta(days=MISSING_LOOKBACK_DAYS)

    courses = [dict(row) for row in store.course_rows(conn)]
    course_names = {str(c.get("id")): c.get("name") or "" for c in courses}
    course_scores: Dict[str, float] = {}
    for course in courses:
        score = course.get("current_score")
        if isinstance(score, (int, float)):
            course_scores[str(course.get("id"))] = float(score)

    covered: Set[str] = store.assignment_ids(conn)
    done_ids: Set[str] = store.done_assignment_ids(conn)

    overdue: List[Dict[str, Any]] = []
    stale: List[Dict[str, Any]] = []
    upcoming: List[Dict[str, Any]] = []

    for row in store.assignments_between(conn, since=lookback.isoformat()):
        record = dict(row)
        assignment_id = str(record.get("id"))
        if assignment_id in done_ids:
            continue

        due = parse_when(record.get("due_at"))
        if due is None:
            continue
        hours = hours_until(due, reference)
        if hours is None or due < lookback or due > horizon:
            continue

        course_id = str(record.get("course_id") or "")
        scored = score_item(
            title=record.get("name") or "Untitled assignment",
            kind="assignment",
            due=due,
            points_possible=_float(record.get("points_possible")),
            course_score=course_scores.get(course_id),
            missing=bool(record.get("missing")),
            now=reference,
        )
        scored.update(
            {
                "course": course_names.get(course_id, ""),
                "course_id": course_id,
                "url": record.get("html_url") or "",
                "source": "assignment",
                "points": _float(record.get("points_possible")),
                "submitted": False,
                "missing": bool(record.get("missing")),
            }
        )

        if hours < 0:
            if scored["missing"]:
                overdue.append(scored)
            else:
                scored["score"] = float(scored["score"]) * 0.15
                scored["reasons"] = ["past due, but Canvas records no submission — may be collected in class"]
                stale.append(scored)
        else:
            upcoming.append(scored)

    for row in store.upcoming_planner(conn):
        record = dict(row)
        ptype = record.get("plannable_type") or ""
        if ptype in IGNORED_PLANNER_TYPES:
            continue
        if ptype in ("assignment", "quiz") and str(record.get("plannable_id")) in covered:
            # Already represented by the richer assignments table.
            continue
        if str(record.get("plannable_id")) in done_ids:
            continue

        due = parse_when(record.get("due_at"))
        if due is None:
            continue
        hours = hours_until(due, reference)
        if hours is None or due < lookback or due > horizon:
            continue

        course_id = str(record.get("course_id") or "")
        submitted = _planner_submitted(record.get("raw_json"))
        if submitted:
            continue

        scored = score_item(
            title=record.get("title") or "Untitled",
            kind=ptype or "task",
            due=due,
            course_score=course_scores.get(course_id),
            now=reference,
        )
        scored.update(
            {
                "course": course_names.get(course_id, ""),
                "course_id": course_id,
                "url": record.get("html_url") or "",
                "source": ptype or "planner",
                "points": None,
                "submitted": False,
                "missing": False,
            }
        )
        if hours < 0:
            scored["score"] = float(scored["score"]) * 0.15
            scored["reasons"] = ["past due — to-do or event with no submission"]
            stale.append(scored)
        else:
            upcoming.append(scored)

    overdue.sort(key=lambda item: (-float(item["score"]), item.get("due") or ""))
    upcoming.sort(key=lambda item: (-float(item["score"]), item.get("due") or ""))
    stale.sort(key=lambda item: item.get("due") or "")

    # Put the student's own files on the work they belong to, so the briefing
    # can say "this is already on your Mac" instead of only "this is due".
    library = store.doc_search_rows(conn)
    for item in overdue + upcoming + stale:
        item["files"] = docmatch.match(library, item.get("title") or "", item.get("course") or "", limit=3)

    urgent = [i for i in upcoming if 0 <= (i.get("hours") or 0) <= urgent_hours]
    this_week = [i for i in upcoming if urgent_hours < (i.get("hours") or 0) <= horizon_days * 24]

    # "Start here" only ever contains work you actually owe.
    top = (overdue + urgent)[:3]

    docs = [dict(row) for row in store.doc_rows(conn, limit=60)]
    doc_signals = []
    for doc in docs:
        signals = []
        try:
            signals = json.loads(doc.get("signals") or "[]")
        except (TypeError, ValueError):
            pass
        doc_signals.append(
            {
                "title": doc.get("title") or "",
                "path": doc.get("path") or "",
                "signals": signals[:8],
                "excerpt": (doc.get("excerpt") or "")[:240],
            }
        )

    return {
        "generated_at": reference,
        "horizon_days": horizon_days,
        "urgent_hours": urgent_hours,
        "overdue": overdue[:10],
        "overdue_count": len(overdue),
        "urgent": urgent[:12],
        "week": this_week[:15],
        "stale": stale[:STALE_LIMIT],
        "stale_count": len(stale),
        "all_items": upcoming,
        "top": top,
        "courses": courses,
        "course_scores": course_scores,
        "docs": doc_signals[:20],
        "doc_count": len(docs),
    }


def _planner_submitted(raw_json: Optional[str]) -> bool:
    """Planner items sometimes carry a submissions block. Trust it if present."""
    if not raw_json:
        return False
    try:
        data = json.loads(raw_json)
    except (TypeError, ValueError):
        return False
    submissions = data.get("submissions")
    if isinstance(submissions, dict):
        if submissions.get("submitted") or submissions.get("graded") or submissions.get("excused"):
            return True
    return False


def _float(value: Any) -> Optional[float]:
    if value is None or value == "":
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None
