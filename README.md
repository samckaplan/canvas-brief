# canvas-brief

A daily study briefing built from your Canvas data and your own course files. Runs entirely on your Mac.

```
   Canvas API  ──GET only──▶  local SQLite  ──▶  ranking  ──▶  ~/.config/canvas-brief/brief.html
   local docs  ──read only──▶       │
                                    └── no uploads, no telemetry, no account with anyone
```

## What it does

Every morning it produces a single page that answers three questions:

1. **What is actually due, and what did I miss?** Overdue items first, then the next 48 hours, then the rest of the week.
2. **What deserves my attention?** Items are ranked by due-date urgency, type of work (an exam is not a discussion post), points at stake, and how your current grade in that course is doing. Every ranking comes with a plain-language reason.
3. **What do my own files say?** It reads a folder of course documents, pulls out dates and topic words ("Midterm 2", "Chapter 4", "study guide"), and surfaces them.

## Security model

This matters, so it is spelled out rather than implied.

| Concern | How it is handled |
| --- | --- |
| Credentials | Canvas token lives in the **macOS Keychain** (`canvas-token`). Never in this repo, never in a config file. |
| Canvas permissions | Canvas tokens inherit full account access. The client enforces **GET-only** — it cannot submit, delete, or post, even by accident. |
| Documents | Opened **`"rb"` only**. There is no write path in `drivescan.py`. Symlinks escaping the configured folder are refused. |
| Network | One host only: your school's Canvas instance. No analytics, no crash reporting, no update checks. |
| Google Drive | Not used. Drive for Desktop already keeps real files on disk, so its folder is read like any other folder. No OAuth, no API calls, nothing that looks like automation to Google. |
| Blast radius | Canvas caps personal tokens at 30 days. Revocation is one click. |

## Setup

### 1. Create a Canvas token

Canvas → **Account** → **Settings** → **+ New Access Token**.

- Purpose: `Local personal study planner`
- Expiration: the maximum (30 days)

Copy it, then store it yourself in the Keychain:

```bash
security add-generic-password -a "$USER" -s canvas-token -w 'PASTE_TOKEN_HERE' -U
```

That is the only place the token should ever exist. Do not paste it into a file, a URL, a screenshot, or a chat.

### 2. Point it at your school

```bash
cd ~/AgentWorkspace/documents/canvas-brief
python3 -m canvas_brief config --base-url yourschool.instructure.com
```

### 3. Verify before trusting it

```bash
python3 -m canvas_brief doctor
```

This checks the token, calls `/api/v1/users/self`, counts your courses and planner items, and reports the remaining rate limit. If your school blocks student API access you will see a 403 here, and `planner/items` will be the first thing to fail.

### 4. Add your documents folder (optional)

```bash
python3 -m canvas_brief config --docs-dir ~/Library/CloudStorage/GoogleDrive-you/My\ Drive/School
```

Find candidates automatically:

```bash
python3 -c "from canvas_brief import drivescan; import json; print(json.dumps(drivescan.discover(), indent=2))"
```

### 5. Sync and read

```bash
python3 -m canvas_brief sync
python3 -m canvas_brief brief --open
```

### 6. Schedule it

```bash
python3 -m canvas_brief schedule --hour 7 --minute 30
```

Installs a `launchd` job at `~/Library/LaunchAgents/com.canvasbrief.app.plist`. Logs land in `~/.config/canvas-brief/logs/`. Remove with `--remove`.

## Commands

| Command | Purpose |
| --- | --- |
| `doctor` | Check token, URL, network, permissions, document folder |
| `sync` | Pull courses, assignments, planner items; scan documents |
| `brief` | Render today's page from the local database (`--open`) |
| `schedule` | Install/remove the daily job (`--hour`, `--minute`, `--remove`) |
| `config` | `--base-url`, `--docs-dir`, `--clear-docs`, `--show` |

## Where things live

```
~/.config/canvas-brief/config.json     settings (no token)
~/.config/canvas-brief/canvas.db       SQLite: courses, assignments, planner, docs
~/.config/canvas-brief/brief.html      the page you read
~/.config/canvas-brief/logs/           launchd output
```

## Ranking, honestly

Deliberately arithmetic, not a language model. Ordering is explainable and stable: urgency points from the due date, multiplied by a weight for the type of work, plus bonuses for missing submissions, points at stake, and a course grade under 80%. If something appears at the top, the page tells you why.

A local model (Ollama) could later add "explain this module" or "quiz me" without sending anything off-machine, at the cost of ~5GB and noticeably weaker reasoning than a cloud model. Not wired in by default, on purpose.

## Limits

- **Token expires every 30 days.** Canvas caps it. `doctor` and the brief both warn you as it approaches.
- **Some schools disable student API access.** If so, `doctor` returns 403. The fallback is the Canvas ICS calendar feed (`/feeds/calendars/user_<id>.ics`), which needs no token but carries less detail.
- **Scanned PDFs** need OCR and will come back empty. Text-layer PDFs, DOCX, PPTX, XLSX, RTF, HTML and plain text all work with no external binaries. `pdftotext` is used automatically if you happen to have it.
- **No AI is used to write your work.** This tool never drafts, edits or submits anything. Read-only is the entire point.

## Development

```bash
python3 -m compileall canvas_brief
python3 -m unittest discover -s tests -v
```
