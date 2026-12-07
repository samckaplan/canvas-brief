from __future__ import annotations

import os
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

from canvas_brief import store


class CorruptDatabaseTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = TemporaryDirectory()
        self._old = os.environ.get("CANVAS_BRIEF_HOME")
        os.environ["CANVAS_BRIEF_HOME"] = self._tmp.name
        self.db = Path(self._tmp.name) / "canvas.db"

    def tearDown(self) -> None:
        if self._old is None:
            os.environ.pop("CANVAS_BRIEF_HOME", None)
        else:
            os.environ["CANVAS_BRIEF_HOME"] = self._old
        self._tmp.cleanup()

    def test_corrupt_file_is_quarantined_and_replaced(self):
        self.db.write_bytes(b"this is definitely not a sqlite database")
        conn = store.connect()  # must not raise
        store.init(conn)
        self.addCleanup(conn.close)

        salvaged = store.last_recovery()
        self.assertIsNotNone(salvaged)
        self.assertTrue(Path(salvaged).exists())
        self.assertEqual(Path(salvaged).read_bytes(), b"this is definitely not a sqlite database")
        # The fresh database is usable.
        store.set_meta(conn, "k", "v")
        self.assertEqual(store.get_meta(conn, "k"), "v")

    def test_sidecar_files_move_with_the_corrupt_db(self):
        self.db.write_bytes(b"garbage")
        Path(str(self.db) + "-wal").write_bytes(b"wal")
        Path(str(self.db) + "-shm").write_bytes(b"shm")
        conn = store.connect()
        store.init(conn)
        self.addCleanup(conn.close)

        salvaged = store.last_recovery()
        # The old sidecars moved with the quarantined file...
        self.assertTrue(Path(salvaged + "-wal").exists())
        self.assertEqual(Path(salvaged + "-wal").read_bytes(), b"wal")
        # ...and the fresh database works (a new -wal is created for it, which
        # is expected and not the old one).
        store.set_meta(conn, "k", "v")
        self.assertEqual(store.get_meta(conn, "k"), "v")

    def test_two_recoveries_in_the_same_second_do_not_collide(self):
        self.db.write_bytes(b"first corrupt")
        conn = store.connect(); store.init(conn); conn.close()
        first = store.last_recovery()

        self.db.write_bytes(b"second corrupt")
        conn = store.connect(); store.init(conn); conn.close()
        second = store.last_recovery()

        self.assertNotEqual(first, second)
        self.assertTrue(Path(first).exists())
        self.assertTrue(Path(second).exists())
        self.assertEqual(Path(first).read_bytes(), b"first corrupt")
        self.assertEqual(Path(second).read_bytes(), b"second corrupt")

    def test_healthy_database_is_not_quarantined(self):
        conn = store.connect(); store.init(conn)
        store.set_meta(conn, "keep", "yes")
        conn.close()

        conn = store.connect()
        self.addCleanup(conn.close)
        self.assertIsNone(store.last_recovery())
        self.assertEqual(store.get_meta(conn, "keep"), "yes")


class AssignmentsBetweenTests(unittest.TestCase):
    """Filtering is by parsed instant, not by string comparison."""

    def setUp(self) -> None:
        self._tmp = TemporaryDirectory()
        self._old = os.environ.get("CANVAS_BRIEF_HOME")
        os.environ["CANVAS_BRIEF_HOME"] = self._tmp.name
        self.conn = store.connect()
        store.init(self.conn)

    def tearDown(self) -> None:
        self.conn.close()
        if self._old is None:
            os.environ.pop("CANVAS_BRIEF_HOME", None)
        else:
            os.environ["CANVAS_BRIEF_HOME"] = self._old
        self._tmp.cleanup()

    def add(self, aid, due_at):
        self.conn.execute(
            "INSERT INTO assignments (id, course_id, name, due_at, updated_at) VALUES (?,?,?,?,0)",
            (aid, "1", aid, due_at),
        )
        self.conn.commit()

    def test_boundary_included_regardless_of_format(self):
        self.add("z", "2026-12-06T00:00:00Z")
        self.add("naive", "2026-12-06T00:00:00")
        got = {r["id"] for r in store.assignments_between(self.conn, since="2026-12-06T00:00:00+00:00")}
        self.assertEqual(got, {"z", "naive"})

    def test_ordering_uses_the_real_instant_not_the_string(self):
        # 20:00-05:00 is 01:00Z the next day, which sorts *after* 00:00Z even
        # though its string starts with an earlier date.
        self.add("late", "2026-12-05T20:00:00-05:00")   # 2026-12-06T01:00Z
        self.add("mid", "2026-12-06T00:00:00Z")          # 2026-12-06T00:00Z
        order = [r["id"] for r in store.assignments_between(self.conn)]
        self.assertEqual(order, ["mid", "late"])

    def test_row_with_bad_due_date_is_skipped(self):
        self.add("good", "2026-12-06T00:00:00Z")
        self.add("bad", "not-a-date")
        got = [r["id"] for r in store.assignments_between(self.conn)]
        self.assertEqual(got, ["good"])

    def test_limit_applies_after_ordering(self):
        for i in range(5):
            self.add("a%d" % i, "2026-12-%02dT00:00:00Z" % (10 + i))
        got = [r["id"] for r in store.assignments_between(self.conn, limit=2)]
        self.assertEqual(got, ["a0", "a1"])


if __name__ == "__main__":
    unittest.main()
