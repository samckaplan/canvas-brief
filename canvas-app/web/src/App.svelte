<script>
  import { onMount, tick } from 'svelte';
  import { app } from './lib/app.svelte.js';
  import { BUCKETS, bucket, format, isOverdue, listColor, parseQuick } from './lib/due.js';
  import TaskRow from './components/TaskRow.svelte';
  import Inspector from './components/Inspector.svelte';
  import StudyPlan from './components/StudyPlan.svelte';
  import Settings from './components/Settings.svelte';
  import Progress from './components/Progress.svelte';

  onMount(() => {
    app.open();
    let timer;
    function refreshAtMidnight() {
      clearTimeout(timer);
      app.refreshProgress();
      const midnight = new Date();
      midnight.setHours(24, 0, 0, 0);
      timer = setTimeout(refreshAtMidnight, midnight - Date.now() + 100);
    }
    refreshAtMidnight();
    window.addEventListener('focus', refreshAtMidnight);
    return () => {
      clearTimeout(timer);
      window.removeEventListener('focus', refreshAtMidnight);
    };
  });

  const SMART = [
    { id: 'today', title: 'Today', icon: '◷', color: 'var(--blue)' },
    { id: 'scheduled', title: 'Scheduled', icon: '▦', color: 'var(--red)' },
    { id: 'all', title: 'All', icon: '☰', color: 'var(--gray)' },
    { id: 'completed', title: 'Completed', icon: '✓', color: 'var(--gray)' },
  ];

  let view = $state({ kind: 'smart', id: 'today' });
  let selectedId = $state(null);
  let search = $state('');
  let searching = $state(false); // keeps the phone header field mounted while the query is edited to empty
  $effect(() => { if (search) searching = true; });
  let draft = $state('');
  let showMain = $state(false); // phone width: list of lists vs. one list
  let searchEl = $state();
  let newEl = $state();

  const open = $derived(app.tasks.filter((t) => t.status === 'open'));
  const isToday = (t) => t.due && (isOverdue(t.due) || bucket(t.due) === 'Today');
  const order = (a, b) => (a.due ?? '9999').localeCompare(b.due ?? '9999') || b.priority - a.priority || a.created_at - b.created_at;

  function matches(kind, id, t) {
    if (kind === 'list') return t.status === 'open' && t.list === id;
    switch (id) {
      case 'today': return t.status === 'open' && isToday(t);
      case 'scheduled': return t.status === 'open' && !!t.due;
      case 'all': return t.status === 'open';
      case 'completed': return t.status === 'done';
    }
  }
  const count = (kind, id) => app.tasks.filter((t) => matches(kind, id, t)).length;

  const title = $derived(
    search ? 'Results' : view.kind === 'list' ? view.name : view.kind === 'smart' ? SMART.find((s) => s.id === view.id).title
    : view.kind === 'plan' ? 'Study Plan' : view.kind === 'progress' ? 'Progress' : 'Settings');
  const tint = $derived(view.kind === 'list' ? listColor(view.name) : view.kind === 'smart' ? SMART.find((s) => s.id === view.id).color : 'var(--label)');

  const sections = $derived.by(() => {
    if (search) {
      const q = search.toLowerCase();
      return [{ title: null, tasks: app.tasks.filter((t) => t.status !== 'cancelled' && (t.title + ' ' + t.notes).toLowerCase().includes(q)).sort(order) }];
    }
    if (view.kind !== 'smart' && view.kind !== 'list') return [];
    const tasks = app.tasks.filter((t) => matches(view.kind, view.kind === 'list' ? view.name : view.id, t));
    if (view.kind === 'smart' && view.id === 'completed') {
      return [{ title: null, tasks: tasks.sort((a, b) => (b.completed_at ?? 0) - (a.completed_at ?? 0)) }];
    }
    if (view.kind === 'list' || view.id === 'today') return [{ title: null, tasks: tasks.sort(order) }];
    return BUCKETS.map((b) => ({ title: b, tasks: tasks.filter((t) => bucket(t.due) === b).sort(order) })).filter((s) => s.tasks.length);
  });
  const total = $derived(sections.reduce((n, s) => n + s.tasks.length, 0));
  const selected = $derived(app.tasks.find((t) => t.id === selectedId));
  const empty = $derived(
    search ? ['⌕', `No results for “${search}”`, 'Try a different word.']
    : view.kind === 'smart' && view.id === 'completed' ? ['✓', 'Nothing completed yet', 'Finish something and it shows up here.']
    : view.kind === 'smart' && view.id === 'today' ? ['✓', 'All clear today', app.progress?.streak ? `${app.progress.streak}-day streak. Nice work.` : 'Enjoy the free time.']
    : ['☐', 'Nothing here', 'Add a task below.']);
  const canAdd = $derived(!search && (view.kind === 'list' || (view.kind === 'smart' && view.id !== 'completed')));

  function go(next) {
    view = next;
    search = '';
    searching = false;
    selectedId = null;
    showMain = true;
  }

  function add(e) {
    e.preventDefault();
    const text = draft.trim();
    if (!text) return;
    const q = parseQuick(text); // "bio lab fri 5pm !!"
    const list = q.list ?? (view.kind === 'list' ? view.name : 'Inbox');
    // Scheduled only shows dated tasks, so a new one there starts today.
    const due = q.due ?? (view.kind === 'smart' && (view.id === 'today' || view.id === 'scheduled') ? format(new Date(), false) : null);
    const id = app.add(q.title, list, due, q.priority);
    draft = '';
    const t = app.tasks.find((t) => t.id === id);
    if (t && !matches(view.kind, view.kind === 'list' ? view.name : view.id, t)) app.notify(`Added to ${list}`);
  }

  function clearSearch() {
    search = '';
    searching = false;
  }
  const focusIfShown = (node) => {
    requestAnimationFrame(() => { // after the phone layout swap has applied
      if (node.offsetParent) { node.focus(); node.setSelectionRange(node.value.length, node.value.length); }
    });
  };

  function renameList() {
    const to = prompt(`Rename “${view.name}” to:`, view.name)?.trim();
    if (to && to !== view.name) {
      app.renameList(view.name, to);
      view = { kind: 'list', name: to };
    }
  }

  async function keydown(e) {
    const el = e.target;
    const typing = el instanceof HTMLElement && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName));
    if (e.key === 'Escape') {
      if (typing) el.blur(); // commit the field first, keep the inspector open
      else selectedId = null;
      return;
    }
    if (typing || e.metaKey || e.ctrlKey || e.altKey) return;
    const k = e.key;
    if (k === 'n' && canAdd) { e.preventDefault(); newEl?.focus(); }
    else if (k === '/') { e.preventDefault(); searchEl?.focus(); }
    else if ('jkJK'.includes(k) && k.length === 1 || k === 'ArrowDown' || k === 'ArrowUp') {
      const rows = sections.flatMap((s) => s.tasks);
      if (!rows.length) return;
      e.preventDefault();
      const i = rows.findIndex((t) => t.id === selectedId);
      const down = k === 'j' || k === 'J' || k === 'ArrowDown';
      selectedId = rows[Math.max(0, Math.min(rows.length - 1, i < 0 ? 0 : i + (down ? 1 : -1)))].id;
      await tick();
      document.querySelector('[aria-current="true"]')?.scrollIntoView({ block: 'nearest' });
    } else if ((k === 'x' || (k === ' ' && el.tagName !== 'BUTTON')) && selected) {
      e.preventDefault();
      app.toggle(selected);
    }
  }
</script>

<svelte:window onkeydown={keydown} />

{#if app.error}
  <div class="banner" role="alert">{app.error}</div>
{/if}

<div class="shell" class:main-open={showMain} class:inspecting={!!selected}>
  <aside class="sidebar" aria-label="Lists">
    <input class="field search" type="search" placeholder="Search" bind:value={search} bind:this={searchEl}
           oninput={() => (showMain = true)} aria-label="Search tasks" />

    <div class="tiles">
      {#each SMART as s}
        <button class="tile" class:active={!search && view.kind === 'smart' && view.id === s.id}
                onclick={() => go({ kind: 'smart', id: s.id })}>
          <span class="tile-icon" style:background={s.color} aria-hidden="true">{s.icon}</span>
          <span class="tile-count">{app.ready ? count('smart', s.id) : ''}</span>
          <span class="tile-title">{s.title}</span>
        </button>
      {/each}
    </div>

    <h2 class="sidebar-heading">My Lists</h2>
    <nav class="lists">
      {#each app.lists as name (name)}
        <button class="list-row" class:active={!search && view.kind === 'list' && view.name === name}
                onclick={() => go({ kind: 'list', name })}>
          <span class="dot" style:background={listColor(name)} aria-hidden="true"></span>
          <span class="list-name">{name}</span>
          <span class="list-count">{count('list', name)}</span>
        </button>
      {/each}
    </nav>

    <div class="sidebar-foot">
      <button class="list-row" class:active={view.kind === 'progress'} onclick={() => go({ kind: 'progress' })}>
        <span class="dot progress-dot" aria-hidden="true"></span>
        <span class="list-name">Progress</span>
      </button>
      <button class="list-row" class:active={view.kind === 'plan'} onclick={() => go({ kind: 'plan' })}>
        <span class="dot" style:background="var(--indigo)" aria-hidden="true"></span>
        <span class="list-name">Study Plan</span>
      </button>
      <button class="list-row" class:active={view.kind === 'settings'} onclick={() => go({ kind: 'settings' })}>
        <span class="dot" style:background="var(--gray)" aria-hidden="true"></span>
        <span class="list-name">Settings</span>
      </button>
    </div>
  </aside>

  <main class="main" class:progress-page={view.kind === 'progress' && !search}>
    <header class="main-head">
      <button class="link back" onclick={() => { showMain = false; clearSearch(); }}>‹ Lists</button>
      <h1 style:color={tint}>{title}</h1>
      {#if (view.kind === 'smart' || view.kind === 'list') || search}
        <span class="head-count" style:color={tint}>{total}</span>
      {/if}
      {#if view.kind === 'list' && view.name !== 'Inbox' && !search}
        <button class="link" onclick={renameList}>Rename</button>
      {/if}
      {#if searching}
        <!-- phones hide the sidebar once results show, so search is editable here too -->
        <input class="field search head-search" type="search" placeholder="Search" bind:value={search}
               use:focusIfShown aria-label="Search tasks" />
      {/if}
    </header>

    {#if !app.ready}
      {#if !app.error}<p class="empty">Opening your encrypted tasks…</p>{/if}
    {:else if view.kind === 'plan' && !search}
      <StudyPlan />
    {:else if view.kind === 'settings' && !search}
      <Settings />
    {:else if view.kind === 'progress' && !search}
      <Progress />
    {:else}
      {#if !search && view.id === 'today'}
        <Progress compact onopen={() => go({ kind: 'progress' })} />
      {/if}
      {#each sections as section (section.title)}
        <section>
          {#if section.title}
            <h2 class="bucket" class:overdue={section.title === 'Overdue'}>{section.title}</h2>
          {/if}
          <ul class="tasks">
            {#each section.tasks as task (task.id)}
              <TaskRow {task} selected={task.id === selectedId} showList={view.kind !== 'list'}
                       onselect={() => (selectedId = task.id)} />
            {/each}
          </ul>
        </section>
      {/each}
      {#if total === 0}
        <div class="empty">
          <span class="empty-icon" aria-hidden="true">{empty[0]}</span>
          <p class="empty-title">{empty[1]}</p>
          <p>{empty[2]}</p>
        </div>
      {/if}
      {#if canAdd}
        <form class="new" onsubmit={add}>
          <span class="new-circle" aria-hidden="true"></span>
           <input bind:value={draft} bind:this={newEl} placeholder="New Task (try “bio lab fri 5pm !!”)" aria-label="New task title" enterkeyhint="done" />
        </form>
      {/if}
    {/if}
  </main>

  {#if selected}
    <Inspector task={selected} onclose={() => (selectedId = null)} />
  {/if}
</div>

{#if app.toast}
  <div class="toast" role="status">
    <span>{app.toast.text}</span>
    {#if app.toast.undo}
      <button class="link" onclick={() => { app.toast.undo(); app.toast = null; }}>Undo</button>
    {/if}
  </div>
{/if}

<style>
  .banner { background: var(--red); color: #fff; padding: 10px 16px; font-weight: 600; }
  .shell { display: grid; grid-template-columns: 290px 1fr; height: 100dvh; }
  .shell.inspecting { grid-template-columns: 290px 1fr 340px; }

  .sidebar { background: var(--bg); padding: 14px 12px; overflow-y: auto; display: flex; flex-direction: column; gap: 14px; border-right: .5px solid var(--separator); }
  .search { min-height: 36px; }
  .tiles { display: grid; grid-template-columns: 1fr 1fr; gap: 10px; }
  .tile {
    display: grid; grid-template-columns: auto 1fr; grid-template-rows: auto auto; gap: 4px 8px;
    background: var(--card); border: 0; border-radius: 12px; padding: 10px 12px; text-align: left; min-height: 76px;
  }
  .tile.active { background: var(--blue); color: #fff; }
  .tile.active .tile-title { color: #fff; }
  .tile-icon { width: 30px; height: 30px; border-radius: 50%; display: grid; place-items: center; color: #fff; font-size: 17px; font-weight: 700; line-height: 1; }
  .tile-count { justify-self: end; font: 700 24px/1 var(--display); }
  .tile-title { grid-column: 1 / -1; color: var(--secondary); font-weight: 600; }
  .sidebar-heading { font: 700 19px var(--display); margin: 6px 6px 0; }
  .lists, .sidebar-foot { display: flex; flex-direction: column; background: var(--card); border-radius: 12px; overflow: hidden; }
  .sidebar-foot { margin-top: auto; }
  .list-row { display: flex; align-items: center; gap: 10px; border: 0; background: none; padding: 8px 12px; min-height: 44px; text-align: left; }
  .list-row + .list-row { border-top: .5px solid var(--separator); }
  .list-row.active { background: var(--selected); }
  .dot { width: 26px; height: 26px; border-radius: 50%; flex: none; }
  .progress-dot { border: 4px solid var(--orange); outline: 3px solid var(--cyan); outline-offset: -9px; }
  .list-name { flex: 1; }
  .list-count { color: var(--secondary); }

  .main { background: var(--card); overflow-y: auto; padding: 18px 28px 80px; }
  .progress-page { --progress-width: 680px; }
  .main-head { display: flex; align-items: baseline; gap: 12px; margin-bottom: 8px; }
  .progress-page .main-head { max-width: var(--progress-width); margin-inline: auto; }
  .main-head h1 { font: 700 32px/1.1 var(--display); margin: 0; flex: 1; letter-spacing: -.01em; }
  .head-count { font: 600 32px var(--display); }
  .back { display: none; }
  .bucket { font: 700 17px var(--display); margin: 22px 0 4px; }
  .bucket.overdue { color: var(--red); }
  .tasks { list-style: none; margin: 0; padding: 0; }
  .empty { color: var(--secondary); text-align: center; margin-top: 14vh; font-size: 15px; }
  .empty p { margin: 2px 0; }
  .empty-icon { display: grid; place-items: center; width: 56px; height: 56px; margin: 0 auto 10px; border-radius: 50%; background: var(--fill); font-size: 26px; color: var(--tertiary); }
  .empty-title { color: var(--label); font: 600 17px var(--display); }
  .head-search { display: none; order: 3; flex-basis: 100%; }
  .toast {
    position: fixed; left: 50%; bottom: calc(20px + env(safe-area-inset-bottom)); transform: translateX(-50%); z-index: 20;
    display: flex; align-items: center; gap: 12px; padding: 4px 6px 4px 16px; border-radius: 22px;
    background: var(--label); color: var(--card); box-shadow: 0 4px 16px rgba(0,0,0,.25);
  }
  .toast .link { color: var(--card); font-weight: 700; text-decoration: underline; }
  @media (prefers-reduced-motion: no-preference) { .toast { animation: toast-in .2s ease-out; } }
  @keyframes toast-in { from { opacity: 0; translate: 0 8px; } }
  .new { display: flex; align-items: center; gap: 12px; padding: 10px 0; }
  .new-circle { width: 22px; height: 22px; border-radius: 50%; border: 1.5px dashed var(--tertiary); flex: none; margin-left: 2px; }
  .new input { flex: 1; border: 0; background: none; padding: 6px 0; min-height: 36px; outline: none; }

  @media (max-width: 860px) {
    .shell, .shell.inspecting { grid-template-columns: 1fr; }
    .main { display: none; padding: calc(10px + env(safe-area-inset-top)) calc(16px + env(safe-area-inset-right)) calc(80px + env(safe-area-inset-bottom)) calc(16px + env(safe-area-inset-left)); }
    .sidebar { padding: calc(14px + env(safe-area-inset-top)) calc(12px + env(safe-area-inset-right)) calc(14px + env(safe-area-inset-bottom)) calc(12px + env(safe-area-inset-left)); }
    .head-search { display: block; }
    .shell.main-open .sidebar { display: none; }
    .shell.main-open .main { display: block; }
    .back { display: inline-block; padding-left: 0; }
    .main-head { flex-wrap: wrap; }
    .main-head h1 { flex-basis: 100%; order: 2; }
    .head-count { display: none; }
  }
</style>
