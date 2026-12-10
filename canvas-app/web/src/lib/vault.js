// The web app's local vault: the whole database as one AES-256-GCM blob in
// IndexedDB. The key is a non-extractable WebCrypto key, so page script can
// use it but cannot read or copy its bytes, and it never leaves this browser.

const DB = 'canvas-app';
const STORE = 'vault';

function open() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB, 1);
    req.onupgradeneeded = () => req.result.createObjectStore(STORE);
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}

async function tx(mode, run) {
  const db = await open();
  return new Promise((resolve, reject) => {
    const t = db.transaction(STORE, mode);
    const req = run(t.objectStore(STORE));
    t.oncomplete = () => { db.close(); resolve(req?.result); };
    t.onerror = () => { db.close(); reject(t.error); };
  });
}

const get = (k) => tx('readonly', (s) => s.get(k));
const put = (k, v) => tx('readwrite', (s) => s.put(v, k));

let keyPromise;
function key() {
  keyPromise ??= (async () => {
    const existing = await get('key');
    if (existing) return existing;
    const k = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
    await put('key', k);
    return k;
  })();
  return keyPromise;
}

/** The decrypted database JSON, or null on first run. */
export async function load() {
  const sealed = await get('db');
  if (!sealed) return null;
  const plain = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: sealed.iv }, await key(), sealed.ct);
  return new TextDecoder().decode(plain);
}

export async function save(json) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, await key(), new TextEncoder().encode(json));
  await put('db', { v: 1, iv, ct });
}

/** Crypto-shred: drop the key and the ciphertext together. */
export function wipe() {
  keyPromise = undefined;
  return new Promise((resolve) => {
    const req = indexedDB.deleteDatabase(DB);
    req.onsuccess = req.onerror = req.onblocked = () => resolve();
  });
}
