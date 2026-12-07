"""Copy documents out of a synced folder into a local one.

Why this exists
---------------
Reading a cloud folder directly works, but only for processes macOS trusts.
A launchd job is refused access to ~/Library/CloudStorage and to ~/Documents,
so a background rescan of those folders sees nothing. Home-root folders are not
protected, so copying documents into one — ~/School — makes them readable by the
scheduler with no permission grants at all.

This never deletes anything and never overwrites a newer local file. It only
copies documents (never executables, media or archives), skips files the cloud
has not downloaded yet, and skips anything already present with the same size
and mtime.
"""

from __future__ import annotations

import os
import shutil
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

from . import docs as docio
from .drivescan import SKIP_DIRS, SKIP_SUFFIXES, is_cloud_placeholder


def copy_documents(
    sources: List[str],
    dest_root: str,
    progress: Optional[Callable[[str], None]] = None,
    max_files: int = 5000,
) -> Dict[str, Any]:
    note = progress or (lambda message: None)
    dest = Path(dest_root).expanduser()
    dest.mkdir(parents=True, exist_ok=True)

    copied = 0
    skipped_same = 0
    skipped_cloud = 0
    skipped_big = 0
    skipped_newer = 0
    failed: List[str] = []
    seen = 0

    for source_text in sources:
        source = Path(source_text).expanduser()
        if not source.is_dir():
            continue
        for current, dirnames, filenames in os.walk(str(source)):
            dirnames[:] = [
                d for d in dirnames if d not in SKIP_DIRS and not d.startswith(".")
            ]
            for name in sorted(filenames):
                if seen >= max_files:
                    break
                if name.startswith("~$") or name.startswith("."):
                    continue
                suffix = Path(name).suffix.lower()
                if suffix not in docio.DOC_EXTENSIONS or suffix in SKIP_SUFFIXES:
                    continue

                src = Path(current) / name
                seen += 1

                if is_cloud_placeholder(src):
                    skipped_cloud += 1
                    continue
                if not src.is_file():
                    continue

                try:
                    stat = src.stat()
                except OSError:
                    continue
                if stat.st_size > docio.MAX_BYTES:
                    skipped_big += 1
                    continue

                try:
                    relative = src.relative_to(source)
                except ValueError:
                    relative = Path(name)
                out = dest / relative

                # Never overwrite something newer; only fill gaps and update
                # when the cloud really moved on.
                if out.exists():
                    try:
                        existing = out.stat()
                        same = existing.st_size == stat.st_size and abs(
                            existing.st_mtime - stat.st_mtime
                        ) < 1.0
                        if same:
                            skipped_same += 1
                            continue
                        # The local copy is strictly newer than the cloud one:
                        # keep it rather than clobber a local edit.
                        if existing.st_mtime > stat.st_mtime + 1.0:
                            skipped_newer += 1
                            continue
                    except OSError:
                        pass

                out.parent.mkdir(parents=True, exist_ok=True)
                try:
                    shutil.copy2(str(src), str(out))
                    copied += 1
                except OSError as exc:
                    failed.append("{}: {}".format(relative, exc))

            if seen >= max_files:
                break

    note(
        "ingest: {} copied, {} already current, {} not downloaded, {} too large".format(
            copied, skipped_same, skipped_cloud, skipped_big
        )
    )
    return {
        "ok": True,
        "copied": copied,
        "unchanged": skipped_same,
        "cloud_only": skipped_cloud,
        "too_large": skipped_big,
        "newer_local": skipped_newer,
        "failed": failed,
        "destination": str(dest),
    }
