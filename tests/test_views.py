"""Tests for the desktop app's view models. No network, no GUI."""

from __future__ import annotations

import os
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from tempfile import TemporaryDirectory

from canvas_brief import config, store, views


class ViewTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = TemporaryDirectory()
        self._old_home = os.environ.get("CANVAS_BRIEF_HOME")
        os.environ["CANVAS_BRIEF_HOME"] = self._tmp.name
        self.conn = store.connect()
        store.init(self.conn)
        self.cfg = config.load()
        self.cfg["canvas_base_url"] = "https://school.instructure.com"

    def tearDown(self) -> None:
        self.conn.close()
        if self._old_home is None:
            os.environ.pop("CANVAS_BRIEF_HOME", None)
        else:
            os.environ["CANVAS_BRIEF_HOME"] = self._old_home
        self._tmp.cleanup()

    def add_course(self, course_id: int, name: str, score=None) -> None:
        store.upsert_courses(
            self.conn,
            [
                {
                    "id": course_id,
                    "name": name,
                    "enrollments": (
                        [{"computed_current_score": score}] if score is not None else []
                    ),
                }
            ],
        )

    def add_assignment(
        self,
        assignment_id: str,
        course_id: int,
        name: str,
        due_delta: timedelta,
        points=None,
        score=None,
        missing=False,
        submitted=False,
    ) -> None:
        due = (datetime.now(timezone.utc) + due_delta).strftime("%Y-%m-%dT%H:%M:%SZ")
        self.conn.execute(
            """
            INSERT INTO assignments (id, course_id, name, due_at, points_possible,
                assignment_group_id, html_url, submission_types, has_submitted,
                missing, graded, score, updated_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
            """,
            (
                assignment_id,
                str(course_id),
                name,
                due,
                points,
                "1",
                "https://school.instructure.com/courses/{}/assignments/{}".format(
                    course_id, assignment_id
                ),
                '["online_text_entry"]',
                1 if submitted else 0,
                1 if missing else 0,
                1 if score is not None else 0,
                score,
                0,
            ),
        )
        self.conn.commit()


class TestGradeEstimates(ViewTestCase):
    def test_estimates_percentage_when_canvas_gives_none(self):
        self.add_course(1, "Rsp To Lit H - Birkett", score=None)
        self.add_assignment("a1", 1, "Essay", timedelta(days=-5), points=100, score=92)
        self.add_assignment("a2", 1, "Quiz", timedelta(days=-3), points=50, score=48)
        self.add_assignment("a3", 1, "Ungraded", timedelta(days=2), points=100)

        dashboard = views.dashboard(self.conn, self.cfg)
        course = dashboard["courses"][0]

        self.assertTrue(course["estimated"])
        self.assertAlmostEqual(course["score"], round(100 * 140 / 150, 1), places=1)
        self.assertEqual(course["graded"], 2)

    def test_published_score_is_preferred_over_estimate(self):
        self.add_course(1, "Physics", score=88.0)
        self.add_assignment("a1", 1, "Lab", timedelta(days=-2), points=100, score=50)

        dashboard = views.dashboard(self.conn, self.cfg)
        self.assertFalse(dashboard["courses"][0]["estimated"])
        self.assertEqual(dashboard["courses"][0]["score"], 88.0)

    def test_zero_point_assignments_do_not_break_estimate(self):
        self.add_course(1, "Music", score=None)
        self.add_assignment("a1", 1, "Participation", timedelta(days=-1), points=0, score=None)
        estimates = store.grade_estimates(self.conn)
        self.assertNotIn("1", estimates)


class TestRecommendations(ViewTestCase):
    def test_missing_work_is_recommended(self):
        self.add_course(1, "Biology", score=70)
        self.add_assignment("a1", 1, "Lab report", timedelta(days=-1), points=60, missing=True)
        recs = views.recommend(self.conn, self.cfg)
        self.assertTrue(any("Lab report" == item["title"] for item in recs))

    def test_ambiguous_past_due_is_not_recommended(self):
        self.add_course(1, "History", score=90)
        # Past due, no missing flag, not graded: probably collected in class.
        self.add_assignment("a1", 1, "Reading check", timedelta(days=-3), points=10)
        recs = views.recommend(self.conn, self.cfg)
        self.assertEqual(recs, [])

    def test_done_and_hidden_are_excluded(self):
        self.add_course(1, "Math", score=80)
        self.add_assignment("a1", 1, "Problem set", timedelta(hours=6), points=20)
        self.add_assignment("a2", 1, "Another", timedelta(hours=8), points=20)
        store.set_action(self.conn, "a1", "done")
        store.set_action(self.conn, "a2", "hidden")
        self.assertEqual(views.recommend(self.conn, self.cfg), [])

    def test_submitted_work_is_excluded(self):
        self.add_course(1, "Math", score=80)
        self.add_assignment("a1", 1, "Done already", timedelta(hours=5), points=20, submitted=True)
        self.assertEqual(views.recommend(self.conn, self.cfg), [])


class TestSessions(ViewTestCase):
    def setUp(self) -> None:
        super().setUp()
        self.add_course(1, "Chemistry", score=85)

    def test_sessions_land_before_the_deadline(self):
        self.add_assignment("a1", 1, "Lab", timedelta(days=3), points=40)
        result = views.suggest_sessions(self.conn, self.cfg)
        self.assertGreater(result["created"], 0)

        sessions = store.list_sessions(self.conn)
        deadline = datetime.now(timezone.utc) + timedelta(days=3)
        for session in sessions:
            from canvas_brief.priority import parse_when

            start = parse_when(session["start_at"])
            end = parse_when(session["end_at"])
            self.assertIsNotNone(start)
            self.assertLess(start, deadline)
            self.assertLess(start, end)

    def test_sessions_do_not_overlap(self):
        self.add_assignment("a1", 1, "Lab", timedelta(days=4), points=40)
        self.add_assignment("a2", 1, "Essay", timedelta(days=4), points=40)
        views.suggest_sessions(self.conn, self.cfg)

        from canvas_brief.priority import parse_when

        spans = sorted(
            (parse_when(item["start_at"]), parse_when(item["end_at"]))
            for item in store.list_sessions(self.conn)
        )
        for previous, following in zip(spans, spans[1:]):
            self.assertLessEqual(previous[1], following[0])

    def test_dismissed_sessions_disappear(self):
        self.add_assignment("a1", 1, "Lab", timedelta(days=2), points=40)
        views.suggest_sessions(self.conn, self.cfg)
        session = store.list_sessions(self.conn)[0]
        views.dismiss_session(self.conn, session["id"])
        remaining = store.list_sessions(self.conn)
        self.assertNotIn(session["id"], [item["id"] for item in remaining])

    def test_move_reschedules_without_growing(self):
        self.add_assignment("a1", 1, "Lab", timedelta(days=2), points=40)
        views.suggest_sessions(self.conn, self.cfg)
        session = store.list_sessions(self.conn)[0]
        new_start = "2030-01-02T17:00:00+00:00"
        views.move_session(self.conn, session["id"], new_start)
        moved = [item for item in store.list_sessions(self.conn) if item["id"] == session["id"]][0]
        self.assertTrue(moved["start_at"].startswith("2030-01-02T17:00"))


class TestPrivacy(ViewTestCase):
    def test_open_url_is_restricted_to_canvas(self):
        self.assertTrue(
            views.allowed_url("https://school.instructure.com/courses/1", self.cfg)
        )
        self.assertFalse(views.allowed_url("https://evil.example.com/steal", self.cfg))
        self.assertFalse(views.allowed_url("file:///etc/passwd", self.cfg))
        self.assertFalse(views.allowed_url("javascript:alert(1)", self.cfg))

    def test_data_delete_clears_canvas_rows(self):
        self.add_course(1, "Math", score=80)
        self.add_assignment("a1", 1, "Quiz", timedelta(days=1), points=10)
        views.delete_data(self.conn, self.cfg, "synced")
        counts = store.counts(self.conn)
        self.assertEqual(counts["assignments"], 0)
        self.assertEqual(counts["courses"], 0)


if __name__ == "__main__":
    unittest.main()
