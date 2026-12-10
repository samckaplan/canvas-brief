<script>
  import { app } from '../lib/app.svelte.js';

  function exportMarkdown() {
    const url = URL.createObjectURL(new Blob([app.exportMarkdown()], { type: 'text/markdown' }));
    const a = Object.assign(document.createElement('a'), { href: url, download: 'Canvas App tasks.md' });
    a.click();
    URL.revokeObjectURL(url);
  }

  function erase() {
    if (confirm('Erase all tasks in this browser? The encryption key is destroyed too, so this cannot be undone.')) app.eraseEverything();
  }
</script>

<h2 class="section-title">Account & Sync</h2>
<div class="group">
  <div class="row"><span class="label">Sign in with a passkey</span><span class="soon">Coming Soon</span></div>
</div>
<p class="footnote">End-to-end encrypted sync across iPhone, iPad, Mac and the web, and shared lists for study groups. Until then, tasks stay in this browser.</p>

<h2 class="section-title">Privacy</h2>
<div class="group">
  <div class="row"><span class="label">Encryption</span><span class="soon">AES-256-GCM</span></div>
  <div class="row"><span class="label">AI and voice</span><span class="soon">Apple apps only</span></div>
</div>
<p class="footnote">Your tasks are sealed in this browser with a key it created and cannot export. Talking to AI stays in the Apple apps for now: a browser can't yet hide names, courses and grades as reliably, so nothing is ever sent from here.</p>

<div class="group">
  <button class="link wide" onclick={exportMarkdown}>Export as Markdown</button>
  <button class="link danger wide" onclick={erase}>Erase All Data</button>
</div>

<style>
  .group { background: var(--bg); }
  .soon { color: var(--secondary); }
  .wide { width: 100%; text-align: center; }
</style>
