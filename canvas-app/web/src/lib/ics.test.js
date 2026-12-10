import { test } from 'node:test';
import assert from 'node:assert/strict';
import { buildIcs, fold } from './ics.js';

test('builds events with UTC times, escaping and CRLF', () => {
  const ics = buildIcs([{ item_id: 'a', title: 'Essay, draft; v1', start: 1796400000, end: 1796403000 }, { item_id: 'b', title: 'bad', start: 5, end: 5 }], new Date(1796000000000));
  assert.ok(ics.startsWith('BEGIN:VCALENDAR\r\n') && ics.endsWith('END:VCALENDAR\r\n'));
  assert.equal(ics.match(/BEGIN:VEVENT/g).length, 1);
  assert.match(ics, /DTSTART:\d{8}T\d{6}Z\r\n/);
  assert.match(ics, /SUMMARY:Essay\\, draft\; v1\r\n/);
});

test('folds long lines at 75 octets without splitting characters', () => {
  const folded = fold('SUMMARY:' + 'é'.repeat(100));
  for (const l of folded.split('\r\n')) assert.ok(new TextEncoder().encode(l).length <= 75);
  assert.equal(folded.replace(/\r\n /g, ''), 'SUMMARY:' + 'é'.repeat(100));
});
