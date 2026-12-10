// App state over the Rust core (compiled to WebAssembly). Every change is
// written back to the encrypted vault before the next one starts.
import init, { WebStore, planStudy, priorMinutes } from '../core/canvas_core_wasm.js';
import * as vault from './vault.js';
import { format } from './due.js';

// School work only, as on iOS: a course-code list ("BIO 201") or a task linked to an LMS item.
const isSchool = (t) => /^[A-Z]{2,5}\s?\d{2,4}/.test(t.list) || /^(canvas|classroom|moodle):/.test(t.ref_id ?? '');
const goalsKey = 'canvas.dailyGoals';
export const focusGoals = [0, 15, 30, 45, 60, 90, 120];

function dailyGoals(value) {
  const tasks = Number(value?.tasks);
  const minutes = Number(value?.minutes);
  return {
    tasks: Number.isInteger(tasks) && tasks >= 1 && tasks <= 12 ? tasks : 3,
    minutes: focusGoals.includes(minutes) ? minutes : 30,
  };
}

class App {
  tasks = $state([]);
  ready = $state(false);
  error = $state(null);
  progress = $state(null);
  goals = $state(dailyGoals());
  toast = $state(null); // {text, undo}
  #store;
  #saving = Promise.resolve();
  #sync = typeof BroadcastChannel === 'undefined' ? null : new BroadcastChannel('canvas-vault');
  #toastTimer;

  async open() {
    try {
      await init();
      const json = await vault.load();
      this.#store = new WebStore(json ?? undefined);
      try { this.goals = dailyGoals(JSON.parse(localStorage.getItem(goalsKey))); } catch { /* use defaults */ }
      if (!json && new URLSearchParams(location.search).has('demo')) this.#seed();
      navigator.storage?.persist?.();
      // Another tab saved: reload its data so our next save doesn't overwrite it.
      if (this.#sync) this.#sync.onmessage = (e) => (e.data === 'wiped' ? location.reload() : this.#reload());
      this.#refresh();
      this.ready = true;
    } catch (e) {
      this.error = `Couldn't open your encrypted data: ${e.message ?? e}`;
    }
  }

  get lists() {
    const names = new Set(['Inbox', ...this.tasks.map((t) => t.list)]);
    return [...names].sort((a, b) => (a === 'Inbox' ? -1 : b === 'Inbox' ? 1 : a.localeCompare(b)));
  }

  add(title, list, due, priority = 0) {
    const task = JSON.parse(this.#store.createTask(title, list));
    if (due || priority) this.#store.updateTask(JSON.stringify({ ...task, ...(due && { due }), priority }));
    this.#commit();
    return task.id;
  }

  update(task) {
    this.#store.updateTask(JSON.stringify(task));
    this.#commit();
  }

  toggle(task) {
    const before = new Set(this.tasks.map((t) => t.id));
    this.update({ ...task, status: task.status === 'done' ? 'open' : 'done' });
    if (task.status !== 'open') return;
    // Completing a repeating task makes core add the next occurrence; undo removes it too.
    const spawned = this.tasks.filter((t) => !before.has(t.id)).map((t) => t.id);
    this.notify('Completed', () => {
      spawned.forEach((id) => this.#store.deleteTask(id));
      const cur = this.tasks.find((t) => t.id === task.id); // current copy, so edits made meanwhile survive
      if (cur) this.update({ ...cur, status: 'open' });
      else this.#commit();
    });
  }

  notify(text, undo) {
    clearTimeout(this.#toastTimer);
    this.toast = { text, undo };
    this.#toastTimer = setTimeout(() => (this.toast = null), 5000);
  }

  remove(id) {
    this.#store.deleteTask(id);
    this.#commit();
  }

  renameList(from, to) {
    this.#store.renameList(from, to);
    this.#commit();
  }

  logStudy(id, minutes) {
    this.#store.logStudy(id, minutes);
    this.#commit();
  }

  refreshProgress() {
    if (this.#store) {
      this.progress = JSON.parse(this.#store.progress(Math.floor(Date.now() / 1000), this.goals.tasks, this.goals.minutes));
    }
  }

  setGoals(goals) {
    this.goals = dailyGoals(goals);
    this.refreshProgress();
    try {
      localStorage.setItem(goalsKey, JSON.stringify(this.goals));
    } catch {
      this.error = 'Couldn’t save your daily goals in this browser.';
    }
  }

  /** {total_minutes, logged_minutes, remaining_minutes, learned_from} */
  estimate(id) {
    const e = this.#store.estimate(id);
    return e ? JSON.parse(e) : null;
  }

  /** Earliest-deadline-first plan for school work over evenings (4–9 PM) of the next `days` days. */
  plan(days = 7, sessionMinutes = 50, breakMinutes = 10) {
    const now = Date.now() / 1000;
    const items = this.tasks
      .filter((t) => t.status === 'open' && t.due && isSchool(t))
      .map((t) => {
        const due = new Date(t.due.length > 10 ? t.due : `${t.due}T23:59`).getTime() / 1000;
        const e = this.estimate(t.id);
        return { id: t.id, title: t.title, list: t.list, due, priority: t.priority,
                 minutes: e?.remaining_minutes ?? priorMinutes(t.title, t.priority) };
      })
      .filter((i) => i.due > now && i.due < now + 14 * 86400 && i.minutes > 0);
    const windows = [];
    for (let d = 0; d < days; d++) {
      const day = new Date();
      day.setDate(day.getDate() + d);
      const start = new Date(day.getFullYear(), day.getMonth(), day.getDate(), 16).getTime() / 1000;
      const end = start + 5 * 3600;
      if (end > now) windows.push({ start: Math.max(start, Math.ceil(now / 900) * 900), end });
    }
    return JSON.parse(planStudy(JSON.stringify(items), JSON.stringify(windows), sessionMinutes, breakMinutes));
  }

  exportMarkdown() {
    return this.#store.exportMarkdown();
  }

  async eraseEverything() {
    this.#store.wipe();
    await this.#saving;
    await vault.wipe();
    this.#sync?.postMessage('wiped'); // other tabs must not write their old data back
    try { localStorage.removeItem(goalsKey); } catch { /* storage unavailable */ }
    location.reload();
  }

  #refresh() {
    this.tasks = JSON.parse(this.#store.tasks());
    this.refreshProgress();
  }

  async #reload() {
    try {
      await this.#saving;
      const json = await vault.load();
      if (!json) return;
      this.#store = new WebStore(json);
      this.#refresh();
    } catch (e) {
      this.error = `Changed in another tab. Reload this page. (${e.message ?? e})`;
    }
  }

  #commit() {
    this.#refresh();
    const json = this.#store.toJson();
    // Serialise writes so an older snapshot can never land after a newer one.
    this.#saving = this.#saving.then(() => vault.save(json)).then(() => this.#sync?.postMessage(1)).catch((e) => {
      this.error = `Couldn't save: ${e.message ?? e}`;
    });
  }

  // Synthetic sample data for screenshots (?demo on first run). None of it is real.
  #seed() {
    const day = (n, h) => {
      const d = new Date();
      d.setDate(d.getDate() + n);
      if (h !== undefined) d.setHours(h, 0, 0, 0);
      return format(d, h !== undefined);
    };
    const ops = [
      { op: 'add', title: 'Finish enzyme kinetics lab report', due: `${day(0)}T23:59`, priority: 3, list: 'BIO 201' },
      { op: 'add', title: 'Email Professor Alvarez about extension', due: day(0, 17), priority: 2, list: 'ECON 102' },
      { op: 'add', title: 'Finish recursion problem set', due: day(1, 9), priority: 2, list: 'CS 161', notes: '2 of 5 done' },
      { op: 'add', title: 'Read chapter 12 before section', due: day(2, 14), list: 'ECON 102' },
      { op: 'add', title: 'Call Mom about Christmas flights', list: 'People' },
      { op: 'add', title: 'Return library books', due: day(3), list: 'Errands' },
      { op: 'add', title: 'Go to the gym', due: day(1, 7), list: 'Health', repeat: 'weekdays' },
      { op: 'add', title: 'Pick up prescription', list: 'Health' },
    ];
    this.#store.applyOps(JSON.stringify({ reply: 'Sample data', ops }));
    const rx = JSON.parse(this.#store.tasks()).find((t) => t.title === 'Pick up prescription');
    if (rx) this.#store.updateTask(JSON.stringify({ ...rx, status: 'done' }));
    this.#commit();
  }
}

export const app = new App();
