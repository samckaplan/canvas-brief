from __future__ import annotations

import unittest

from canvas_brief import cli


class SummarizeTests(unittest.TestCase):
    def test_next_item_and_counts(self):
        briefing = {
            "top": [{"course": "Physics", "title": "Pendulum Lab", "hours": 5.0}],
            "overdue_count": 1,
            "urgent": [{}, {}],
        }
        text = cli._summarize(briefing)
        self.assertIn("Physics: Pendulum Lab (in 5h)", text)
        self.assertIn("1 overdue", text)
        self.assertIn("2 due in 48h", text)

    def test_late_work_shows_days(self):
        briefing = {
            "top": [{"course": "Music", "title": "Feedback", "hours": -495.0}],
            "overdue_count": 1,
            "urgent": [],
        }
        text = cli._summarize(briefing)
        self.assertIn("(21d late)", text)
        self.assertNotIn("495h", text)

    def test_empty_briefing(self):
        self.assertEqual(cli._summarize({}), "Nothing urgent right now.")


if __name__ == "__main__":
    unittest.main()
