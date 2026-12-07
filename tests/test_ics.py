from __future__ import annotations

import unittest
from datetime import datetime, timezone

from canvas_brief import ics


def _events(document: str) -> list:
    return [block for block in document.split("BEGIN:VEVENT")[1:]]


class IcsTests(unittest.TestCase):
    def test_wraps_in_a_calendar(self):
        doc = ics.build([])
        self.assertTrue(doc.startswith("BEGIN:VCALENDAR\r\n"))
        self.assertTrue(doc.endswith("END:VCALENDAR\r\n"))
        self.assertIn("VERSION:2.0", doc)
        self.assertIn("PRODID:", doc)

    def test_local_time_becomes_utc(self):
        doc = ics.build(
            [
                {
                    "id": 1,
                    "title": "Lab",
                    "start_at": "2026-12-08T16:00:00-05:00",
                    "end_at": "2026-12-08T16:45:00-05:00",
                }
            ]
        )
        self.assertIn("DTSTART:20261208T210000Z", doc)
        self.assertIn("DTEND:20261208T214500Z", doc)

    def test_text_is_escaped(self):
        doc = ics.build(
            [
                {
                    "id": 1,
                    "title": "a; b, c",
                    "start_at": "2026-12-08T16:00:00Z",
                    "end_at": "2026-12-08T16:45:00Z",
                }
            ]
        )
        self.assertIn("a\\; b\\, c", doc)

    def test_long_line_is_folded_to_75_octets(self):
        doc = ics.build(
            [
                {
                    "id": 1,
                    "title": "x" * 200,
                    "course": "c" * 80,
                    "start_at": "2026-12-08T16:00:00Z",
                    "end_at": "2026-12-08T16:45:00Z",
                }
            ]
        )
        for line in doc.split("\r\n"):
            self.assertLessEqual(len(line.encode("utf-8")), 75, repr(line))

    def test_folding_never_splits_a_multibyte_character(self):
        doc = ics.build(
            [
                {
                    "id": 1,
                    "title": "café " * 40,
                    "start_at": "2026-12-08T16:00:00Z",
                    "end_at": "2026-12-08T16:45:00Z",
                }
            ]
        )
        # Re-joining the folds must yield valid text.
        unfolded = doc.replace("\r\n ", "")
        self.assertIn("café café", unfolded)
        for line in doc.split("\r\n"):
            line.encode("utf-8").decode("utf-8")  # must not raise

    def test_bad_or_empty_sessions_are_skipped(self):
        doc = ics.build(
            [
                {"id": 1, "title": "ok", "start_at": "2026-12-08T16:00:00Z", "end_at": "2026-12-08T16:45:00Z"},
                {"id": 2, "title": "bad", "start_at": "nonsense", "end_at": "nonsense"},
                {"id": 3, "title": "reversed", "start_at": "2026-12-08T16:45:00Z", "end_at": "2026-12-08T16:00:00Z"},
            ]
        )
        self.assertEqual(len(_events(doc)), 1)

    def test_every_event_is_closed(self):
        doc = ics.build(
            [
                {"id": i, "title": "t", "start_at": "2026-12-08T1%d:00:00Z" % i, "end_at": "2026-12-08T1%d:45:00Z" % i}
                for i in range(5)
            ]
        )
        self.assertEqual(doc.count("BEGIN:VEVENT"), doc.count("END:VEVENT"))
        self.assertEqual(doc.count("BEGIN:VEVENT"), 5)

    def test_uid_is_unique_per_start(self):
        doc = ics.build(
            [
                {"id": 1, "title": "a", "start_at": "2026-12-08T16:00:00Z", "end_at": "2026-12-08T16:45:00Z"},
                {"id": 1, "title": "b", "start_at": "2026-12-09T16:00:00Z", "end_at": "2026-12-09T16:45:00Z"},
            ]
        )
        uids = [line for line in doc.split("\r\n") if line.startswith("UID:")]
        self.assertEqual(len(uids), len(set(uids)))

    def test_crlf_line_endings(self):
        doc = ics.build(
            [{"id": 1, "title": "x", "start_at": "2026-12-08T16:00:00Z", "end_at": "2026-12-08T16:45:00Z"}]
        )
        # Every LF must be part of a CRLF: no bare newlines anywhere.
        self.assertNotIn("\n", doc.replace("\r\n", ""))
        self.assertTrue(doc.endswith("\r\n"))


if __name__ == "__main__":
    unittest.main()
