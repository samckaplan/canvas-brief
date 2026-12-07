"""Match local documents to Canvas assignments, and search them.

The point of the briefing is to say "this thing is already on your Mac, here it
is, and it is due soon". That needs two small, explainable operations:

* ``match``  - given an assignment title, find the few files that are probably
  its source material or the student's draft.
* ``search`` - plain keyword search over file names and extracted text.

Both are deliberately simple arithmetic over word hits. No model, no network,
no guessing: every match can be explained by the words that overlapped, and the
UI shows them.
"""

from __future__ import annotations

import re
from typing import Any, Dict, Iterable, List, Optional

# Words too common to tell two school files apart. Kept short on purpose: a
# token we drop can never create a match, so dropping too much is the safer
# mistake.
STOPWORDS = {
    "the", "and", "for", "with", "your", "you", "this", "that", "from", "copy",
    "of", "a", "an", "to", "in", "on", "at", "by", "my", "our", "we", "is",
    "are", "be", "as", "it", "or", "if", "do", "done", "new", "untitled",
    "part", "final", "project", "unit", "quiz", "test", "exam", "essay",
    "assignment", "work", "worksheet", "activity", "doc", "document", "file",
    "pdf", "draft", "student", "name", "date", "period", "class", "grade",
    "week", "day", "chapter", "lesson", "homework", "hw", "notes", "review",
    "guide", "study", "practice", "page", "pages", "sheet", "template",
}

_WORD = re.compile(r"[^\W_]+", re.UNICODE)


def terms(text: str) -> List[str]:
    """Significant words, in order, without duplicates."""
    words = [w for w in _WORD.findall((text or "").lower()) if len(w) > 2]
    keep = [w for w in words if w not in STOPWORDS]
    # If the title was nothing but stopwords ("Final Project"), fall back to the
    # raw words rather than matching nothing at all.
    chosen = keep or [w for w in words if len(w) > 3]
    seen = set()
    out = []
    for word in chosen:
        if word not in seen:
            seen.add(word)
            out.append(word)
    return out[:12]


def _has(word: str, haystack: str) -> bool:
    """Whole-word containment, so 'art' does not match 'start'."""
    start = 0
    while True:
        index = haystack.find(word, start)
        if index < 0:
            return False
        before = haystack[index - 1] if index else " "
        after_index = index + len(word)
        after = haystack[after_index] if after_index < len(haystack) else " "
        if not before.isalnum() and not after.isalnum():
            return True
        start = index + 1


def _snippet(text: str, words: Iterable[str], width: int = 180) -> str:
    """A readable slice of the document around the first hit."""
    body = re.sub(r"\s+", " ", text or "").strip()
    if not body:
        return ""
    lowered = body.lower()
    position = -1
    for word in words:
        found = lowered.find(word)
        if found >= 0 and (position < 0 or found < position):
            position = found
    if position < 0:
        return body[:width] + ("…" if len(body) > width else "")
    start = max(0, position - width // 3)
    end = min(len(body), start + width)
    piece = body[start:end].strip()
    return ("…" if start else "") + piece + ("…" if end < len(body) else "")


def _kind(path: str) -> str:
    from . import native

    if native.is_native_path(path):
        parsed = native.split_path(path)
        kind = parsed[0] if parsed else ""
        return {
            "document": "doc",
            "spreadsheet": "sheet",
            "presentation": "slides",
            "form": "form",
            "drawing": "drawing",
        }.get(kind, "drive")
    suffix = (path.rsplit(".", 1)[-1] if "." in path else "").lower()
    return {
        "docx": "doc",
        "doc": "doc",
        "pdf": "pdf",
        "pptx": "slides",
        "ppt": "slides",
        "xlsx": "sheet",
        "xls": "sheet",
        "csv": "sheet",
        "html": "page",
        "txt": "text",
        "md": "text",
    }.get(suffix, "file")


def _public(doc: Dict[str, Any], score: int, hits: List[str], snippet: str) -> Dict[str, Any]:
    from . import native

    path = str(doc.get("path") or "")
    is_drive = native.is_native_path(path)
    url = doc.get("url") or (native.url_for(path) if is_drive else "")
    return {
        "path": path,
        "title": doc.get("title") or path.rsplit("/", 1)[-1],
        "folder": path.rsplit("/", 1)[0] if ("/" in path and not is_drive) else "",
        "kind": _kind(path),
        "score": score,
        "hits": hits[:4],
        "snippet": snippet,
        "modified": doc.get("mtime") or 0,
        "url": url or "",
        "is_drive": is_drive,
    }


def _numbers(text: str) -> set:
    return {w for w in _WORD.findall((text or "").lower()) if w.isdigit()}


def match(
    docs: List[Dict[str, Any]],
    title: str,
    course: str = "",
    limit: int = 3,
) -> List[Dict[str, Any]]:
    """Files that plausibly belong to one assignment.

    Rules, in order of weight:

    * a title word inside the *file name* is strong evidence  (4 points)
    * a title word anywhere in the extracted text is weaker  (1 point)

    Guard rails learned from real data:

    * one shared word is not enough, or "Step 5: Artist Statement" pulls in
      every other file containing "statement". Two distinct words are required,
      unless the assignment name is itself a single distinctive word
      ("Macbeth"), where one hit is the whole signal.
    * a number in the file name that the assignment does not mention is a
      warning sign: "Step 6" should not surface a "Step 5" file unpenalised.
    """
    words = terms(title)
    if not words:
        return []
    course_words = set(terms(course)) - {"class", "school"}
    wanted_numbers = _numbers(title)
    single_strong = len(words) == 1 and len(words[0]) >= 6

    scored: List[tuple] = []
    for doc in docs:
        name = str(doc.get("title") or "").lower()
        body = str(doc.get("excerpt") or "").lower()
        if not name and not body:
            continue
        name_hits = [w for w in words if _has(w, name)]
        body_hits = [w for w in words if w not in name_hits and _has(w, body)]
        hits = name_hits + body_hits
        # Body-only evidence needs three separate words; two is usually a
        # coincidence ("step" + "statement" in an unrelated file).
        if not name_hits and len(body_hits) < 3:
            continue
        if len(hits) < 2 and not (single_strong and name_hits):
            continue
        score = 4 * len(name_hits) + len(body_hits)
        if course_words and any(_has(w, name) for w in course_words):
            score += 2
        stray = _numbers(name) - wanted_numbers
        if stray and wanted_numbers:
            score -= 4
        if score < 2:
            continue
        snippet = _snippet(body, hits)
        scored.append((score, len(name_hits), doc, hits, snippet))

    scored.sort(key=lambda item: (-item[0], -float(item[2].get("mtime") or 0)))
    return [_public(doc, score, hits, snippet) for score, _, doc, hits, snippet in scored[:limit]]


def search(
    docs: List[Dict[str, Any]],
    query: str,
    limit: int = 25,
) -> List[Dict[str, Any]]:
    """Keyword search: all words must appear somewhere, name hits rank higher."""
    words = terms(query) or [w for w in _WORD.findall((query or "").lower()) if len(w) > 1]
    if not words:
        return []
    results: List[tuple] = []
    for doc in docs:
        name = str(doc.get("title") or "").lower()
        body = str(doc.get("excerpt") or "").lower()
        name_hits = [w for w in words if _has(w, name)]
        body_hits = [w for w in words if w not in name_hits and _has(w, body)]
        if len(name_hits) + len(body_hits) < len(words):
            continue  # every word must be present, like a search box should be
        score = 6 * len(name_hits) + 2 * len(body_hits)
        hits = name_hits + body_hits
        results.append((score, doc, hits, _snippet(body, hits)))
    results.sort(key=lambda item: (-item[0], -float(item[1].get("mtime") or 0)))
    return [_public(doc, score, hits, snippet) for score, doc, hits, snippet in results[:limit]]


def count_indexed(docs: List[Dict[str, Any]]) -> Dict[str, int]:
    counts: Dict[str, int] = {}
    for doc in docs:
        kind = _kind(str(doc.get("path") or ""))
        counts[kind] = counts.get(kind, 0) + 1
    return counts
