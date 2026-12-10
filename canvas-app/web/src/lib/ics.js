// Builds an iCalendar file from study blocks ({ item_id, title, start, end } in epoch seconds). Mirrors canvas_brief/ics.py.
const escape = (t) => String(t ?? '').replace(/\\/g, '\\\\').replace(/;/g, '\;').replace(/,/g, '\\,').replace(/\r\n|\n|\r/g, '\\n');
const utc = (secs) => new Date(secs * 1000).toISOString().replace(/[-:]|\.\d{3}/g, '');
const enc = new TextEncoder();

// Fold at 75 octets (continuations carry a leading space), never splitting a character.
export function fold(line) {
  if (enc.encode(line).length <= 75) return line;
  const out = [];
  let cur = '', size = 0, limit = 75;
  for (const ch of line) {
    const n = enc.encode(ch).length;
    if (size + n > limit) { out.push(cur); cur = ''; size = 0; limit = 74; }
    cur += ch; size += n;
  }
  out.push(cur);
  return out.join('\r\n ');
}

export function buildIcs(blocks, now = new Date()) {
  const stamp = utc(now.getTime() / 1000);
  const lines = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//canvas-app//study sessions//EN', 'CALSCALE:GREGORIAN', 'METHOD:PUBLISH'];
  for (const b of blocks) {
    if (!(b.end > b.start)) continue;
    lines.push('BEGIN:VEVENT', `UID:${b.item_id}-${utc(b.start)}@canvas-app`, `DTSTAMP:${stamp}`, `DTSTART:${utc(b.start)}`, `DTEND:${utc(b.end)}`,
      `SUMMARY:${escape(b.title || 'Study session')}`, 'DESCRIPTION:Suggested study time from Canvas App.', 'TRANSP:OPAQUE', 'END:VEVENT');
  }
  lines.push('END:VCALENDAR');
  return lines.map(fold).join('\r\n') + '\r\n';
}
