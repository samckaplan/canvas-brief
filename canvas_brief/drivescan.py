"""Read-only scanner for a local documents folder.

Why this rather than the Google Drive API: Drive for Desktop (or iCloud Drive, or
Dropbox) already keeps real files on this disk. Reading that folder means no
OAuth, no API quota, no third-party traffic, and nothing that looks like
automation to Google. The only thing leaving this machine is HTTPS to Canvas.

Hard guarantee: every file is opened with mode "rb". There is no write path in
this module, and the scanner refuses to follow symlinks that escape the root.
"""

from __future__ import annotations

import hashlib
import os
from pathlib import Path
from typing import Callable, Dict, Iterable, List, Optional

from . import docs as docio
from .priority import find_signals

SKIP_DIRS = {
    ".git",
    ".svn",
    "node_modules",
    "__pycache__",
    ".Trash",
    ".thumbnails",
    "tmp",
}

# Files that are local caches, not coursework.
SKIP_SUFFIXES = {".tmp", ".lock", ".part", ".crdownload", ".icloud"}


def candidate_roots() -> List[Path]:
    """Well-known places a sync client might put school files."""
    home = Path.home()
    candidates = [
        home / "Library" / "CloudStorage",
        home / "Library" / "Mobile Documents" / "com~apple~CloudDocs",
        home / "Google Drive",
        home / "Dropbox",
        home / "OneDrive",
        home / "Documents",
        home / "Desktop",
        home / "Downloads",
    ]
    return [path for path in candidates if path.exists()]


def discover(max_depth: int = 4) -> List[Dict[str, object]]:
    """List folders that look like they hold coursework, so the user can pick one.

    Heuristic only: folder name mentions school-ish words, or it contains a
    decent number of documents. Never reads file contents here.
    """
    hints = ("course", "class", "school", "college", "uni", "semester", "syllab", "assign", "homework")
    found: List[Dict[str, object]] = []

    for root in candidate_roots():
        base_depth = len(root.parts)
        for current, dirnames, filenames in os.walk(str(root), followlinks=False):
            depth = len(Path(current).parts) - base_depth
            if depth >= max_depth:
                dirnames[:] = []
                continue
            dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS and not d.startswith(".")]

            doc_count = sum(
                1
                for name in filenames
                if Path(name).suffix.lower() in docio.DOC_EXTENSIONS
            )
            name_lower = Path(current).name.lower()
            looks_school = any(hint in name_lower for hint in hints)

            if doc_count >= 3 or (looks_school and doc_count >= 1):
                found.append(
                    {
                        "path": current,
                        "docs": doc_count,
                        "reason": "name looks academic"
                        if looks_school
                        else "{} documents".format(doc_count),
                    }
                )
    found.sort(key=lambda item: (-int(item["docs"]), str(item["path"])))
    return found[:40]


def scan(
    roots: Iterable[str],
    known_hashes: Optional[Dict[str, str]] = None,
    on_doc: Optional[Callable[[Dict[str, object]], None]] = None,
    max_files: int = 5000,
) -> List[Dict[str, object]]:
    """Walk the given folders and return metadata + an excerpt for each document.

    Unchanged files (same sha256) are returned with excerpt '' so the caller can
    skip re-extracting text on every run.
    """
    known = known_hashes or {}
    results: List[Dict[str, object]] = []
    seen = 0

    for root_text in roots:
        root = Path(root_text).expanduser()
        if not root.exists() or not root.is_dir():
            continue
        root_resolved = root.resolve()

        for current, dirnames, filenames in os.walk(str(root), followlinks=False):
            dirnames[:] = [
                d
                for d in dirnames
                if d not in SKIP_DIRS and not d.startswith(".")
            ]
            for name in sorted(filenames):
                if seen >= max_files:
                    return results
                suffix = Path(name).suffix.lower()
                if suffix not in docio.DOC_EXTENSIONS or suffix in SKIP_SUFFIXES:
                    continue
                if name.startswith("~$") or name.startswith("."):
                    continue

                path = Path(current) / name
                try:
                    resolved = path.resolve()
                except OSError:
                    continue
                if root_resolved not in resolved.parents and resolved != root_resolved:
                    continue  # symlink pointing outside the allowed root
                if not resolved.is_file():
                    continue

                seen += 1
                try:
                    stat = path.stat()
                except OSError:
                    continue

                digest = _hash_file(path)
                if not digest:
                    continue

                excerpt = ""
                signals: List[str] = []
                if known.get(str(path)) != digest:
                    text = docio.extract_text(path)
                    if text:
                        excerpt = text[:1200]
                        signals = find_signals(text)

                results.append(
                    {
                        "path": str(path),
                        "title": path.stem,
                        "mtime": stat.st_mtime,
                        "size": stat.st_size,
                        "sha256": digest,
                        "excerpt": excerpt,
                        "signals": signals,
                    }
                )
                if on_doc is not None:
                    on_doc(results[-1])

    return results


def _hash_file(path: Path, chunk: int = 1 << 20) -> str:
    digest = hashlib.sha256()
    try:
        with open(str(path), "rb") as handle:  # read-only, always
            while True:
                block = handle.read(chunk)
                if not block:
                    break
                digest.update(block)
    except OSError:
        return ""
    return digest.hexdigest()
