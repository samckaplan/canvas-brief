import { test } from 'node:test';
import assert from 'node:assert/strict';
import { bucket, format, isOverdue, listColor, parse, snooze } from './due.js';

const now = new Date(2026, 11, 4, 15, 0); // Fri Dec 4 2026, 3 PM

test('parse and format round-trip', () => {
  assert.equal(format(parse('2026-12-05T23:59'), true), '2026-12-05T23:59');
  assert.equal(format(parse('2026-12-05'), false), '2026-12-05');
  assert.equal(parse('nonsense'), null);
});

test('overdue respects time-of-day only when a time is set', () => {
  assert.equal(isOverdue('2026-12-04T14:00', now), true);
  assert.equal(isOverdue('2026-12-04', now), false);
  assert.equal(isOverdue('2026-12-03', now), true);
});

test('buckets', () => {
  assert.equal(bucket('2026-12-04T18:00', now), 'Today');
  assert.equal(bucket('2026-12-05', now), 'Tomorrow');
  assert.equal(bucket('2026-12-09', now), 'Next 7 Days');
  assert.equal(bucket('2026-12-20', now), 'Later');
  assert.equal(bucket(null, now), 'No Date');
});

test('snooze moves from today when overdue, keeps time', () => {
  assert.equal(snooze('2026-11-30T09:00', 1, now), '2026-12-05T09:00');
  assert.equal(snooze(null, 1, now), '2026-12-05');
  assert.equal(snooze('2026-12-10', 7, now), '2026-12-17');
});

test('list colours match the iOS hash', () => {
  assert.equal(listColor('Inbox'), 'var(--gray)');
  // "BIO 201" -> same index as ListStyle.color in Swift.
  let sum = 0;
  for (const ch of 'BIO 201') sum = (sum * 31 + ch.codePointAt(0)) & 0xffff;
  assert.ok(listColor('BIO 201').includes(['blue', 'red', 'orange', 'green', 'purple', 'pink', 'teal', 'indigo', 'brown', 'mint', 'cyan', 'yellow'][sum % 12]));
});

import { parseQuick } from './due.js';

test('parseQuick reads trailing tokens only', () => {
  const q = (t) => parseQuick(t, now);
  assert.deepEqual(q('bio lab fri 5pm !!'), { title: 'bio lab', due: '2026-12-11T17:00', priority: 2, list: null });
  assert.deepEqual(q('read ch 3 tomorrow'), { title: 'read ch 3', due: '2026-12-05', priority: 0, list: null });
  assert.deepEqual(q('essay #bio 201 mon at 9:30am'), { title: 'essay', due: '2026-12-07T09:30', priority: 0, list: 'BIO 201' });
  assert.equal(q('call mom 5pm').due, '2026-12-04T17:00'); // now is 3 PM, so 5pm today
  assert.equal(q('call mom 1pm').due, '2026-12-05T13:00'); // already past -> tomorrow
  assert.equal(q('lab in 3 days').due, '2026-12-07');
  assert.equal(q('plan next week').due, '2026-12-11');
});

test('parseQuick leaves plain titles alone', () => {
  for (const t of ['Buy milk', 'Chapter 12', 'tomorrow', 'wow!', 'Meeting at 13pm', 'fri']) {
    const r = parseQuick(t, now);
    assert.equal(r.title, t);
    assert.equal(r.due, null);
    assert.equal(r.priority, 0);
  }
});
