"""Smoke tests. No network, no Canvas account required.

These cover the parts that would silently corrupt your briefing if wrong: date
parsing, ranking, document extraction, and the read-only guarantee.
"""

from __future__ import annotations

import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from tempfile import TemporaryDirectory

from canvas_brief import config, priority
from canvas_brief.canvas import Canvas, CanvasError


class TestParsing(unittest.TestCase):
    def test_parses_canvas_timestamps(self):
        parsed = priority.parse_when("2026-11-14T04:59:59Z")
        self.assertIsNotNone(parsed)
        self.assertEqual(parsed.year, 2026)
        self.assertEqual(parsed.tzinfo, timezone.utc)

    def test_rejects_garbage(self):
        self.assertIsNone(priority.parse_when("not a date"))
        self.assertIsNone(priority.parse_when(""))
        self.assertIsNone(priority.parse_when(None))

    def test_normalize_base_url(self):
        cases = {
            "school.instructure.com": "https://school.instructure.com",
            "https://school.instructure.com/": "https://school.instructure.com",
            "https://school.instructure.com/courses/123": "https://school.instructure.com",
        }
        for raw, expected in cases.items():
            self.assertEqual(config.normalize_base_url(raw), expected)


class TestRanking(unittest.TestCase):
    def test_overdue_beats_everything(self):
        now = datetime.now(timezone.utc)
        overdue = priority.score_item(
            title="Late essay", kind="assignment", due=now - timedelta(days=2), now=now
        )
        future = priority.score_item(
            title="Quiz", kind="quiz", due=now + timedelta(hours=5), now=now
        )
        self.assertGreater(overdue["score"], future["score"])

    def test_exam_outranks_discussion_same_deadline(self):
        now = datetime.now(timezone.utc)
        due = now + timedelta(days=3)
        exam = priority.score_item(title="Midterm 2", kind="quiz", due=due, now=now)
        post = priority.score_item(title="Week 5 discussion", kind="discussion", due=due, now=now)
        self.assertGreater(exam["score"], post["score"])
        self.assertEqual(exam["work_type"], "exam")

    def test_missing_submission_gets_boost(self):
        now = datetime.now(timezone.utc)
        due = now + timedelta(days=4)
        plain = priority.score_item(title="Lab 3", kind="assignment", due=due, now=now)
        missing = priority.score_item(
            title="Lab 3", kind="assignment", due=due, missing=True, now=now
        )
        self.assertGreater(missing["score"], plain["score"])

    def test_low_grade_adds_pressure(self):
        now = datetime.now(timezone.utc)
        due = now + timedelta(days=5)
        fine = priority.score_item(
            title="Reading", kind="assignment", due=due, course_score=95.0, now=now
        )
        struggling = priority.score_item(
            title="Reading", kind="assignment", due=due, course_score=62.0, now=now
        )
        self.assertGreater(struggling["score"], fine["score"])


class TestDocuments(unittest.TestCase):
    def test_plain_text_and_signals(self):
        from canvas_brief import docs

        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "syllabus.txt"
            path.write_text("Midterm 2 is on Nov 14. Final exam Dec 12. Chapter 4 readings.")
            text = docs.extract_text(path)
            self.assertIn("Midterm 2", text)
            signals = priority.find_signals(text)
            joined = " ".join(signals).lower()
            self.assertIn("nov 14", joined)
            self.assertIn("midterm", joined)

    def test_docx_like_zip_is_handled_gracefully(self):
        from canvas_brief import docs

        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "broken.docx"
            path.write_bytes(b"this is not a zip file")
            self.assertEqual(docs.extract_text(path), "")


class TestReadOnlyGuarantee(unittest.TestCase):
    def test_client_refuses_non_get(self):
        client = Canvas("https://example.instructure.com", "fake-token")
        self.assertEqual(client.ALLOWED_METHODS, ("GET",))

    def test_drivescan_module_has_no_write_mode(self):
        source = (Path(__file__).parent.parent / "canvas_brief" / "drivescan.py").read_text()
        for forbidden in ('"w")', "'w')", '"a")', "'a')", '"wb")', "write_text", "unlink("):
            self.assertNotIn(forbidden, source, "drivescan.py must stay read-only")


if __name__ == "__main__":
    unittest.main()
