# canvas-brief

A daily study briefing built from your Canvas data and your own course files. Runs entirely on your Mac.

Two front ends, one engine:

- **Canvas Brief.app** — a desktop window with a dashboard, planner and settings.
- **`python -m canvas_brief`** — the CLI, plus a launchd job that syncs every morning.

```
  Canvas API ──GET only──▶  SQLite (WAL)  ──▶  ranking ──▶  app window
  local docs ──read only──▶       │                    └──▶  brief.html
                                  └── no uploads, no telemetry, no third party
```

## The desktop app

Build and install:

```bash
./build_app.py            # writes /Applications/Canvas Brief.app
./build_app.py --build-only   # or ./dist/Canvas Brief.app
```

**What the app relies on.** The bundle is a thin launcher, not a copy of the
code. `Contents/MacOS/CanvasBrief` is a shell script that runs
`<this folder>/.venv/bin/python3 -m canvas_brief.app`. That means:

| Change | Effect |
| --- | --- |
| Edit a `.py` or UI file | Picked up on next launch — no rebuild |
| Delete or recreate `.venv` | App shows an alert and refuses to start |
| Move or rename this folder | App cannot find the project — same alert |
| Upgrade the system Python | Usually fine; the venv pins its own interpreter |
| Reinstall macOS | Keychain token survives if you restore; venv does not |

The alert tells you to re-run `build_app.py`. Recovery is always that one command.
Bundling Python with PyInstaller would remove the dependency but roughly triples
the app size and makes every code change a rebuild. For a personal tool, a
launcher with a loud failure mode is the better trade.

## Verification, not assumption

These were checked on the built app, not assumed:

**No HTTP server, no listening socket.** pywebview starts its built-in HTTP
server whenever a window is given a *local URL* — even with `http_server=False`.
The condition is in `webview/__init__.py`:

```python
if (http.global_server is None) and (http_server or has_local_urls):
```

Passing `file://` therefore opened a listening port on `127.0.0.1`. The fix:
the UI is inlined into a single HTML string and passed as `html=`, so
`has_local_urls` is False. Confirmed with:

```bash
lsof -a -nP -p $(pgrep -f canvas_brief.app) -iTCP -sTCP:LISTEN
# (no output — nothing is listening)
```

Note `-a` matters: without it, `lsof` ORs `-p` with `-i` and prints every
process on the machine.

**Database contention.** WAL mode plus `busy_timeout=5000` plus a 5-second
sqlite timeout. Verified by holding a write lock in one process while running a
full sync in another: exit code 0, no `database is locked`.

**Keychain from a launchd-like environment.** Verified with an emptied
environment:

```bash
env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin \
  .venv/bin/python -c "from canvas_brief import config; print(len(config.get_token()))"
```

**Bridge surface.** The window only ever loads an inlined local document, and
`Api` exposes a fixed list of methods. Every outbound link is routed through
`open_url()`, which accepts only `http(s)` URLs on your Canvas host or
`*.instructure.com`. A remote page can never inherit the bridge because the
window never navigates away from the local document.

**Screen capture is blocked** by macOS privacy settings on this machine, so the
window was verified by launching it, driving a real refresh through the bridge,
and rendering the same markup in a headless browser against real data.

## Setup

### 1. Canvas token

Canvas → **Account** → **Settings** → **+ New Access Token**. Purpose: anything.
Expiration: 30 days (Canvas caps it).

Store it in Keychain — the app and CLI both read it from there:

```bash
security add-generic-password -a "$USER" -s canvas-token -w 'PASTE_TOKEN' -U
```

Never put it in a file, a URL, or a chat message.

### 2. Canvas URL

In the app's Settings, or:

```bash
python3 -m canvas_brief config --base-url yourschool.instructure.com
```

### 3. Check it

```bash
python3 -m canvas_brief doctor
```

### 4. Schedule

In the app (Settings → Sync schedule), or:

```bash
python3 -m canvas_brief schedule --hour 7 --minute 30
```

Runs `canvas_brief daily` (sync + render) via launchd, whether or not the app is
open. Logs: `~/.config/canvas-brief/logs/`.

## Documents and Drive

The app reads a **folder on disk**, never Google's API. No OAuth, no Drive
scopes, no network calls to Google — so there is nothing for Google to flag, and
nothing leaves the machine.

- **If you use Drive for Desktop**, set the folder to *Mirror* (or mark files
  available offline) so they are truly local, then point the app at that folder
  in Settings.
- **If you don't**, drop syllabi and PDFs into `~/Documents/School`.
- **Stream mode** may fetch a file on access. Use Mirror for guaranteed local reads.

## Security model

| Concern | Handling |
| --- | --- |
| Credentials | macOS Keychain (`canvas-token`). Never in the repo or config |
| Canvas permissions | Tokens inherit full access; the client enforces **GET-only** |
| Documents | Opened `"rb"` only. No write path in `drivescan.py` |
| Network | One host: your school's Canvas. No analytics, no update checks |
| Local data | `~/.config/canvas-brief/`, deletable in Settings |
| Calendar | Sessions are local suggestions; nothing is ever added to Calendar |

## Commands

| Command | Purpose |
| --- | --- |
| `doctor` | Token, URL, network, permissions |
| `sync` | Pull courses, assignments, planner; scan documents |
| `brief` | Render `brief.html` (`--open`) |
| `daily` | Sync then render — what the scheduler runs |
| `schedule` | Install/remove the launchd job |
| `config` | `--base-url`, `--docs-dir`, `--show` |
| `python -m canvas_brief.app` | Launch the window directly |
| `python -m canvas_brief.app --selftest` | Launch, click Refresh, report, quit |

## Ranking, honestly

Arithmetic, not a model. Urgency from the due date × weight by type of work,
plus bonuses for missing submissions, points at stake, and a course grade under
80%. Every suggestion shows its reason.

A past-due item is **not** treated as overdue. Canvas grades most work; anything
graded or submitted is done and disappears. Only Canvas' own missing flag drives
the missing list. Ambiguous past-due items are shown separately, muted.

## Limits

- Token expires every 30 days; the app warns at 25.
- Some schools disable student API access — `doctor` returns 403. Fallback is the
  Canvas ICS calendar feed, which needs no token but carries less detail.
- Scanned PDFs need OCR. Text-layer PDFs, DOCX, PPTX, XLSX, RTF, HTML and plain
  text work without external binaries.
- Course percentages are computed from graded items when Canvas publishes none;
  those are marked with `*` in the app.

## Development

```bash
python3 -m venv .venv && .venv/bin/pip install pywebview
python3 -m compileall canvas_brief
python3 -m unittest discover -s tests -v      # 24 tests
python3 tools/make_icon.py                    # regenerate assets/AppIcon.icns
```
