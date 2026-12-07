from __future__ import annotations

import html
from datetime import datetime
from typing import Any, Dict, List, Optional

CSS = """
:root {
  --bg: #fbfaf8; --card: #ffffff; --ink: #1b1a17; --muted: #6b6862;
  --line: #e6e2da; --accent: #2f5d50; --hot: #9c3d2e; --warm: #8a6d2f;
}
@media (prefers-color-scheme: dark) {
  :root {
    --bg: #14161a; --card: #1b1e24; --ink: #e9e7e2; --muted: #9a978f;
    --line: #2a2f37; --accent: #7fbfa8; --hot: #e08a76; --warm: #d8b86a;
  }
}
* { box-sizing: border-box; }
body {
  margin: 0; padding: 40px 20px 80px;
  background: var(--bg); color: var(--ink);
  font: 16px/1.55 -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif;
}
.wrap { max-width: 780px; margin: 0 auto; }
header { border-bottom: 1px solid var(--line); padding-bottom: 18px; margin-bottom: 28px; }
h1 { font-size: 1.45rem; margin: 0 0 4px; letter-spacing: -0.01em; }
.sub { color: var(--muted); font-size: 0.86rem; }
h2 {
  font-size: 0.74rem; text-transform: uppercase; letter-spacing: 0.09em;
  color: var(--muted); margin: 34px 0 10px; font-weight: 650;
}
h2.hot { color: var(--hot); }
h2.warm { color: var(--warm); }
.card {
  background: var(--card); border: 1px solid var(--line); border-radius: 10px;
  padding: 14px 16px; margin-bottom: 9px;
}
.card.lead { border-left: 3px solid var(--accent); }
.card.hot { border-left: 3px solid var(--hot); }
.card.warm { border-left: 3px solid var(--warm); }
.card.muted { border-left: 3px solid var(--line); opacity: 0.75; }
.row { display: flex; gap: 12px; align-items: baseline; justify-content: space-between; }
.title { font-weight: 600; }
.title a { color: inherit; text-decoration: none; border-bottom: 1px solid var(--line); }
.title a:hover { border-bottom-color: var(--accent); }
.meta { color: var(--muted); font-size: 0.82rem; margin-top: 3px; }
.when { white-space: nowrap; font-variant-numeric: tabular-nums; font-size: 0.82rem; color: var(--muted); }
.when.hot { color: var(--hot); font-weight: 600; }
.why { color: var(--muted); font-size: 0.78rem; margin-top: 6px; font-style: italic; }
.dfiles { margin-top: 8px; color: var(--muted); font-size: 0.78rem; display: flex; flex-wrap: wrap; align-items: center; gap: 6px; }
.fchip { display: inline-flex; align-items: center; gap: 5px; background: var(--accent-soft, #e8f0ec); color: var(--ink); border-radius: 999px; padding: 3px 10px 3px 4px; font-size: 0.76rem; }
.fkind { font-size: 0.62rem; font-weight: 700; letter-spacing: 0.05em; background: var(--panel, #fff); border-radius: 999px; padding: 2px 5px; }
table { width: 100%; border-collapse: collapse; font-size: 0.88rem; }
td, th { text-align: left; padding: 7px 8px; border-bottom: 1px solid var(--line); }
th { color: var(--muted); font-weight: 600; font-size: 0.74rem; text-transform: uppercase; letter-spacing: 0.06em; }
td.num { text-align: right; font-variant-numeric: tabular-nums; }
.grade { font-variant-numeric: tabular-nums; }
.grade.low { color: var(--hot); font-weight: 600; }
.grade.mid { color: var(--warm); }
.empty { color: var(--muted); font-style: italic; font-size: 0.9rem; padding: 6px 2px; }
ol.plan { margin: 0; padding-left: 22px; }
ol.plan li { padding: 6px 0; border-bottom: 1px solid var(--line); }
ol.plan li:last-child { border-bottom: none; }
ol.plan .ptitle { font-weight: 600; }
ol.plan .pmeta { color: var(--muted); font-size: 0.82rem; }
ol.plan .pwhen { float: right; font-size: 0.82rem; color: var(--muted); white-space: nowrap; }
ol.plan .pwhen.hot { color: var(--hot); font-weight: 600; }
.chips { margin-top: 8px; display: flex; flex-wrap: wrap; gap: 6px; }
.chip {
  font-size: 0.72rem; border: 1px solid var(--line); border-radius: 999px;
  padding: 2px 9px; color: var(--muted); background: transparent;
}
.chip.sig { border-color: var(--accent); color: var(--accent); }
.doc { margin-bottom: 8px; }
.doc .name { font-weight: 600; font-size: 0.9rem; }
.doc .excerpt { color: var(--muted); font-size: 0.8rem; margin-top: 2px; }
footer { margin-top: 48px; padding-top: 16px; border-top: 1px solid var(--line); color: var(--muted); font-size: 0.76rem; line-height: 1.7; }
.warn { background: color-mix(in srgb, var(--warm) 12%, transparent); border: 1px solid var(--warm); border-radius: 8px; padding: 10px 14px; font-size: 0.84rem; margin-bottom: 10px; }
"""


def esc(value: Any) -> str:
    return html.escape(str(value if value is not None else ""))


def human_due(hours: Optional[float], due_text: Optional[str]) -> str:
    if hours is None:
        return "no date"
    if hours < 0:
        total = -hours
        if total < 1:
            return "{}m overdue".format(int(total * 60) or 1)
        if total < 48:
            return "{:.0f}h overdue".format(total)
        return "{:.0f}d overdue".format(total / 24)
    if hours < 1:
        return "due in {}m".format(int(hours * 60) or 1)
    if hours < 48:
        return "due in {:.0f}h".format(hours)
    return "due in {:.0f}d".format(hours / 24)


KIND_LABEL = {
    "doc": "DOC", "pdf": "PDF", "slides": "SLIDES", "sheet": "SHEET",
    "page": "PAGE", "text": "TEXT", "file": "FILE",
}


def files_html(item: Dict[str, Any]) -> str:
    """The student's own files that appear to belong to this item."""
    files = item.get("files") or []
    if not files:
        return ""
    chips = "".join(
        "<span class='fchip' title='{path}'><span class='fkind'>{kind}</span>{name}</span>".format(
            path=esc(file.get("path") or ""),
            kind=esc(KIND_LABEL.get(file.get("kind") or "file", "FILE")),
            name=esc(file.get("title") or ""),
        )
        for file in files
    )
    return "<div class='dfiles'>Already on this Mac: {}</div>".format(chips)


def item_card(item: Dict[str, Any], tone: str = "") -> str:
    hours = item.get("hours")
    overdue = hours is not None and hours < 0
    when_class = "when hot" if overdue or (hours is not None and hours <= 24) else "when"
    title = esc(item.get("title") or "Untitled")
    url = item.get("url") or ""
    if url.startswith("http"):
        title_html = '<a href="{}">{}</a>'.format(esc(url), title)
    else:
        title_html = title

    meta_bits = []
    if item.get("course"):
        meta_bits.append(str(item["course"]))
    if item.get("points"):
        meta_bits.append("{:g} pts".format(float(item["points"])))
    if item.get("submitted"):
        meta_bits.append("submitted")

    reasons = [r for r in (item.get("reasons") or []) if r]
    why_html = ""
    if reasons:
        why_html = '<div class="why">{}</div>'.format(esc(" · ".join(reasons)))

    return (
        '<div class="card {tone}">'
        '<div class="row"><span class="title">{title}</span>'
        '<span class="{when_class}">{when}</span></div>'
        '<div class="meta">{meta}</div>'
        "{why}"
        "{files}"
        "</div>"
    ).format(
        tone=tone,
        title=title_html,
        when_class=when_class,
        when=esc(human_due(hours, item.get("due"))),
        meta=esc(" · ".join(meta_bits)),
        why=why_html,
        files=files_html(item),
    )


def build(
    briefing: Dict[str, Any],
    cfg: Dict[str, Any],
    *,
    last_sync: Optional[str] = None,
    token_age: Optional[int] = None,
    warnings: Optional[List[str]] = None,
) -> str:
    generated = briefing.get("generated_at")
    stamp = generated.strftime("%A %d %B %Y, %H:%M") if isinstance(generated, datetime) else ""

    parts: List[str] = []
    parts.append("<!doctype html><html lang='en'><head><meta charset='utf-8'>")
    parts.append("<meta name='viewport' content='width=device-width, initial-scale=1'>")
    parts.append("<title>Today — study brief</title><style>{}</style></head><body>".format(CSS))
    parts.append("<div class='wrap'>")

    parts.append("<header><h1>Today</h1>")
    parts.append("<div class='sub'>{}</div></header>".format(esc(stamp)))

    for warning in warnings or []:
        parts.append("<div class='warn'>{}</div>".format(esc(warning)))

    top = briefing.get("top") or []
    if top:
        parts.append("<h2>Start here</h2>")
        parts.append("<ol class='plan'>")
        for item in top:
            hours = item.get("hours")
            hot = hours is not None and hours < 24
            meta_bits = []
            if item.get("course"):
                meta_bits.append(str(item["course"]))
            reasons = [r for r in (item.get("reasons") or []) if r]
            # The due time is already shown on the right; don't repeat it in the subtitle.
            reasons = [
                r
                for r in reasons
                if not r.startswith("due in") and not r.startswith("already overdue")
            ]
            meta = " · ".join(meta_bits)
            if reasons:
                meta = "{} — {}".format(meta, reasons[0]) if meta else reasons[0]
            parts.append(
                "<li><span class='pwhen{hot}'>{when}</span>"
                "<span class='ptitle'>{title}</span><br>"
                "<span class='pmeta'>{meta}</span>{files}</li>".format(
                    hot=" hot" if hot else "",
                    when=esc(human_due(hours, item.get("due"))),
                    title=esc(item.get("title") or "Untitled"),
                    meta=esc(meta),
                    files=files_html(item),
                )
            )
        parts.append("</ol>")

    overdue = briefing.get("overdue") or []
    if overdue:
        parts.append("<h2 class='hot'>Overdue — clear these first</h2>")
        for item in overdue:
            parts.append(item_card(item, tone="hot"))

    urgent = briefing.get("urgent") or []
    parts.append("<h2 class='warm'>Next {} hours</h2>".format(briefing.get("urgent_hours", 48)))
    if urgent:
        for item in urgent:
            parts.append(item_card(item, tone="warm"))
    else:
        parts.append("<div class='empty'>Nothing due in the next two days.</div>")

    week = briefing.get("week") or []
    parts.append("<h2>Rest of the week</h2>")
    if week:
        for item in week:
            parts.append(item_card(item))
    else:
        parts.append("<div class='empty'>Nothing else on the horizon.</div>")

    stale = briefing.get("stale") or []
    if stale:
        extra = ""
        if briefing.get("stale_count", 0) > len(stale):
            extra = " ({} more not shown)".format(briefing["stale_count"] - len(stale))
        parts.append("<h2>Past due, nothing recorded{}</h2>".format(extra))
        parts.append(
            "<div class='empty'>Canvas shows no submission for these, but also no "
            "missing flag — they were probably collected in class. Check before "
            "spending time on them.</div>"
        )
        for item in stale:
            parts.append(item_card(item, tone="muted"))

    courses = briefing.get("courses") or []
    parts.append("<h2>Course pulse</h2>")
    if courses:
        parts.append("<table><tr><th>Course</th><th class='num'>Grade</th></tr>")
        for course in courses:
            score = course.get("current_score")
            grade_class = "grade"
            grade_text = "—"
            if isinstance(score, (int, float)):
                grade_text = "{:.1f}%".format(float(score))
                if float(score) < 70:
                    grade_class = "grade low"
                elif float(score) < 80:
                    grade_class = "grade mid"
            parts.append(
                "<tr><td>{}</td><td class='num'><span class='{}'>{}</span></td></tr>".format(
                    esc(course.get("name") or course.get("course_code") or "Course"),
                    grade_class,
                    esc(grade_text),
                )
            )
        parts.append("</table>")
    else:
        parts.append("<div class='empty'>No courses synced yet.</div>")

    docs = briefing.get("docs") or []
    if docs:
        parts.append("<h2>From your files</h2>")
        for doc in docs:
            signals = doc.get("signals") or []
            if not signals and not doc.get("excerpt"):
                continue
            chips = "".join(
                "<span class='chip sig'>{}</span>".format(esc(signal)) for signal in signals[:6]
            )
            excerpt = doc.get("excerpt") or ""
            excerpt_html = (
                "<div class='excerpt'>{}</div>".format(esc(excerpt[:200])) if excerpt else ""
            )
            parts.append(
                "<div class='card doc'><div class='name'>{}</div>{}"
                "<div class='chips'>{}</div></div>".format(
                    esc(doc.get("title") or "Document"),
                    excerpt_html,
                    chips,
                )
            )

    parts.append("<footer>")
    if last_sync:
        parts.append("Last Canvas sync: {}<br>".format(esc(last_sync)))
    if token_age is not None:
        parts.append(
            "Canvas token is {} days old — Canvas caps these at 30 days.<br>".format(token_age)
        )
    parts.append(
        "Generated locally. Canvas reads are GET-only; your documents are opened "
        "read-only and nothing is uploaded anywhere."
    )
    parts.append("</footer></div></body></html>")
    return "\n".join(parts)
