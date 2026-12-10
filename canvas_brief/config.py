from __future__ import annotations

import json
import os
import subprocess
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

APP_NAME = "canvas-brief"
KEYCHAIN_SERVICE = "canvas-token"


def home() -> Path:
    """Where this app keeps its own state. Override with CANVAS_BRIEF_HOME."""
    override = os.environ.get("CANVAS_BRIEF_HOME")
    return Path(override) if override else Path.home() / ".config" / APP_NAME


def config_path() -> Path:
    return home() / "config.json"


def db_path() -> Path:
    return home() / "canvas.db"


def brief_path() -> Path:
    return home() / "brief.html"


DEFAULTS: Dict[str, Any] = {
    "canvas_base_url": "",
    "docs_dirs": [],
    "docs_rescan_minutes": 0,
    "ingest_from": [],
    "ingest_to": "",
    "google_enabled": False,
    "google_max_files": 2000,
    "urgent_hours": 48,
    "week_days": 7,
    "token_added_at": None,
    "last_sync_at": None,
    # launchd label; overridable so a fork does not collide with an install
    "launch_agent_label": "com.canvasbrief.app",
}


def load() -> Dict[str, Any]:
    cfg: Dict[str, Any] = dict(DEFAULTS)
    path = config_path()
    if path.exists():
        try:
            stored = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(stored, dict):
                cfg.update(stored)
        except (json.JSONDecodeError, OSError):
            # A corrupt config should never take the whole tool down.
            pass
    cfg["_path"] = str(path)
    return cfg


def save(cfg: Dict[str, Any]) -> Path:
    path = config_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    clean = {k: v for k, v in cfg.items() if not k.startswith("_")}
    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(clean, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    tmp.replace(path)
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass
    return path


def get_token() -> Optional[str]:
    """Resolve the Canvas token without ever writing it to disk ourselves.

    Order: environment variable, then the macOS Keychain. We never read a token
    out of config.json or any file inside the repository.
    """
    env = os.environ.get("CANVAS_TOKEN")
    if env and env.strip():
        return env.strip()

    try:
        result = subprocess.run(
            ["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"],
            capture_output=True,
            text=True,
            timeout=10,
        )
        if result.returncode == 0:
            token = result.stdout.strip()
            if token:
                return token
    except (OSError, subprocess.SubprocessError):
        pass

    return None


def token_age_days(cfg: Dict[str, Any]) -> Optional[int]:
    """How long ago the token was registered. Canvas does not expose expiry via
    the API, so we track it locally and remind the user before the 30-day cap."""
    added = cfg.get("token_added_at")
    if not added:
        return None
    try:
        return int((time.time() - float(added)) / 86400)
    except (TypeError, ValueError):
        return None


def mark_token_registered(cfg: Dict[str, Any]) -> None:
    if not cfg.get("token_added_at"):
        cfg["token_added_at"] = time.time()


def normalize_base_url(raw: str) -> str:
    """Accept 'school.instructure.com', 'https://school.instructure.com/' or a
    full 'https://school.instructure.com/courses/123' pasted URL."""
    url = (raw or "").strip()
    if not url:
        return ""
    if "://" not in url:
        url = "https://" + url
    # Keep only scheme + host; drop any path, query or trailing slash.
    scheme, _, rest = url.partition("://")
    host = rest.split("/", 1)[0]
    return "{}://{}".format(scheme, host)
