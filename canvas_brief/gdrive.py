"""Read Google Docs / Sheets / Slides by exporting them through the Drive API.

Why this exists
---------------
A Google Doc is not a file. Drive for desktop leaves a 181-byte pointer on
disk, so a filesystem scanner can never read one. The only way to get the text
is to ask Google to export it, which is what this module does.

Why the device flow
-------------------
The usual "installed app" OAuth dance needs a loopback web server on
127.0.0.1 to catch the redirect. This app deliberately opens no sockets, so we
use Google's device authorization grant instead: we show a short code, you
enter it in your browser, and we poll. No server, no port, ever.

What is stored, and where
-------------------------
Nothing sensitive touches a file. The client id, client secret and refresh
token live together in one macOS Keychain item (service "google-drive-token").
The access token is kept in memory for the duration of a sync and discarded.

Scope: drive.readonly. Read-only. This module has no upload, no write, no
delete path. If Google or your school blocks the app, the error is surfaced
verbatim rather than hidden.
"""

from __future__ import annotations

import hashlib
import json
import os
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Callable, Dict, List, Optional

from . import store
from .priority import find_signals

GOOGLE_KEYCHAIN_SERVICE = "google-drive-token"

DEVICE_CODE_URL = "https://oauth2.googleapis.com/device/code"
TOKEN_URL = "https://oauth2.googleapis.com/token"
DRIVE_FILES_URL = "https://www.googleapis.com/drive/v3/files"
DRIVE_EXPORT_URL = "https://www.googleapis.com/drive/v3/files/{file_id}/export"

# Read-only. This is the narrowest scope that can export Docs.
SCOPE = "https://www.googleapis.com/auth/drive.readonly"

# Google-native types we can turn into text, and how.
EXPORT_TYPES = {
    "application/vnd.google-apps.document": "text/plain",
    "application/vnd.google-apps.spreadsheet": "text/csv",
    "application/vnd.google-apps.presentation": "text/plain",
}

# Synthetic path prefix. These rows live in the same `docs` table as local
# files so the briefing, planner and ranking treat them identically, but the
# prefix makes it obvious they are not on disk and keeps prune_docs off them.
PATH_PREFIX = "gdrive://"

MAX_EXPORT_BYTES = 4 * 1024 * 1024
DEFAULT_MAX_FILES = 2000


class GoogleError(Exception):
    """Something Google said no to. The message is meant to be shown to a human."""


# --------------------------------------------------------------------- http


def _request(
    url: str,
    data: Optional[Dict[str, str]] = None,
    headers: Optional[Dict[str, str]] = None,
    timeout: int = 45,
    method: Optional[str] = None,
) -> Dict[str, Any]:
    body = urllib.parse.urlencode(data).encode("utf-8") if data is not None else None
    request = urllib.request.Request(url, data=body, method=method or ("POST" if body else "GET"))
    request.add_header("User-Agent", "canvas-brief/0.3 (local personal tool)")
    for key, value in (headers or {}).items():
        request.add_header(key, value)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            payload = response.read()
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")[:500]
        raise GoogleError("HTTP {} from Google: {}".format(exc.code, detail))
    except urllib.error.URLError as exc:
        raise GoogleError("Could not reach Google: {}".format(exc.reason))
    try:
        return json.loads(payload.decode("utf-8"))
    except ValueError:
        raise GoogleError("Google returned something that was not JSON")


# ------------------------------------------------------------------- keychain


def load_credentials() -> Optional[Dict[str, Any]]:
    """Read the stored client id, secret and refresh token from the Keychain."""
    env = os.environ.get("CANVAS_BRIEF_GOOGLE_CREDENTIALS")
    if env and env.strip():
        try:
            return json.loads(env)
        except ValueError:
            return None
    try:
        result = subprocess.run(
            ["security", "find-generic-password", "-s", GOOGLE_KEYCHAIN_SERVICE, "-w"],
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode != 0 or not result.stdout.strip():
        return None
    try:
        return json.loads(result.stdout.strip())
    except ValueError:
        return None


def save_credentials(credentials: Dict[str, Any]) -> None:
    """Store them in the login Keychain. Never written to a file by this app."""
    payload = json.dumps(credentials)
    try:
        subprocess.run(
            [
                "security",
                "add-generic-password",
                "-a",
                os.environ.get("USER", ""),
                "-s",
                GOOGLE_KEYCHAIN_SERVICE,
                "-w",
                payload,
                "-U",
            ],
            check=True,
            capture_output=True,
            timeout=20,
        )
    except (subprocess.CalledProcessError, OSError, subprocess.SubprocessError) as exc:
        raise GoogleError("Could not save credentials to Keychain: {}".format(exc))


def clear_credentials() -> None:
    try:
        subprocess.run(
            ["security", "delete-generic-password", "-s", GOOGLE_KEYCHAIN_SERVICE],
            capture_output=True,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        pass


def connected() -> bool:
    return bool(load_credentials())


# -------------------------------------------------------------- device flow


def request_device_code(client_id: str) -> Dict[str, Any]:
    payload = _request(
        DEVICE_CODE_URL,
        data={"client_id": client_id, "scope": SCOPE},
    )
    if "device_code" not in payload:
        raise GoogleError("Google refused the device code request: {}".format(payload))
    return payload


def poll_for_token(
    client_id: str,
    client_secret: str,
    device_code: str,
    interval: int = 5,
    expires_in: int = 1800,
    on_notice: Optional[Callable[[str], None]] = None,
) -> Dict[str, Any]:
    """Poll until the user approves in the browser, or the code expires."""
    notice = on_notice or (lambda message: None)
    deadline = time.time() + max(60, int(expires_in))
    wait = max(3, int(interval))

    while time.time() < deadline:
        time.sleep(wait)
        try:
            payload = _request(
                TOKEN_URL,
                data={
                    "client_id": client_id,
                    "client_secret": client_secret,
                    "device_code": device_code,
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                },
            )
        except GoogleError as exc:
            # A 400 carrying authorization_pending is normal, not fatal.
            if "authorization_pending" in str(exc):
                continue
            if "slow_down" in str(exc):
                wait += 5
                continue
            raise

        if "access_token" in payload:
            return payload
        error = payload.get("error")
        if error == "authorization_pending":
            continue
        if error == "slow_down":
            wait += 5
            continue
        if error == "access_denied":
            raise GoogleError("You denied access, or your school blocks this app.")
        if error == "expired_token":
            raise GoogleError("The code expired. Start again.")
        if error:
            raise GoogleError("Google returned: {} ({})".format(error, payload.get("error_description") or ""))

    raise GoogleError("Timed out waiting for approval.")


def refresh_access_token(credentials: Dict[str, Any]) -> str:
    payload = _request(
        TOKEN_URL,
        data={
            "client_id": credentials.get("client_id", ""),
            "client_secret": credentials.get("client_secret", ""),
            "refresh_token": credentials.get("refresh_token", ""),
            "grant_type": "refresh_token",
        },
    )
    token = payload.get("access_token")
    if not token:
        error = payload.get("error", "unknown_error")
        if error == "invalid_grant":
            raise GoogleError("Access was revoked or expired. Run the connect step again.")
        raise GoogleError("Could not refresh the Google token: {}".format(payload))
    return token


# ------------------------------------------------------------------ drive


def list_native_files(
    access_token: str,
    max_files: int = DEFAULT_MAX_FILES,
    on_progress: Optional[Callable[[int], None]] = None,
) -> List[Dict[str, Any]]:
    """Every Google-native document the account can see, newest first.

    Only Docs/Sheets/Slides: uploaded PDFs and DOCX on Drive are ordinary files
    and are handled by the local folder scan instead.
    """
    files: List[Dict[str, Any]] = []
    page_token: Optional[str] = None
    query = " or ".join(
        "mimeType='{}'".format(mime) for mime in sorted(EXPORT_TYPES)
    )
    query = "({}) and trashed=false".format(query)

    while True:
        params = {
            "q": query,
            "fields": "nextPageToken,files(id,name,mimeType,modifiedTime,size,parents)",
            "pageSize": "1000",
        }
        if page_token:
            params["pageToken"] = page_token
        url = DRIVE_FILES_URL + "?" + urllib.parse.urlencode(params)
        payload = _request(url, headers={"Authorization": "Bearer " + access_token})
        for item in payload.get("files") or []:
            files.append(item)
            if len(files) >= max_files:
                return files
        if on_progress:
            on_progress(len(files))
        page_token = payload.get("nextPageToken")
        if not page_token:
            break
    return files


def export_text(access_token: str, file_id: str, export_mime: str) -> str:
    url = DRIVE_EXPORT_URL.format(file_id=urllib.parse.quote(file_id, safe="")) + "?" + urllib.parse.urlencode(
        {"mimeType": export_mime}
    )
    request = urllib.request.Request(url)
    request.add_header("Authorization", "Bearer " + access_token)
    request.add_header("User-Agent", "canvas-brief/0.3 (local personal tool)")
    try:
        with urllib.request.urlopen(request, timeout=90) as response:
            raw = response.read(MAX_EXPORT_BYTES)
    except urllib.error.HTTPError as exc:
        if exc.code in (403, 404):
            # A file you can see in a listing but cannot export: shared-drive
            # restriction, or a binary that slipped the query. Skip it quietly.
            return ""
        detail = exc.read().decode("utf-8", errors="replace")[:300]
        raise GoogleError("Export failed for {}: HTTP {} {}".format(file_id, exc.code, detail))
    except urllib.error.URLError as exc:
        raise GoogleError("Export failed for {}: {}".format(file_id, exc.reason))

    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        text = raw.decode("latin-1", errors="replace")
    return text


# ------------------------------------------------------------------- sync


def _epoch(iso: Optional[str]) -> float:
    if not iso:
        return 0.0
    try:
        from datetime import datetime, timezone

        cleaned = iso.replace("Z", "+00:00")
        return datetime.fromisoformat(cleaned).replace(tzinfo=timezone.utc).timestamp()
    except (TypeError, ValueError):
        return 0.0


def sync(
    conn: Any,
    cfg: Dict[str, Any],
    progress: Optional[Callable[[str], None]] = None,
    max_files: Optional[int] = None,
) -> Dict[str, Any]:
    """Export Google-native documents into the local docs table.

    Exports cost one API call each, so a document is only re-exported when its
    modifiedTime moved. That makes the second run cheap even with a thousand
    files.
    """
    note = progress or (lambda message: None)
    credentials = load_credentials()
    if not credentials:
        raise GoogleError("Not connected to Google. Run the connect step first.")

    limit = int(max_files or cfg.get("google_max_files") or DEFAULT_MAX_FILES)
    access_token = refresh_access_token(credentials)

    note("Listing Google Docs, Sheets and Slides...")
    files = list_native_files(access_token, max_files=limit)
    note("Found {} Google documents".format(len(files)))

    known = store.doc_index(conn)
    rows: List[Dict[str, Any]] = []
    exported = 0
    skipped = 0
    failed: List[str] = []

    for index, item in enumerate(files, start=1):
        file_id = item.get("id")
        mime = item.get("mimeType")
        if not file_id or mime not in EXPORT_TYPES:
            continue
        path = PATH_PREFIX + file_id
        modified = _epoch(item.get("modifiedTime"))

        prior = known.get(path)
        if prior and prior.get("mtime") and abs(float(prior["mtime"]) - modified) < 0.5:
            skipped += 1
            continue

        try:
            text = export_text(access_token, file_id, EXPORT_TYPES[mime])
        except GoogleError as exc:
            failed.append("{}: {}".format(item.get("name") or file_id, exc))
            continue

        if not text.strip():
            # Unreadable or empty (e.g. an image-only doc). Record it so we do
            # not retry it every sync, but with no text.
            rows.append(
                {
                    "path": path,
                    "title": item.get("name") or "",
                    "mtime": modified,
                    "size": 0,
                    "sha256": hashlib.sha256(
                        "{}:{}".format(file_id, modified).encode("utf-8")
                    ).hexdigest(),
                    "excerpt": "",
                    "signals": [],
                }
            )
            continue

        rows.append(
            {
                "path": path,
                "title": item.get("name") or "",
                "mtime": modified,
                "size": len(text),
                "sha256": hashlib.sha256(text.encode("utf-8", errors="replace")).hexdigest(),
                "excerpt": text[:4000],
                "signals": find_signals(text),
            }
        )
        exported += 1
        if index % 25 == 0:
            note("Exported {}/{} ...".format(index, len(files)))

    if rows:
        store.upsert_docs(conn, rows)

    store.set_meta(
        conn,
        "google_sync",
        {
            "at": time.time(),
            "total": len(files),
            "exported": exported,
            "unchanged": skipped,
            "failed": len(failed),
        },
    )

    return {
        "ok": True,
        "total": len(files),
        "exported": exported,
        "unchanged": skipped,
        "failed": failed,
    }


def forget(conn: Any) -> int:
    """Drop every exported Google document row and delete the credentials."""
    cursor = conn.execute("DELETE FROM docs WHERE path LIKE ?", (PATH_PREFIX + "%",))
    conn.commit()
    clear_credentials()
    return int(cursor.rowcount or 0)
