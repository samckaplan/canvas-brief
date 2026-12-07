"""Tests for the desktop app's view models. No network, no GUI."""

from __future__ import annotations

import os
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from tempfile import TemporaryDirectory

from canvas_brief import config, store, syncer, views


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


class TestRescan(ViewTestCase):
    """The document rescan path: change detection, pruning, and Canvas isolation."""

    def setUp(self) -> None:
        super().setUp()
        from tempfile import TemporaryDirectory

        self._docs = TemporaryDirectory()
        self.docs_dir = Path(self._docs.name)
        self.cfg["docs_dirs"] = [str(self.docs_dir)]
        config.save(self.cfg)

    def tearDown(self) -> None:
        self._docs.cleanup()
        super().tearDown()

    def write(self, name: str, text: str) -> Path:
        path = self.docs_dir / name
        path.write_text(text, encoding="utf-8")
        return path

    def test_first_scan_reports_all_files_as_new(self):
        self.write("syllabus.txt", "Final exam 2026-12-15")
        self.write("hw.md", "Homework due 2026-12-09")
        report = syncer.scan_documents(self.conn, self.cfg)
        self.assertEqual(report["scanned"], 2)
        self.assertEqual(len(report["new"]), 2)
        self.assertEqual(report["changed"], [])

    def test_rescan_without_changes_is_quiet(self):
        self.write("syllabus.txt", "Final exam 2026-12-15")
        syncer.scan_documents(self.conn, self.cfg)
        report = syncer.scan_documents(self.conn, self.cfg)
        self.assertEqual(report["new"], [])
        self.assertEqual(report["changed"], [])
        self.assertEqual(report["removed"], [])

    def test_edit_is_detected_as_changed_not_new(self):
        self.write("hw.md", "Homework 1 due 2026-12-09")
        syncer.scan_documents(self.conn, self.cfg)
        self.write("hw.md", "Homework 1 due 2026-12-09 plus extra credit")
        report = syncer.scan_documents(self.conn, self.cfg)
        self.assertEqual(report["new"], [])
        self.assertEqual(len(report["changed"]), 1)
        self.assertTrue(report["changed"][0].endswith("hw.md"))

    def test_deleted_file_is_pruned(self):
        victim = self.write("gone.txt", "temp")
        self.write("keep.txt", "stay")
        syncer.scan_documents(self.conn, self.cfg)
        victim.unlink()
        report = syncer.scan_documents(self.conn, self.cfg)
        self.assertEqual(len(report["removed"]), 1)
        self.assertEqual(store.counts(self.conn)["docs"], 1)

    def test_rescan_records_scan_meta(self):
        self.write("syllabus.txt", "hi")
        syncer.scan_documents(self.conn, self.cfg)
        meta = store.get_meta(self.conn, "docs_scan")
        self.assertIsNotNone(meta)
        self.assertEqual(meta["scanned"], 1)

    def test_extracted_text_survives_a_no_change_rescan(self):
        # The fast path returns excerpt '' for unchanged files; upsert must keep
        # the text we already extracted instead of blanking it.
        self.write("syllabus.txt", "Final exam 2026-12-15. Weeks 1-10.")
        syncer.scan_documents(self.conn, self.cfg)
        before = self.conn.execute("SELECT excerpt FROM docs").fetchone()["excerpt"]
        self.assertTrue(before)

        syncer.scan_documents(self.conn, self.cfg)
        after = self.conn.execute("SELECT excerpt FROM docs").fetchone()["excerpt"]
        self.assertEqual(before, after)

    def test_changed_file_is_re_extracted(self):
        import time as _time

        self.write("syllabus.txt", "first version")
        syncer.scan_documents(self.conn, self.cfg)
        _time.sleep(0.02)
        self.write("syllabus.txt", "second version with brand new content")
        report = syncer.scan_documents(self.conn, self.cfg)
        self.assertEqual(len(report["changed"]), 1)
        after = self.conn.execute("SELECT excerpt FROM docs").fetchone()["excerpt"]
        self.assertIn("brand new content", after)

    def test_google_native_files_are_not_read(self):
        # Native Docs/Sheets/Slides are not local files; Drive presents a
        # pointer. The scanner must ignore them rather than choke.
        self.write("report.gdoc", "https://docs.google.com/document/d/abc/edit")
        self.write("sheet.gsheet", "https://docs.google.com/spreadsheets/d/xyz/edit")
        self.write("real.txt", "actual content")
        report = syncer.scan_documents(self.conn, self.cfg)
        self.assertEqual(report["scanned"], 1)
        self.assertTrue(report["new"][0].endswith("real.txt"))

    def test_pruning_is_scoped_to_folders_that_were_readable(self):
        # Two folders. One becomes unreadable. A file deleted from the readable
        # one must still be pruned; rows under the unreadable one must survive.
        from tempfile import TemporaryDirectory

        other = TemporaryDirectory()
        self.addCleanup(other.cleanup)
        other_dir = Path(other.name)
        (other_dir / "kept.pdf").write_text("content in the other folder", encoding="utf-8")
        self.write("doomed.txt", "delete me")
        self.cfg["docs_dirs"] = [str(self.docs_dir), str(other_dir)]
        config.save(self.cfg)

        syncer.scan_documents(self.conn, self.cfg)
        self.assertEqual(store.counts(self.conn)["docs"], 2)

        (self.docs_dir / "doomed.txt").unlink()

        original = os.listdir

        def deny(path, *args, **kwargs):
            if str(path) == str(other_dir):
                raise PermissionError(1, "Operation not permitted")
            return original(path, *args, **kwargs)

        os.listdir = deny
        try:
            report = syncer.scan_documents(self.conn, self.cfg)
        finally:
            os.listdir = original

        self.assertEqual(len(report["removed"]), 1)
        self.assertTrue(report["removed"][0].endswith("doomed.txt"))
        # The unreadable folder's file is untouched.
        remaining = [row["path"] for row in self.conn.execute("SELECT path FROM docs")]
        self.assertEqual(len(remaining), 1)
        self.assertTrue(remaining[0].endswith("kept.pdf"))

    def test_rescan_without_folders_reports_cleanly(self):
        self.cfg["docs_dirs"] = []
        config.save(self.cfg)
        result = views.rescan_docs(self.conn, self.cfg)
        self.assertFalse(result["ok"])
        self.assertIn("No document folders", result["error"])

    def test_unreadable_root_does_not_prune_the_index(self):
        # A folder that exists but cannot be listed must NOT be mistaken for
        # "every file was deleted". This was a real bug: launchd was denied
        # access to the Google Drive mount and the index was wiped.
        self.write("syllabus.txt", "Final exam 2026-12-15")
        self.write("hw.md", "Homework due 2026-12-09")
        syncer.scan_documents(self.conn, self.cfg)
        self.assertEqual(store.counts(self.conn)["docs"], 2)

        original = os.listdir

        def deny(path, *args, **kwargs):
            if str(path) == str(self.docs_dir):
                raise PermissionError(1, "Operation not permitted")
            return original(path, *args, **kwargs)

        os.listdir = deny
        try:
            report = syncer.scan_documents(self.conn, self.cfg)
        finally:
            os.listdir = original

        self.assertTrue(report["errors"])
        self.assertEqual(report["removed"], [])
        self.assertEqual(store.counts(self.conn)["docs"], 2)  # nothing lost


    def test_cloud_only_placeholder_is_reported_and_never_pruned(self):
        # Drive lists a not-yet-downloaded file as a zero-length link whose
        # os.readlink is '' and whose stat fails. It must be reported as
        # "in Drive, not downloaded" and, crucially, must not be deleted from
        # the index after a real file is replaced by such a placeholder.
        from canvas_brief.drivescan import is_cloud_placeholder

        real = self.write("handout.pdf", "%PDF-1.4 fake syllabus content")
        syncer.scan_documents(self.conn, self.cfg)
        self.assertEqual(store.counts(self.conn)["docs"], 1)

        # Simulate eviction: replace the file with a dangling, target-less link.
        real.unlink()
        os.symlink("", str(real))
        self.assertTrue(is_cloud_placeholder(real))

        report = syncer.scan_documents(self.conn, self.cfg)
        self.assertEqual(len(report["cloud_only"]), 1)
        self.assertEqual(report["removed"], [])
        self.assertEqual(store.counts(self.conn)["docs"], 1)  # still indexed

    def test_cloud_placeholder_helper_is_false_for_real_files(self):
        from canvas_brief.drivescan import is_cloud_placeholder

        real = self.write("real.txt", "content")
        self.assertFalse(is_cloud_placeholder(real))
        self.assertFalse(is_cloud_placeholder(self.docs_dir))  # directories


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


class TestDocumentAttachment(ViewTestCase):
    def add_doc(self, path: str, title: str, excerpt: str) -> None:
        store.upsert_docs(
            self.conn,
            [{"path": path, "title": title, "excerpt": excerpt, "mtime": 1.0, "size": 1}],
        )

    def test_recommendation_carries_the_matching_file(self):
        self.add_course(1, "Physics")
        self.add_assignment("a1", 1, "Pendulum Beats Lab", timedelta(days=1), points=20)
        self.add_doc(
            "/Users/x/School/GoogleDocs/Documents/Pendulum-Beats-Lab-Report.docx",
            "Pendulum Beats Lab Report",
            "beats per minute of the pendulum, measured three times",
        )
        recs = views.recommend(self.conn, self.cfg)
        self.assertEqual(len(recs), 1)
        titles = [f["title"] for f in recs[0]["files"]]
        self.assertIn("Pendulum Beats Lab Report", titles)

    def test_unrelated_document_is_not_attached(self):
        self.add_course(1, "Physics")
        self.add_assignment("a1", 1, "Pendulum Beats Lab", timedelta(days=1), points=20)
        self.add_doc(
            "/Users/x/School/GoogleDocs/Documents/Ancient-Rome-Essay.docx",
            "Ancient Rome Essay",
            "aqueducts, legions, and the senate of the republic",
        )
        recs = views.recommend(self.conn, self.cfg)
        self.assertEqual(recs[0]["files"], [])

    def test_dashboard_reports_the_library(self):
        self.add_course(1, "Physics")
        self.add_doc("/Users/x/School/a.docx", "A", "word word word")
        self.add_doc("/Users/x/School/b.pptx", "B", "word word words")
        data = views.dashboard(self.conn, self.cfg)
        self.assertEqual(data["library"]["indexed"], 2)
        self.assertEqual(data["library"]["kinds"], {"doc": 1, "slides": 1})

    def test_search_is_all_words(self):
        self.add_doc("/Users/x/School/gold-rush-notes.docx", "Gold Rush Notes", "mining camps")
        self.add_doc("/Users/x/School/rome.docx", "Rome", "aqueducts")
        hit = views.search_docs(self.conn, "gold mining")
        self.assertEqual(len(hit["results"]), 1)
        miss = views.search_docs(self.conn, "gold aqueducts")
        self.assertEqual(miss["results"], [])

    def test_reveal_refuses_unknown_paths(self):
        result = views.reveal_doc(self.conn, "/etc/passwd")
        self.assertFalse(result["ok"])
        self.assertIn("index", result["error"].lower())


class TestIngestViaView(ViewTestCase):
    def test_ingest_copies_into_local_folder_and_scans(self):
        from pathlib import Path

        cloud = Path(self._tmp.name) / "cloud"
        local = Path(self._tmp.name) / "local"
        (cloud / "Spanish").mkdir(parents=True)
        (cloud / "Spanish" / "Mi Picasso.docx").write_bytes(b"PK\x03\x04notreally")
        self.cfg["ingest_from"] = [str(cloud)]
        self.cfg["ingest_to"] = str(local)
        self.cfg["docs_dirs"] = [str(local)]

        result = views.ingest_documents(self.conn, self.cfg)
        self.assertTrue(result["ok"])
        self.assertEqual(result["copied"], 1)
        self.assertTrue((local / "Spanish" / "Mi Picasso.docx").exists())
        self.assertGreaterEqual(result["scanned"], 1)

        # Running again copies nothing new.
        again = views.ingest_documents(self.conn, self.cfg)
        self.assertEqual(again["copied"], 0)

    def test_ingest_without_configuration_is_a_noop(self):
        self.cfg.pop("ingest_to", None)
        self.cfg["ingest_from"] = []
        result = views.ingest_documents(self.conn, self.cfg)
        self.assertFalse(result["ok"])
        self.assertTrue(result.get("skipped"))


class TestPlannerNavigation(ViewTestCase):
    def test_next_week_advances(self):
        # Regression: "next" used to return the current week's start, so the
        # forward arrow did nothing.
        first = views.planner(self.conn, self.cfg)
        second = views.planner(self.conn, self.cfg, first["next"])
        self.assertNotEqual(first["start"], second["start"])
        self.assertLess(first["start"], second["start"])

    def test_prev_then_next_is_identity(self):
        first = views.planner(self.conn, self.cfg)
        second = views.planner(self.conn, self.cfg, first["next"])
        back = views.planner(self.conn, self.cfg, second["prev"])
        self.assertEqual(back["start"], first["start"])

    def test_start_is_a_monday(self):
        from datetime import date

        first = views.planner(self.conn, self.cfg)
        self.assertEqual(date.fromisoformat(first["start"]).weekday(), 0)

    def test_bad_week_start_falls_back(self):
        result = views.planner(self.conn, self.cfg, "not-a-date")
        from datetime import date

        self.assertEqual(date.fromisoformat(result["start"]).weekday(), 0)


if __name__ == "__main__":
    unittest.main()
