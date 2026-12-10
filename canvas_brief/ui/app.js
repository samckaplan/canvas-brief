/* Canvas Brief — UI logic.
   No external scripts, no remote fonts, no analytics. Everything is local. */

const $ = (id) => document.getElementById(id);
const bridge = () => window.pywebview && window.pywebview.api;

const state = {
  dashboard: null,
  settings: null,
  planner: null,
  week: null,
  view: "dashboard",
};

/* ------------------------------------------------------------------ helpers */

function esc(value) {
  return String(value == null ? "" : value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

const KIND_LABEL = {
  doc: "DOC", pdf: "PDF", slides: "SLIDES", sheet: "SHEET",
  page: "PAGE", text: "TEXT", file: "FILE",
};

/* A Drive pointer opens the real document; a disk file opens in Finder. */
function fileKind(file) {
  if (file.is_drive) return "DRIVE";
  return KIND_LABEL[file.kind] || "FILE";
}

function fileAction(file) {
  return file.is_drive ? "Open in Drive" : "Show in Finder";
}

/* Your own files, shown next to the assignment they probably belong to. */
function filesHtml(files) {
  if (!files || !files.length) return "";
  return (
    '<div class="files">' +
      files.map((file) =>
        '<button class="file-chip' + (file.is_drive ? " drive" : "") + '" data-reveal="' + esc(file.path) + '" title="' + esc(fileAction(file) + ": " + file.title) + '">' +
          '<span class="file-kind">' + esc(fileKind(file)) + "</span>" +
          '<span class="file-name">' + esc(file.title) + "</span>" +
        "</button>"
      ).join("") +
    "</div>"
  );
}

function whenText(task) {
  const hours = task.hours;
  if (hours == null) return "";
  if (hours < -24) return Math.round(-hours / 24) + "d overdue";
  if (hours < 0) return Math.round(-hours) + "h overdue";
  if (hours < 1) return "due in " + Math.max(1, Math.round(hours * 60)) + "m";
  if (hours < 48) return "due in " + Math.round(hours) + "h";
  return "in " + Math.round(hours / 24) + "d";
}

function toast(message) {
  const node = $("toast");
  node.textContent = message;
  node.hidden = false;
  requestAnimationFrame(() => node.classList.add("show"));
  clearTimeout(toast._timer);
  toast._timer = setTimeout(() => {
    node.classList.remove("show");
    setTimeout(() => { node.hidden = true; }, 200);
  }, 2600);
}

function confirmDialog(title, body, confirmLabel) {
  return new Promise((resolve) => {
    $("modalTitle").textContent = title;
    $("modalBody").textContent = body;
    $("modalConfirm").textContent = confirmLabel || "Confirm";
    $("overlay").hidden = false;

    const cleanup = (value) => {
      $("overlay").hidden = true;
      $("modalConfirm").onclick = null;
      $("modalCancel").onclick = null;
      resolve(value);
    };
    $("modalConfirm").onclick = () => cleanup(true);
    $("modalCancel").onclick = () => cleanup(false);
  });
}

function localIso(dateStr, timeStr) {
  const date = new Date(dateStr + "T" + timeStr + ":00");
  const pad = (n) => String(n).padStart(2, "0");
  const offset = -date.getTimezoneOffset();
  const sign = offset >= 0 ? "+" : "-";
  const oh = pad(Math.floor(Math.abs(offset) / 60));
  const om = pad(Math.abs(offset) % 60);
  return dateStr + "T" + timeStr + ":00" + sign + oh + ":" + om;
}

/* -------------------------------------------------------------------- state */

function setView(view) {
  state.view = view;
  document.querySelectorAll(".nav-btn").forEach((btn) => {
    btn.classList.toggle("active", btn.dataset.view === view);
  });
  document.querySelectorAll(".view").forEach((section) => {
    section.hidden = section.id !== "view-" + view;
  });
  if (view === "reminders") loadReminders();
  if (view === "planner") loadPlanner(state.week);
  if (view === "settings") loadSettings();
  if (view === "dashboard") loadDashboard();
}

/* ---------------------------------------------------------------- reminders */

const URGENCY = {
  late:     { label: "LATE",     cls: "late" },
  today:    { label: "TODAY",    cls: "today" },
  tomorrow: { label: "TOMORROW", cls: "tomorrow" },
  soon:     { label: "SOON",     cls: "soon" },
};

function bigWhen(item) {
  const h = item.hours;
  if (h == null) return "";
  if (item.urgency === "late") {
    return item.late_by > 1 ? item.late_by + " days late" : "late today";
  }
  if (h < 0) return "due earlier today";
  if (h < 1) return "due in minutes";
  if (h < 24) return "due in " + Math.round(h) + "h";
  return "due in " + Math.round(h / 24) + " days";
}

function reminderActions(item) {
  return (
    '<div class="remind-actions">' +
      (item.url ? '<button class="btn" data-open="' + esc(item.url) + '">Open in Canvas</button>' : "") +
      '<button class="btn ghost" data-done="' + esc(item.id) + '">I did it</button>' +
      '<button class="btn ghost" data-hide="' + esc(item.id) + '">Not mine</button>' +
    "</div>"
  );
}

function focusHtml(item) {
  if (!item) return "";
  const u = URGENCY[item.urgency] || URGENCY.soon;
  return (
    '<div class="focus-card ' + u.cls + '">' +
      '<div class="focus-tag">' + esc(u.label) + " · " + esc(bigWhen(item)) + "</div>" +
      '<div class="focus-title">' + esc(item.title) + "</div>" +
      '<div class="focus-meta">' + esc(item.course) +
        (item.points ? " · " + esc(item.points) + " points" : "") +
        (item.missing ? " · nothing submitted" : "") +
        (item.due_local ? " · " + esc(item.due_local) : "") +
      "</div>" +
      '<div class="focus-need">You need to do this.</div>' +
      filesHtml(item.files) +
      reminderActions(item) +
    "</div>"
  );
}

function reminderRow(item) {
  const u = URGENCY[item.urgency] || URGENCY.soon;
  return (
    '<div class="remind-row ' + u.cls + '">' +
      '<div class="remind-badge">' + esc(u.label) + "</div>" +
      '<div class="remind-body">' +
        '<div class="remind-title">' + esc(item.title) + "</div>" +
        '<div class="remind-meta">' + esc(item.course) +
          (item.points ? " · " + esc(item.points) + " pts" : "") +
          ' · <span class="remind-when">' + esc(bigWhen(item)) + "</span>" +
        "</div>" +
        filesHtml(item.files) +
      "</div>" +
      '<div class="remind-side">' + esc(item.due_local || "") + "</div>" +
    "</div>"
  );
}

function renderReminders(data) {
  state.reminders = data;
  $("remindHeadline").textContent = data.headline || "You're clear right now";
  $("remindSub").textContent =
    (data.last_sync ? "Canvas synced " + data.last_sync + " · " : "") + (data.generated || "");

  $("remindFocus").innerHTML = focusHtml(data.focus);

  const items = (data.items || []).slice(1); // the focus is shown above
  const box = $("remindList");
  if (!items.length) {
    box.innerHTML = data.total
      ? ""
      : '<div class="remind-empty">Nothing is due. Nothing is missing. You\'re all clear.</div>';
    return;
  }
  box.innerHTML =
    '<h2 class="section-title">The rest</h2>' + items.map(reminderRow).join("");
}

async function loadReminders() {
  const data = await bridge().reminders();
  if (data && data.error) { toast(data.error); return; }
  renderReminders(data);
}



function renderDashboard(data) {
  state.dashboard = data;
  $("lastSync").textContent = data.last_sync || "never";
  $("dashSub").textContent = data.generated || "";

  $("statToday").textContent = data.stats.due_today;
  $("statWeek").textContent = data.stats.this_week;
  $("statMissing").textContent = data.stats.missing;

  const library = data.library || {};
  if ($("docSearchHint") && library.indexed) {
    const drive = library.drive || 0;
    $("docSearchHint").textContent =
      library.indexed.toLocaleString() + " files" + (drive ? " · " + drive.toLocaleString() + " on Drive" : "");
  }

  const recs = data.recommendations || [];
  const recBox = $("recommendations");
  if (!recs.length) {
    recBox.innerHTML = '<div class="empty">Nothing urgent. Enjoy it.</div>';
  } else {
    recBox.innerHTML = recs.map((item) => {
      const hot = item.hours < 24;
      return (
        '<div class="rec-card">' +
          '<div class="rec-top">' +
            '<span class="rec-title">' + esc(item.title) + "</span>" +
            '<span class="rec-when' + (hot ? " hot" : "") + '">' + esc(whenText(item)) + "</span>" +
          "</div>" +
          '<div class="rec-meta">' + esc(item.course) +
            (item.points ? " · " + esc(item.points) + " pts" : "") +
            (item.due_local ? " · " + esc(item.due_local) : "") +
          "</div>" +
          '<div class="rec-reason">' + esc(item.reason) + "</div>" +
          filesHtml(item.files) +
          '<div class="rec-actions">' +
            (item.url ? '<button class="btn tiny" data-open="' + esc(item.url) + '">Open in Canvas</button>' : "") +
            '<button class="btn tiny" data-done="' + esc(item.id) + '">Mark done</button>' +
            '<button class="btn tiny" data-hide="' + esc(item.id) + '">Hide</button>' +
          "</div>" +
        "</div>"
      );
    }).join("");
  }

  renderList("dueTodayList", data.due_today, "Nothing due today.");
  renderList("missingList", data.missing, "Nothing missing. Good.");
  renderList("upcomingList", data.upcoming, "No upcoming deadlines in the next two weeks.");

  const body = $("coursesBody");
  const courses = data.courses || [];
  if (!courses.length) {
    body.innerHTML = '<tr><td colspan="5" class="empty">No courses synced yet.</td></tr>';
    return;
  }
  body.innerHTML = courses.map((course) => {
    const score = course.score;
    let cls = "grade";
    let text = "—";
    if (typeof score === "number") {
      text = score.toFixed(1) + "%" + (course.estimated ? "*" : "");
      if (score < 70) cls += " low";
      else if (score < 80) cls += " mid";
    }
    const title = course.estimated
      ? ' title="Estimated from ' + (course.graded || 0) + ' graded items — Canvas publishes no course total"'
      : "";
    return (
      "<tr>" +
        "<td>" + esc(course.name) + "</td>" +
        '<td class="num"><span class="' + cls + '"' + title + ">" + text + "</span></td>" +
        '<td class="num">' + course.open + "</td>" +
        '<td class="num">' + (course.missing || "—") + "</td>" +
        "<td>" + esc(course.next || "—") + "</td>" +
      "</tr>"
    );
  }).join("");

  const note = $("gradeNote");
  if (note) {
    const estimatedCount = courses.filter((course) => course.estimated).length;
    note.hidden = estimatedCount === 0;
    note.textContent = estimatedCount
      ? "* Computed from graded assignments — Canvas publishes no course total for " +
        estimatedCount + (estimatedCount === 1 ? " course." : " courses.")
      : "";
  }
}

function renderList(id, items, emptyText) {
  const box = $(id);
  if (!items || !items.length) {
    box.innerHTML = '<div class="empty">' + esc(emptyText) + "</div>";
    return;
  }
  box.innerHTML = items.map((item) => {
    const hot = item.hours < 0 || item.hours <= 24;
    return (
      '<div class="item">' +
        '<div class="item-main">' +
          '<div class="item-title">' + esc(item.title) + "</div>" +
          '<div class="item-sub">' + esc(item.course) +
            (item.points ? " · " + esc(item.points) + " pts" : "") +
            (item.missing ? " · missing" : "") +
          "</div>" +
          filesHtml(item.files) +
        "</div>" +
        '<div class="item-when' + (hot ? " hot" : "") + '">' + esc(whenText(item)) + "</div>" +
        '<div class="item-actions">' +
          (item.url ? '<button class="btn tiny" data-open="' + esc(item.url) + '">Open</button>' : "") +
          '<button class="btn tiny" data-done="' + esc(item.id) + '">Done</button>' +
          '<button class="btn tiny" data-hide="' + esc(item.id) + '">Hide</button>' +
        "</div>" +
      "</div>"
    );
  }).join("");
}

async function loadDashboard() {
  const data = await bridge().dashboard();
  if (data && data.error) { toast(data.error); return; }
  renderDashboard(data);
}

/* ---------------------------------------------------------- file search */

function renderSearch(data) {
  const box = $("docResults");
  const hint = $("docSearchHint");
  const results = (data && data.results) || [];
  box.hidden = false;
  if (!results.length) {
    box.innerHTML = '<div class="empty">No file on this Mac mentions that. Try fewer words.</div>';
    return;
  }
  hint.textContent = results.length + " of " + data.indexed + " indexed";
  box.innerHTML = results.map((file) => {
    const folder = file.is_drive
      ? "Google Drive"
      : (file.folder || "").replace(/^\/Users\/[^/]+/, "~");
    return (
      '<button class="doc-hit' + (file.is_drive ? " drive" : "") + '" data-reveal="' + esc(file.path) + '">' +
        '<span class="file-kind">' + esc(fileKind(file)) + "</span>" +
        '<span class="doc-hit-body">' +
          '<span class="doc-hit-title">' + esc(file.title) + "</span>" +
          '<span class="doc-hit-folder">' + esc(folder) + "</span>" +
          (file.snippet && !file.is_drive ? '<span class="doc-hit-snippet">' + esc(file.snippet) + "</span>" : "") +
        "</span>" +
        '<span class="doc-hit-open">' + esc(file.is_drive ? "open ↗" : "show") + "</span>" +
      "</button>"
    );
  }).join("");
}

function wireSearch() {
  const input = $("docSearch");
  if (!input) return;
  input.addEventListener("input", () => {
    const query = input.value.trim();
    clearTimeout(wireSearch._timer);
    if (query.length < 2) {
      $("docResults").hidden = true;
      $("docSearchHint").textContent = "";
      return;
    }
    wireSearch._timer = setTimeout(async () => {
      const data = await bridge().search_docs(query);
      if (data && data.error) { toast(data.error); return; }
      if (input.value.trim() !== query) return; // a newer keystroke won
      renderSearch(data);
    }, 180);
  });
  input.addEventListener("keydown", (event) => {
    if (event.key === "Escape") {
      input.value = "";
      $("docResults").hidden = true;
      $("docSearchHint").textContent = "";
    }
  });
}

/* ------------------------------------------------------------------ planner */

async function loadPlanner(weekStart) {
  const data = await bridge().planner_week(weekStart || null);
  if (data && data.error) { toast(data.error); return; }
  state.planner = data;
  state.week = data.start;
  $("plannerLabel").textContent = data.label;
  renderPlanner(data);
}

function renderPlanner(data) {
  const grid = $("plannerGrid");
  grid.innerHTML = data.days.map((day) => {
    const events = (day.events || []).map((event) => {
      const isExam = event.kind === "exam" || event.kind === "quiz";
      return (
        '<div class="chip' + (isExam ? " exam" : "") + '" title="' + esc(event.course) + '">' +
          '<span class="chip-title">' + esc(event.title) + "</span>" +
          '<span class="chip-sub">' + esc(event.course) + "</span>" +
        "</div>"
      );
    }).join("");

    const sessions = (day.sessions || []).map((session) => {
      return (
        '<div class="chip session" draggable="true" data-session="' + session.id +
          '" data-time="' + esc(session.time) + '">' +
          '<button class="chip-x" data-dismiss="' + session.id + '" title="Dismiss">×</button>' +
          '<span class="chip-title">' + esc(session.time) + " · " + esc(session.title) + "</span>" +
          '<span class="chip-sub">work session · 45m</span>' +
        "</div>"
      );
    }).join("");

    return (
      '<div class="day' + (day.is_today ? " today" : "") + '" data-date="' + day.date + '">' +
        '<div class="day-head">' +
          '<span class="day-name">' + esc(day.weekday) + "</span>" +
          '<span class="day-num">' + day.day + "</span>" +
        "</div>" +
        events + sessions +
      "</div>"
    );
  }).join("");
}

/* Drag a session to another day; the time of day is preserved. */
function wirePlanner() {
  const grid = $("plannerGrid");

  grid.addEventListener("dragstart", (event) => {
    const chip = event.target.closest(".chip.session");
    if (!chip) return;
    event.dataTransfer.setData("text/plain", chip.dataset.session);
    event.dataTransfer.setData("time", chip.dataset.time);
    chip.classList.add("dragging");
  });

  grid.addEventListener("dragend", () => {
    document.querySelectorAll(".chip.session").forEach((chip) => chip.classList.remove("dragging"));
    document.querySelectorAll(".day").forEach((day) => day.classList.remove("drop-hint"));
  });

  grid.addEventListener("dragover", (event) => {
    const day = event.target.closest(".day");
    if (!day) return;
    event.preventDefault();
    day.classList.add("drop-hint");
  });

  grid.addEventListener("dragleave", (event) => {
    const day = event.target.closest(".day");
    if (day) day.classList.remove("drop-hint");
  });

  grid.addEventListener("drop", async (event) => {
    const day = event.target.closest(".day");
    if (!day) return;
    event.preventDefault();
    day.classList.remove("drop-hint");
    const sessionId = event.dataTransfer.getData("text/plain");
    const time = event.dataTransfer.getData("time") || "16:00";
    if (!sessionId) return;
    const result = await bridge().move_session(Number(sessionId), localIso(day.dataset.date, time));
    if (result && result.ok) {
      toast("Session moved");
      loadPlanner(state.week);
    } else {
      toast((result && result.error) || "Could not move");
    }
  });
}

/* ----------------------------------------------------------------- settings */

async function loadSettings() {
  const data = await bridge().settings();
  if (data && data.error) { toast(data.error); return; }
  state.settings = data;

  $("canvasUrl").value = data.canvas_url || "";
  $("hourInput").value = data.schedule_hour;
  $("minuteInput").value = data.schedule_minute;
  $("notifyToggle").checked = !!data.notify;

  const token = $("tokenStatus");
  if (!data.token_present) {
    token.textContent = "No token in Keychain";
    token.className = "token-status bad";
  } else if (data.token_expiring) {
    token.textContent = "Present · " + data.token_age + " days old — renew soon";
    token.className = "token-status warn";
  } else {
    token.textContent = "Present in Keychain" + (data.token_age != null ? " · " + data.token_age + " days old" : "");
    token.className = "token-status ok";
  }

  const docs = $("docsList");
  const notice = $("recoveryNotice");
  if (notice) {
    if (data.recovered) {
      notice.hidden = false;
      notice.textContent =
        "A damaged database was found and set aside (kept at " +
        data.recovered +
        "). A fresh one was created, so you may want to Refresh to repopulate it.";
    } else {
      notice.hidden = true;
    }
  }
  const details = data.docs || [];
  const indexed = $("docsIndexed");
  if (indexed) {
    const kinds = data.indexed_kinds || {};
    const parts = Object.keys(kinds).sort().map((k) => kinds[k] + " " + k);
    const drive = data.drive_links || 0;
    const dstat = data.drive || {};
    let text = data.indexed
      ? data.indexed + " files indexed and searchable" +
        (drive ? " · " + drive.toLocaleString() + " are live Drive links (open in Google Drive)" : "") +
        (parts.length ? " · " + parts.join(", ") : "")
      : "Nothing indexed yet — add a folder and rescan.";
    if (dstat.configured) {
      text += dstat.mounted
        ? " · Drive reachable" + (dstat.last_text ? ", synced " + dstat.last_text : "")
        : " · Drive not reachable right now";
    }
    indexed.textContent = text;
  }
  docs.innerHTML = details.length
    ? details.map((entry, index) => {
        const missing = !entry.exists;
        const count = missing ? "folder missing" : (entry.count || 0) + " files";
        return (
          '<div class="doc-row' + (missing ? " missing" : "") + '">' +
            '<span class="doc-path" title="' + esc(entry.path) + '">' + esc(entry.path) + "</span>" +
            '<span class="doc-count">' + esc(count) + "</span>" +
            '<button class="btn tiny" data-remove-doc="' + index + '">Remove</button>' +
          "</div>"
        );
      }).join("")
    : '<div class="empty">No folders yet. Add the one holding your syllabi.</div>';

  $("rescanEvery").value = data.docs_rescan_minutes || 0;
  const lastScan = $("lastScan");
  if (data.last_scan) {
    const bits = [];
    if (data.scan_new) bits.push(data.scan_new + " new");
    if (data.scan_changed) bits.push(data.scan_changed + " changed");
    let text = "Last scan " + data.last_scan + (bits.length ? " · " + bits.join(", ") : " · no changes");
    if (data.scan_cloud) {
      text += " · " + data.scan_cloud + " in Drive not downloaded";
    }
    if (data.scan_errors) {
      text +=
        " · ⚠ " + data.scan_errors + " folder unreadable (macOS privacy). " +
        "Grant Full Disk Access to your Python to let the background scan read cloud folders.";
    }
    lastScan.textContent = text;
    lastScan.className = data.scan_errors ? "hint warn" : "hint";
  } else {
    lastScan.textContent = "Not scanned yet.";
    lastScan.className = "hint";
  }

  const counts = data.counts || {};
  const rows = [
    ["Courses", counts.courses || 0],
    ["Assignments", counts.assignments || 0],
    ["Documents", counts.docs || 0],
    ["Planner items", counts.planner || 0],
    ["Work sessions", counts.sessions || 0],
    ["Marked done/hidden", counts.actions || 0],
    ["Syncs recorded", counts.syncs || 0],
  ];
  const dataBox = $("dataList");
  dataBox.innerHTML =
    (data.data || []).map((file) =>
      '<div class="data-row">' +
        '<span class="label">' + esc(file.label) + "</span>" +
        '<span class="path" title="' + esc(file.path) + '">' + esc(file.path) + "</span>" +
        '<span class="size">' + esc(file.size) + "</span>" +
      "</div>").join("") +
    '<div class="data-row"><span class="label">Records</span><span class="path">' +
      rows.map(([label, value]) => label + ": " + value).join(" · ") +
    "</span><span class=\"size\"></span></div>";

  renderGoogle(data.google || {});
}

/* ------------------------------------------------------------------- google */

function renderGoogle(google) {
  const status = $("googleStatus");
  state.google = google;

  if (google.connected) {
    status.textContent =
      "Connected · " + (google.exported || 0) + " documents exported";
    status.className = "token-status ok";
  } else if (google.enabled) {
    status.textContent = "Enabled, but not connected";
    status.className = "token-status warn";
  } else {
    status.textContent = "Not connected";
    status.className = "token-status bad";
  }

  $("googleToggleBtn").textContent = google.connected ? "Reconnect" : "Set up";
  $("googleDisconnectBtn").disabled = !google.connected;
  $("googleSyncBtn").disabled = !google.connected;

  const last = $("googleLast");
  if (google.last_at) {
    last.textContent =
      "Last export " + google.last_at + " · " + (google.last_total || 0) +
      " found, " + (google.last_exported || 0) + " updated" +
      (google.last_failed ? ", " + google.last_failed + " failed" : "");
  } else if (google.connected) {
    last.textContent = "No export has run yet — press Export now.";
  } else {
    last.textContent = "";
  }
}

async function connectGoogle() {
  const id = $("googleClientId").value.trim();
  const secret = $("googleClientSecret").value.trim();
  if (!id || !secret) { toast("Paste your client ID and secret first"); return; }

  const button = $("googleConnectBtn");
  button.disabled = true;
  button.textContent = "Starting…";

  const begin = await bridge().google_begin(id, secret);
  if (!begin || !begin.ok) {
    button.disabled = false;
    button.textContent = "Connect Google";
    toast((begin && begin.error) || "Could not start sign-in");
    return;
  }

  $("googleCode").textContent = begin.user_code;
  $("googleDevice").hidden = false;
  button.textContent = "Waiting for approval…";
  const opened = await bridge().open_url(begin.url);
  if (opened && !opened.ok) toast(opened.error || "Open this page manually");

  // Poll until the user approves in the browser.
  const started = Date.now();
  const timer = setInterval(async () => {
    const result = await bridge().google_finish();
    if (result && result.ok) {
      clearInterval(timer);
      $("googleDevice").hidden = true;
      $("googleClientId").value = "";
      $("googleClientSecret").value = "";
      $("googleSetup").hidden = true;
      button.disabled = false;
      button.textContent = "Connect Google";
      toast("Connected to Google");
      loadSettings();
    } else if (result && result.error) {
      clearInterval(timer);
      $("googleDevice").hidden = true;
      button.disabled = false;
      button.textContent = "Connect Google";
      toast(result.error);
    } else if (Date.now() - started > (begin.expires_in || 1800) * 1000) {
      clearInterval(timer);
      button.disabled = false;
      button.textContent = "Connect Google";
      toast("Sign-in timed out");
    }
  }, Math.max(3, begin.interval || 5) * 1000);
}

/* -------------------------------------------------------------------- wiring */

function wireActions() {
  document.addEventListener("click", async (event) => {
    const openBtn = event.target.closest("[data-open]");
    if (openBtn) {
      const result = await bridge().open_url(openBtn.dataset.open);
      if (result && !result.ok) toast(result.error || "Could not open link");
      return;
    }

    const doneBtn = event.target.closest("[data-done]");
    if (doneBtn) {
      await bridge().set_action(doneBtn.dataset.done, "done");
      toast("Marked done");
      loadDashboard();
      return;
    }

    const hideBtn = event.target.closest("[data-hide]");
    if (hideBtn) {
      await bridge().set_action(hideBtn.dataset.hide, "hidden");
      toast("Hidden");
      loadDashboard();
      return;
    }

    const dismissBtn = event.target.closest("[data-dismiss]");
    if (dismissBtn) {
      await bridge().dismiss_session(Number(dismissBtn.dataset.dismiss));
      toast("Session dismissed");
      loadPlanner(state.week);
      return;
    }

    const removeDoc = event.target.closest("[data-remove-doc]");
    if (removeDoc) {
      const index = Number(removeDoc.dataset.removeDoc);
      const dirs = (state.settings.docs_dirs || []).slice();
      dirs.splice(index, 1);
      await bridge().save_settings({ docs_dirs: dirs });
      loadSettings();
      return;
    }

    const reveal = event.target.closest("[data-reveal]");
    if (reveal) {
      const result = await bridge().reveal_doc(reveal.dataset.reveal);
      if (result && !result.ok) toast(result.error || "Could not show that file");
      return;
    }
  });

  document.querySelectorAll(".nav-btn").forEach((btn) => {
    btn.addEventListener("click", () => setView(btn.dataset.view));
  });

  $("refreshBtn").addEventListener("click", async () => {
    const button = $("refreshBtn");
    const status = $("refreshStatus");
    button.disabled = true;
    const started = Date.now();
    status.textContent = "Syncing…";
    try {
      const result = await bridge().refresh();
      if (result && result.ok) {
        const counts = result.counts || {};
        const problems = result.problems || [];
        if (problems.length) {
          status.textContent = "Updated with " + problems.length + " warning(s)";
          status.className = "hint warn";
          toast("Synced, but " + problems.length + " step(s) failed: " + problems[0]);
        } else {
          status.textContent = "Updated just now";
          status.className = "hint";
          toast("Synced " + (counts.assignments || 0) + " assignments");
        }
        await loadDashboard();
        if (state.view === "planner") await loadPlanner(state.week);
      } else {
        status.textContent = (result && result.error) || "Sync failed";
        toast(status.textContent);
      }
      // One button should refresh everything, including Drive material.
      await driveSyncOnce(false);
    } catch (error) {
      status.textContent = String(error);
    } finally {
      button.disabled = false;
      setTimeout(() => { status.textContent = status.textContent.replace("Syncing…", ""); }, 4000);
    }
  });

  $("prevWeek").addEventListener("click", () => loadPlanner(state.planner && state.planner.prev));
  $("nextWeek").addEventListener("click", () => loadPlanner(state.planner && state.planner.next));
  $("thisWeek").addEventListener("click", () => loadPlanner(null));

  $("suggestBtn").addEventListener("click", async () => {
    const result = await bridge().suggest_sessions();
    if (result && result.ok) {
      toast(result.created ? result.created + " sessions suggested" : "Sessions already planned");
      loadPlanner(state.week);
    } else {
      toast((result && result.error) || "Could not suggest sessions");
    }
  });

  $("exportIcsBtn").addEventListener("click", async () => {
    const button = $("exportIcsBtn");
    button.disabled = true;
    try {
      // open_file=true hands the .ics to the system so it can be imported with
      // one click; nothing is added to any calendar without that confirmation.
      const result = await bridge().export_sessions(true);
      if (result && result.ok) {
        toast("Wrote " + result.count + " session(s) to an .ics file");
      } else {
        toast((result && result.error) || "Could not export sessions");
      }
    } finally {
      button.disabled = false;
    }
  });

  $("saveCanvasBtn").addEventListener("click", async () => {
    const result = await bridge().save_settings({ canvas_url: $("canvasUrl").value });
    toast(result && result.ok ? "Canvas URL saved" : "Could not save");
    loadSettings();
  });

  $("toggleTokenBtn").addEventListener("click", () => {
    const form = $("tokenForm");
    form.hidden = !form.hidden;
    if (!form.hidden) $("tokenInput").focus();
  });

  $("saveTokenBtn").addEventListener("click", async () => {
    const value = $("tokenInput").value.trim();
    if (!value) { toast("Paste a token first"); return; }
    const result = await bridge().save_token(value);
    if (result && result.ok) {
      $("tokenInput").value = "";
      $("tokenForm").hidden = true;
      toast("Token saved to Keychain");
      loadSettings();
    } else {
      toast((result && result.error) || "Could not save token");
    }
  });

  $("applyScheduleBtn").addEventListener("click", async () => {
    await bridge().save_settings({
      schedule_hour: Number($("hourInput").value),
      schedule_minute: Number($("minuteInput").value),
    });
    const result = await bridge().apply_schedule();
    toast(result && result.ok ? "Schedule updated" : "Could not update schedule");
    loadSettings();
  });

  $("addFolderBtn").addEventListener("click", async () => {
    const picked = await bridge().choose_folder();
    if (!picked || !picked.ok) return;
    const dirs = (state.settings.docs_dirs || []).concat([picked.path]);
    await bridge().save_settings({ docs_dirs: dirs });
    toast("Folder added");
    loadSettings();
  });

  $("importDriveBtn").addEventListener("click", async () => {
    const button = $("importDriveBtn");
    const status = $("rescanStatus");
    button.disabled = true;
    status.textContent = "Importing from Drive…";
    try {
      await driveSyncOnce(true);
      status.textContent = "Drive import finished";
      loadSettings();
    } finally {
      button.disabled = false;
    }
  });

  $("rescanBtn").addEventListener("click", async () => {
    const button = $("rescanBtn");
    const status = $("rescanStatus");
    button.disabled = true;
    status.textContent = "Scanning…";
    try {
      const result = await bridge().rescan_docs();
      if (result && result.ok) {
        const bits = [];
        if (result.new) bits.push(result.new + " new");
        if (result.changed) bits.push(result.changed + " changed");
        if (result.removed) bits.push(result.removed + " removed");
        let text = result.scanned + " files · " + (bits.length ? bits.join(", ") : "no changes");
        if (result.cloud_only) {
          text += " · " + result.cloud_only + " in Drive not downloaded";
        }
        if (result.errors && result.errors.length) {
          text += " · " + result.errors.length + " folder unreadable";
        }
        status.textContent = text;
        toast(bits.length ? "Found " + bits.join(", ") : "Everything up to date");
      } else {
        status.textContent = (result && result.error) || "Scan failed";
        toast(status.textContent);
      }
    } finally {
      button.disabled = false;
      loadSettings();
    }
  });

  $("applyRescanBtn").addEventListener("click", async () => {
    await bridge().save_settings({ docs_rescan_minutes: Number($("rescanEvery").value) });
    const result = await bridge().apply_schedule();
    toast(result && result.ok ? "Rescan schedule updated" : "Could not update schedule");
    loadSettings();
  });

  $("googleToggleBtn").addEventListener("click", () => {
    const box = $("googleSetup");
    box.hidden = !box.hidden;
    if (!box.hidden) $("googleClientId").focus();
  });

  $("googleConnectBtn").addEventListener("click", connectGoogle);

  $("googleSyncBtn").addEventListener("click", async () => {
    const button = $("googleSyncBtn");
    const status = $("googleSyncStatus");
    button.disabled = true;
    status.textContent = "Exporting…";
    try {
      const result = await bridge().google_sync();
      if (result && result.ok) {
        status.textContent =
          result.exported + " exported, " + result.unchanged + " unchanged" +
          (result.failed ? ", " + result.failed + " failed" : "");
        toast("Exported " + result.exported + " Google documents");
        await loadDashboard();
      } else {
        status.textContent = (result && result.error) || "Export failed";
        toast(status.textContent);
      }
    } finally {
      button.disabled = false;
      loadSettings();
    }
  });

  $("googleDisconnectBtn").addEventListener("click", async () => {
    const ok = await confirmDialog(
      "Disconnect Google?",
      "Removes the exported documents from this Mac and deletes the credentials from your Keychain. Your Google account is untouched.",
      "Disconnect"
    );
    if (!ok) return;
    await bridge().google_disconnect();
    toast("Disconnected from Google");
    await loadDashboard();
    loadSettings();
  });

  $("notifyToggle").addEventListener("change", async () => {
    await bridge().save_settings({ notify: $("notifyToggle").checked });
  });

  $("revealBtn").addEventListener("click", async () => {
    const result = await bridge().reveal((state.settings && state.settings.home) || "~");
    if (result && !result.ok) toast(result.error || "Could not reveal");
  });

  $("deleteSyncedBtn").addEventListener("click", async () => {
    const ok = await confirmDialog(
      "Delete synced data?",
      "Removes courses, assignments, documents metadata and work sessions from this Mac. Your Canvas account and Keychain token are untouched.",
      "Delete"
    );
    if (!ok) return;
    await bridge().delete_data("synced");
    toast("Synced data deleted");
    await loadDashboard();
    loadSettings();
  });

  $("deleteAllBtn").addEventListener("click", async () => {
    const ok = await confirmDialog(
      "Delete everything?",
      "Removes the local database, settings and logs. The Canvas token stays in Keychain. This cannot be undone.",
      "Delete everything"
    );
    if (!ok) return;
    await bridge().delete_data("all");
    toast("Local data deleted");
    await loadDashboard();
    loadSettings();
  });
}

/* ------------------------------------------------------------------ bootstrap */

async function init() {
  try {
    const data = await bridge().bootstrap();
    if (data && data.error) {
      toast(data.error);
      return;
    }
    renderDashboard(data.dashboard);
    state.settings = data.settings;
    wirePlanner();
    wireActions();
    wireSearch();
    window.__ready = true;
    // Pull Drive material in promptly, and keep it fresh while the window is
    // open. This is the only place it can happen: launchd is refused the cloud
    // mount, but the app runs in the user's session.
    driveSyncLoop();
    const driveEl = $("driveStatus");
    if (driveEl && data.settings && data.settings.drive) {
      driveEl.textContent = driveStatusText(data.settings.drive);
    }
  } catch (error) {
    console.error(error);
    toast("Could not start: " + error);
  }
}

/* ------------------------------------------------------------ drive sync */

const DRIVE = {
  retryMs: 5000,        // how long to wait between launch retries
  deadlineMs: 90000,    // keep retrying the mount for up to 90s after launch
  intervalMs: 5 * 60 * 1000,  // re-check every 5 minutes while the app is open
  timer: null,
  launchedAt: 0,
};

function driveStatusText(data) {
  if (!data) return "unknown";
  const n = (data.links || 0).toLocaleString();
  if (!data.mounted) {
    return data.configured ? "Drive not reachable" : "no Drive folder set";
  }
  const when = data.last_text ? "· synced " + data.last_text.replace("today at ", "") : "";
  return n + " files linked " + when;
}

async function driveSyncOnce(userInitiated) {
  const result = await bridge().ingest_documents();
  const el = $("driveStatus");
  if (!result || (!result.ok && !result.ready)) {
    if (el && userInitiated) el.textContent = (result && result.reason) || "Drive not reachable";
    return { done: false, mounted: false };
  }
  const links = result.links || 0;
  if (el) {
    el.textContent = links.toLocaleString() + " files linked · just now";
  }
  // Tell the user when something actually changed, or when they asked.
  if (result.copied) {
    toast("Pulled " + result.copied + " new file(s) from Drive");
  } else if (userInitiated) {
    toast(links.toLocaleString() + " Google files linked");
  }
  if (result.copied || result.new) await loadDashboard();
  return { done: true, mounted: true };
}

/* On launch: keep trying until the Drive mount comes up (it can lag behind
   login), then settle into a slow periodic refresh for as long as the window
   stays open. */
async function driveSyncLoop() {
  DRIVE.launchedAt = Date.now();
  const attempt = async () => {
    const outcome = await driveSyncOnce(false);
    if (!outcome.done && Date.now() - DRIVE.launchedAt < DRIVE.deadlineMs) {
      DRIVE.timer = setTimeout(attempt, DRIVE.retryMs);
      return;
    }
    if (!outcome.done) {
      // Give up retrying, but report the truth rather than guessing.
      const status = await bridge().drive_status();
      const el = $("driveStatus");
      if (el) el.textContent = driveStatusText(status);
    }
    clearInterval(DRIVE.timer);
    DRIVE.timer = setInterval(() => { driveSyncOnce(false); }, DRIVE.intervalMs);
  };
  await attempt();
}

window.__ready = false;
window.__selftestState = "idle";
window.__selftestStart = function () {
  window.__selftestState = "running";
  const button = $("refreshBtn");
  if (!button) {
    window.__selftestState = "error";
    return true;
  }
  button.click();
  const started = Date.now();
  const timer = setInterval(() => {
    const status = $("refreshStatus");
    if (status && /Updated|failed|Error/.test(status.textContent) && Date.now() - started > 500) {
      window.__selftestState = /Updated/.test(status.textContent) ? "done" : "error";
      clearInterval(timer);
    }
    if (Date.now() - started > 90000) {
      window.__selftestState = "error";
      clearInterval(timer);
    }
  }, 400);
  return true;
};

if (window.pywebview) {
  init();
} else {
  window.addEventListener("pywebviewready", init);
}
