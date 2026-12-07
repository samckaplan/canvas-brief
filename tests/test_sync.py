from __future__ import annotations

import os
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

from canvas_brief import config, store, syncer


class _StubCanvas:
    """Stands in for the Canvas client: every GET returns empty, no network."""

    rate_remaining = 100

    def __init__(self, *args, **kwargs) -> None:
        pass

    def courses(self):
        return []

    def assignments(self, course_id):
        return []

    def planner_items(self, start, end):
        return []

    def todo(self):
        return []

    def missing_submissions(self):
        return []


class SyncProblemsTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = TemporaryDirectory()
        self._old_home = os.environ.get("CANVAS_BRIEF_HOME")
        self._old_token = os.environ.get("CANVAS_TOKEN")
        os.environ["CANVAS_BRIEF_HOME"] = self._tmp.name
        os.environ["CANVAS_TOKEN"] = "test-token"
        self.conn = store.connect()
        store.init(self.conn)
        self.cfg = config.load()
        self.cfg["canvas_base_url"] = "https://school.instructure.com"
        self.docs_dir = Path(self._tmp.name) / "docs"
        self.docs_dir.mkdir()
        (self.docs_dir / "a.txt").write_text("hello")
        self.cfg["docs_dirs"] = [str(self.docs_dir)]
        self._real_canvas = syncer.Canvas
        syncer.Canvas = _StubCanvas

    def tearDown(self) -> None:
        syncer.Canvas = self._real_canvas
        self.conn.close()
        for key, old in (("CANVAS_BRIEF_HOME", self._old_home), ("CANVAS_TOKEN", self._old_token)):
            if old is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = old
        self._tmp.cleanup()

    def test_clean_sync_reports_no_problems(self):
        result = syncer.run(self.conn, self.cfg)
        self.assertTrue(result["ok"])
        self.assertEqual(result["problems"], [])
        self.assertEqual(result["counts"]["docs"], 1)

    def test_unreadable_docs_folder_becomes_a_problem(self):
        original = os.listdir

        def deny(path, *args, **kwargs):
            if str(path) == str(self.docs_dir):
                raise PermissionError(1, "Operation not permitted")
            return original(path, *args, **kwargs)

        os.listdir = deny
        try:
            result = syncer.run(self.conn, self.cfg)
        finally:
            os.listdir = original

        self.assertTrue(result["ok"])  # the sync itself still succeeds
        self.assertTrue(
            any("documents" in p for p in result["problems"]),
            "a folder that could not be read must be reported, got: %r" % (result["problems"],),
        )

    def test_missing_canvas_config_raises_syncerror(self):
        self.cfg["canvas_base_url"] = ""
        with self.assertRaises(syncer.SyncError):
            syncer.run(self.conn, self.cfg)


class ApiProblemsPassthroughTests(SyncProblemsTests):
    """The app must not report a clean sync when a step actually failed."""

    def test_refresh_returns_problems_to_the_ui(self):
        try:
            from canvas_brief import app as app_module
        except Exception as exc:  # pragma: no cover - pywebview always present here
            self.skipTest("pywebview not importable: %s" % exc)

        config.save(self.cfg)
        api = app_module.Api()
        # Make the docs folder unreadable so the scan reports an error.
        original = os.listdir

        def deny(path, *args, **kwargs):
            if str(path) == str(self.docs_dir):
                raise PermissionError(1, "Operation not permitted")
            return original(path, *args, **kwargs)

        os.listdir = deny
        try:
            result = api.refresh()
        finally:
            os.listdir = original

        self.assertTrue(result["ok"])
        self.assertIn("problems", result)
        self.assertTrue(
            any("documents" in p for p in result["problems"]),
            result["problems"],
        )


if __name__ == "__main__":
    unittest.main()
