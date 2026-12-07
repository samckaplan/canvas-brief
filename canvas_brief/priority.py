from __future__ import annotations

import re
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional

# How many hours out something is decides most of the ordering. Anything already
# past due outranks everything, because Canvas will happily keep showing you a
# zero until you deal with it.
OVERDUE = 10000.0


def parse_when(value: Any) -> Optional[datetime]:
    """Parse a Canvas timestamp into an aware datetime. Returns None if unusable."""
    if not value or not isinstance(value, str):
        return None
    text = value.strip()
    if not text:
        return None
    try:
        if text.endswith("Z"):
            text = text[:-1] + "+00:00"
        parsed = datetime.fromisoformat(text)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed


def hours_until(when: Optional[datetime], now: Optional[datetime] = None) -> Optional[float]:
    if when is None:
        return None
    reference = now or datetime.now(timezone.utc)
    return (when - reference).total_seconds() / 3600.0


TYPE_KEYWORDS = (
    ("exam", ("exam", "midterm", "final exam", "practical")),
    ("quiz", ("quiz", "quizlet", "checkpoint")),
    ("project", ("project", "portfolio", "presentation", "capstone")),
    ("essay", ("essay", "paper", "report", "writing", "draft")),
    ("discussion", ("discussion", "post", "reply", "forum")),
)


def classify(kind: str, title: str) -> str:
    """Guess what kind of work this is, to weight it sensibly."""
    lowered = (title or "").lower()
    for label, needles in TYPE_KEYWORDS:
        if any(needle in lowered for needle in needles):
            return label
    if kind in ("quiz", "discussion_topic", "assignment"):
        return kind
    return "task"


TYPE_WEIGHT = {
    "exam": 1.7,
    "project": 1.45,
    "essay": 1.35,
    "quiz": 1.25,
    "assignment": 1.0,
    "discussion": 0.85,
    "task": 0.7,
    "other": 0.6,
}


def urgency_points(hours: Optional[float]) -> float:
    if hours is None:
        return 40.0
    if hours < 0:
        return OVERDUE
    if hours <= 6:
        return 900.0
    if hours <= 18:
        return 700.0
    if hours <= 36:
        return 560.0
    if hours <= 72:
        return 420.0
    if hours <= 24 * 7:
        return 260.0
    if hours <= 24 * 14:
        return 130.0
    return 60.0


def score_item(
    *,
    title: str,
    kind: str,
    due: Optional[datetime],
    points_possible: Optional[float] = None,
    course_score: Optional[float] = None,
    missing: bool = False,
    already_done: bool = False,
    now: Optional[datetime] = None,
) -> Dict[str, Any]:
    """Produce a sortable score plus human-readable reasons.

    Deliberately arithmetic, not a language model: this ordering has to be
    explainable and stable. "Why is this first?" always has an answer.
    """
    hours = hours_until(due, now)
    base = urgency_points(hours)
    work_type = classify(kind, title)
    multiplier = TYPE_WEIGHT.get(work_type, 0.7)

    score = base * multiplier
    reasons: List[str] = []

    if hours is not None and hours < 0:
        reasons.append("already overdue by {}".format(_human_ago(-hours)))
    elif hours is not None and hours <= 24:
        reasons.append("due in {}".format(_human_ago(hours)))

    if work_type in ("exam", "quiz"):
        reasons.append("exams need runway, not last-minute reading")
    if work_type in ("project", "essay"):
        reasons.append("long-form work benefits from an early start")

    if missing:
        score += 400.0
        reasons.append("nothing submitted yet")

    if already_done:
        score *= 0.25
        reasons.append("already submitted")

    if points_possible:
        # Heavy assignments are worth more of your grade; scale gently so a
        # 500-point final does not drown a 10-point quiz due tonight.
        weight_bonus = min(220.0, (points_possible ** 0.5) * 6.0)
        score += weight_bonus
        if points_possible >= 100:
            reasons.append("{:g} points at stake".format(points_possible))

    if course_score is not None:
        if course_score < 70:
            score += 180.0
            reasons.append("current grade {:.0f}% needs attention".format(course_score))
        elif course_score < 80:
            score += 80.0
            reasons.append("grade sits at {:.0f}%".format(course_score))

    return {
        "title": title,
        "kind": kind,
        "work_type": work_type,
        "due": due.isoformat() if due else None,
        "hours": hours,
        "score": round(score, 2),
        "reasons": reasons,
    }


def _human_ago(hours: float) -> str:
    if hours < 1:
        return "{} min".format(max(1, int(hours * 60)))
    if hours < 48:
        return "{:.0f} hours".format(hours)
    days = hours / 24.0
    if days < 14:
        return "{:.0f} days".format(days)
    return "{:.0f} weeks".format(days / 7.0)


DATE_PATTERNS = [
    (re.compile(r"\b(\d{4}-\d{2}-\d{2})\b"), "iso"),
    (
        re.compile(
            r"\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.?\s+(\d{1,2})\b"
        ),
        "month",
    ),
    (re.compile(r"\b(Week|Module|Unit|Chapter|Ch\.?)\s*(\d{1,2})", re.I), "unit"),
]

SIGNAL_WORDS = (
    "midterm",
    "final",
    "exam",
    "quiz",
    "project",
    "essay",
    "paper",
    "presentation",
    "lab",
    "reading",
    "syllabus",
    "rubric",
    "study guide",
    "review sheet",
)


def find_signals(text: str, limit: int = 12) -> List[str]:
    """Pull date-ish and topic-ish strings out of a document's text."""
    if not text:
        return []
    found: List[str] = []
    seen = set()

    for pattern, flavour in DATE_PATTERNS:
        for match in pattern.finditer(text):
            snippet = match.group(0).strip()
            if flavour == "month":
                snippet = "{} {}".format(match.group(1), match.group(2))
            key = snippet.lower()
            if key in seen:
                continue
            seen.add(key)
            found.append(snippet)
            if len(found) >= limit:
                return found

    lowered = text.lower()
    for word in SIGNAL_WORDS:
        if word in lowered and word not in seen:
            seen.add(word)
            found.append(word)
            if len(found) >= limit:
                break

    return found
