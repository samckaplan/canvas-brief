from __future__ import annotations

import os
import unittest
from tempfile import TemporaryDirectory

from canvas_brief import cli, store


class FindCommandTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = TemporaryDirectory()
        self._old = os.environ.get("CANVAS_BRIEF_HOME")
        os.environ["CANVAS_BRIEF_HOME"] = self._tmp.name
        conn = store.connect()
        store.init(conn)
        store.upsert_docs(
            conn,
            [
                {
                    "path": "/Users/x/School/Gold-Rush-Notes.docx",
                    "title": "Gold Rush Notes",
                    "excerpt": "mining camps and claims in California",
                    "mtime": 1.0,
                    "size": 1,
                }
            ],
        )
        conn.close()

    def tearDown(self) -> None:
        if self._old is None:
            os.environ.pop("CANVAS_BRIEF_HOME", None)
        else:
            os.environ["CANVAS_BRIEF_HOME"] = self._old
        self._tmp.cleanup()

    class _Args:
        def __init__(self, query, text=False, limit=25):
            self.query = query
            self.text = text
            self.limit = limit

    def test_match_returns_zero(self):
        self.assertEqual(cli.cmd_find(self._Args("gold mining")), 0)

    def test_no_match_returns_one(self):
        self.assertEqual(cli.cmd_find(self._Args("aqueduct rome")), 1)

    def test_all_words_required(self):
        self.assertEqual(cli.cmd_find(self._Args("gold aqueduct")), 1)


if __name__ == "__main__":
    unittest.main()
