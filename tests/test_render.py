from __future__ import annotations

import unittest

from canvas_brief import render


ITEM = {
    "title": "Pendulum Beats Lab",
    "hours": 5.0,
    "due": "Mon 07 Dec 15:00",
    "course": "Physics",
    "points": 20,
    "url": "https://school.instructure.com/courses/1/assignments/2",
    "reasons": ["due within a day"],
    "files": [
        {
            "path": "/Users/x/School/Pendulum-Beats-Lab.docx",
            "title": "Pendulum Beats Lab",
            "kind": "doc",
        }
    ],
}


class RenderFilesTests(unittest.TestCase):
    def test_card_shows_matched_files(self):
        html = render.item_card(ITEM)
        self.assertIn("Already on this Mac", html)
        self.assertIn("Pendulum-Beats-Lab.docx", html)
        self.assertIn("class='dfiles'", html)

    def test_card_without_files_has_no_file_block(self):
        html = render.item_card({**ITEM, "files": []})
        self.assertNotIn("dfiles", html)

    def test_file_path_is_escaped(self):
        evil = {
            **ITEM,
            "files": [{"path": "/x/<script>alert(1)</script>", "title": "bad", "kind": "doc"}],
        }
        html = render.item_card(evil)
        self.assertNotIn("<script>", html)
        self.assertIn("&lt;script&gt;", html)


if __name__ == "__main__":
    unittest.main()
