import { defineConfig } from 'vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';

// Strict CSP for the built pages (dev needs inline styles for HMR, so build only).
// frame-ancestors, HSTS and COOP must be sent as headers by the host; see README.md.
const CSP = [
  "default-src 'self'",
  "script-src 'self' 'wasm-unsafe-eval'",
  "style-src 'self'",
  "img-src 'self' data:",
  "connect-src 'self'",
  "object-src 'none'",
  "base-uri 'none'",
  "form-action 'none'",
].join('; ');

const csp = {
  name: 'csp',
  apply: 'build',
  transformIndexHtml: (html) =>
    html.replace('<head>', `<head>\n    <meta http-equiv="Content-Security-Policy" content="${CSP}">`),
};

export default defineConfig({
  plugins: [svelte(), csp],
  build: {
    target: 'es2022',
    rollupOptions: { input: { landing: 'index.html', app: 'app/index.html' } },
  },
});
