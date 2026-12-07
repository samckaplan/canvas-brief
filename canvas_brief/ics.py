"""Build an iCalendar (.ics) file from suggested work sessions.

The app never writes to Calendar on its own. This is the explicit escape hatch:
the student presses a button, gets a file, and decides whether to import it.
Nothing here talks to a calendar service.

References: RFC 5545. Only the parts needed for a simple VEVENT are
implemented, but the fiddly bits that break real calendar apps are handled:
line folding at 75 octets, TEXT escaping, and UTC timestamps.
"""

from __future__ import annotations

from datetime import datetime, timezone
from typing import Any, Dict, Iterable, List, Optional

PRODID = "-//canvas-brief//study sessions//EN"
MAX_LINE_OCTETS = 75


def _escape(text: str) -> str:
    """Escape a TEXT value per RFC 5545 3.3.11."""
    value = str(text or "")
    value = value.replace("\\", "\\\\")
    value = value.replace(";", "\\;")
    value = value.replace(",", "\\,")
    value = value.replace("\r\n", "\\n").replace("\n", "\\n").replace("\r", "\\n")
    return value


def _fold(line: str) -> str:
    """Fold a content line to 75 octets, continuation lines start with a space.

    Folding counts *octets* of UTF-8, not characters, and must not split a
    multi-byte character. We fold on byte boundaries that land between
    characters.
    """
    raw = line.encode("utf-8")
    if len(raw) <= MAX_LINE_OCTETS:
        return line
    chunks: List[bytes] = []
    start = 0
    limit = MAX_LINE_OCTETS
    while start < len(raw):
        end = min(start + limit, len(raw))
        # Do not cut through a UTF-8 continuation byte (10xxxxxx).
        while end < len(raw) and (raw[end] & 0xC0) == 0x80:
            end -= 1
        chunks.append(raw[start:end])
        start = end
        limit = MAX_LINE_OCTETS - 1  # continuation lines carry a leading space
    return "\r\n ".join(chunk.decode("utf-8") for chunk in chunks)


def _utc(value: datetime) -> str:
    return value.astimezone(timezone.utc).strftime("%Y%m%dT%H%M%SZ")


def build(
    sessions: Iterable[Dict[str, Any]],
    now: Optional[datetime] = None,
) -> str:
    """Return a complete VCALENDAR document for the given sessions.

    Each session needs ``start_at`` and ``end_at`` (ISO strings) plus optional
    ``title``, ``course`` and ``id``.
    """
    from .priority import parse_when

    stamp = _utc(now or datetime.now(timezone.utc))
    lines: List[str] = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:" + PRODID,
        "CALSCALE:GREGORIAN",
        "METHOD:PUBLISH",
    ]

    for session in sessions:
        start = parse_when(session.get("start_at"))
        end = parse_when(session.get("end_at"))
        if start is None or end is None or end <= start:
            continue
        identifier = str(session.get("id") or session.get("assignment_id") or abs(hash(start)))
        title = session.get("title") or "Study session"
        course = session.get("course") or ""
        summary = "Work: {}".format(title) if not course else "{} — {}".format(course, title)
        lines += [
            "BEGIN:VEVENT",
            "UID:{}-{}@canvas-brief".format(identifier, _utc(start)),
            "DTSTAMP:" + stamp,
            "DTSTART:" + _utc(start),
            "DTEND:" + _utc(end),
            "SUMMARY:" + _escape(summary),
        ]
        description = "Suggested study time from Canvas Brief."
        if course:
            description = "{} ({})".format(description, course)
        lines.append("DESCRIPTION:" + _escape(description))
        lines.append("TRANSP:OPAQUE")
        lines.append("END:VEVENT")

    lines.append("END:VCALENDAR")
    return "\r\n".join(_fold(line) for line in lines) + "\r\n"
