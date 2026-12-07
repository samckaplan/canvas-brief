from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone
from typing import Any, Dict, List, Optional

from . import store
from .priority import hours_until, parse_when, score_item


def assemble(
    conn: Any,
    cfg: Dict[str, Any],
    now: Optional[datetime] = None,
) -> Dict[str, Any]:
    """Turn database rows into the ranked structure the briefing renders."""
    reference = now or datetime.now(timezone.utc)
    horizon_days = int(cfg.get("week_days") or 7)
    urgent_hours = int(cfg.get("urgent_hours") or 48)
    horizon = reference + timedelta(days=horizon_days)
    lookback = reference - timedelta(days=21)

    courses = [dict(row) for row in store.course_rows(conn)]
    course_names = {str(c.get("id")): c.get("name") or "" for c in courses}
    course_scores = {}
    for course in courses:
        score = course.get("current_score")
        if isinstance(score, (int, float)):
            course_scores[str(course.get("id"))] = float(score)

    items: List[Dict[str, Any]] = []
    covered_assignment_ids = set()

    for row in store.upcoming_assignments(conn):
        record = dict(row)
        due = parse_when(record.get("due_at"))
        hours = hours_until(due, reference)
        if due is None or hours is None:
            continue
        if due < lookback or due > horizon:
            continue

        course_id = str(record.get("course_id") or "")
        covered_assignment_ids.add(str(record.get("id")))
        scored = score_item(
            title=record.get("name") or "Untitled assignment",
            kind="assignment",
            due=due,
            points_possible=_float(record.get("points_possible")),
            course_score=course_scores.get(course_id),
            missing=bool(record.get("missing")),
            already_done=bool(record.get("has_submitted")),
            now=reference,
        )
        scored.update(
            {
                "course": course_names.get(course_id, ""),
                "course_id": course_id,
                "url": record.get("html_url") or "",
                "source": "assignment",
                "points": _float(record.get("points_possible")),
                "submitted": bool(record.get("has_submitted")),
            }
        )
        items.append(scored)

    for row in store.upcoming_planner(conn):
        record = dict(row)
        due = parse_when(record.get("due_at"))
        if due is None:
            continue
        hours = hours_until(due, reference)
        if hours is None or due < lookback or due > horizon:
            continue
        if record.get("plannable_type") == "assignment" and str(
            record.get("plannable_id")
        ) in covered_assignment_ids:
            continue

        course_id = str(record.get("course_id") or "")
        scored = score_item(
            title=record.get("title") or "Untitled",
            kind=record.get("plannable_type") or "task",
            due=due,
            course_score=course_scores.get(course_id),
            now=reference,
        )
        scored.update(
            {
                "course": course_names.get(course_id, ""),
                "course_id": course_id,
                "url": record.get("html_url") or "",
                "source": record.get("plannable_type") or "planner",
                "points": None,
                "submitted": False,
            }
        )
        items.append(scored)

    items.sort(key=lambda item: (-float(item["score"]), item.get("due") or ""))

    overdue = [i for i in items if (i.get("hours") or 0) < 0 and not i.get("submitted")]
    urgent = [
        i
        for i in items
        if 0 <= (i.get("hours") or 0) <= urgent_hours and not i.get("submitted")
    ]
    this_week = [
        i
        for i in items
        if urgent_hours < (i.get("hours") or 0) <= horizon_days * 24
        and not i.get("submitted")
    ]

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
        "overdue": overdue[:12],
        "urgent": urgent[:12],
        "week": this_week[:15],
        "all_items": items,
        "top": items[:3],
        "courses": courses,
        "course_scores": course_scores,
        "docs": doc_signals[:20],
        "doc_count": len(docs),
    }


def _float(value: Any) -> Optional[float]:
    if value is None or value == "":
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None
