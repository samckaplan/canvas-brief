"""Tests for the Google Docs exporter. No network, no Keychain, no GUI.

Everything Google-facing is monkeypatched: we test the logic that decides what
to export and what to store, not Google's availability.
"""

from __future__ import annotations

import json
import os
import unittest
from tempfile import TemporaryDirectory
from unittest import mock

from canvas_brief import config, gdrive, store, views

NATIVE_DOC = "application/vnd.google-apps.document"
NATIVE_SHEET = "application/vnd.google-apps.spreadsheet"


class GdriveTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = TemporaryDirectory()
        self._old_home = os.environ.get("CANVAS_BRIEF_HOME")
        os.environ["CANVAS_BRIEF_HOME"] = self._tmp.name
        self.conn = store.connect()
        store.init(self.conn)
        self.cfg = config.load()

        # Credentials come from the environment, so we never touch Keychain.
        self._old_creds = os.environ.get("CANVAS_BRIEF_GOOGLE_CREDENTIALS")
        os.environ["CANVAS_BRIEF_GOOGLE_CREDENTIALS"] = json.dumps(
            {"client_id": "id", "client_secret": "secret", "refresh_token": "refresh"}
        )

    def tearDown(self) -> None:
        self.conn.close()
        for key, old in (
            ("CANVAS_BRIEF_HOME", self._old_home),
            ("CANVAS_BRIEF_GOOGLE_CREDENTIALS", self._old_creds),
        ):
            if old is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = old
        self._tmp.cleanup()


class TestCredentials(GdriveTestCase):
    def test_credentials_read_from_environment(self):
        creds = gdrive.load_credentials()
        self.assertEqual(creds["refresh_token"], "refresh")
        self.assertTrue(gdrive.connected())

    def test_bad_environment_json_is_ignored(self):
        os.environ["CANVAS_BRIEF_GOOGLE_CREDENTIALS"] = "{not json"
        self.assertIsNone(gdrive.load_credentials())
        self.assertFalse(gdrive.connected())


class TestExportMapping(GdriveTestCase):
    def test_only_google_native_types_are_exported(self):
        self.assertIn(NATIVE_DOC, gdrive.EXPORT_TYPES)
        self.assertIn(NATIVE_SHEET, gdrive.EXPORT_TYPES)
        # Uploaded files are ordinary files; the folder scan handles them.
        self.assertNotIn("application/pdf", gdrive.EXPORT_TYPES)

    def test_epoch_parses_drive_timestamps(self):
        value = gdrive._epoch("2026-12-07T10:00:00.000Z")
        self.assertGreater(value, 1_700_000_000)
        self.assertEqual(gdrive._epoch(None), 0.0)
        self.assertEqual(gdrive._epoch("nonsense"), 0.0)


class TestSync(GdriveTestCase):
    def _files(self):
        return [
            {
                "id": "doc1",
                "name": "Lit essay draft",
                "mimeType": NATIVE_DOC,
                "modifiedTime": "2026-12-01T10:00:00.000Z",
            },
            {
                "id": "sheet1",
                "name": "Budget",
                "mimeType": NATIVE_SHEET,
                "modifiedTime": "2026-12-02T10:00:00.000Z",
            },
        ]

    def test_export_writes_rows_into_the_docs_table(self):
        with mock.patch.object(gdrive, "refresh_access_token", return_value="token"), \
             mock.patch.object(gdrive, "list_native_files", return_value=self._files()), \
             mock.patch.object(
                 gdrive,
                 "export_text",
                 side_effect=lambda token, fid, mime: "Final exam on 2026-12-15" if fid == "doc1" else "a,b,c",
             ):
            result = gdrive.sync(self.conn, self.cfg)

        self.assertEqual(result["total"], 2)
        self.assertEqual(result["exported"], 2)
        rows = {row["path"]: row for row in self.conn.execute("SELECT * FROM docs")}
        self.assertIn("gdrive://doc1", rows)
        self.assertEqual(rows["gdrive://doc1"]["title"], "Lit essay draft")
        self.assertIn("Final exam", rows["gdrive://doc1"]["excerpt"])
        self.assertIn("a,b,c", rows["gdrive://sheet1"]["excerpt"])
        # Signals were mined from the exported text.
        self.assertTrue(json.loads(rows["gdrive://doc1"]["signals"]))

    def test_unchanged_documents_are_not_re_exported(self):
        calls = {"n": 0}

        def counting_export(token, fid, mime):
            calls["n"] += 1
            return "text"

        common = dict(
            refresh_access_token="token",
            list_native_files=self._files(),
        )
        with mock.patch.object(gdrive, "refresh_access_token", return_value=common["refresh_access_token"]), \
             mock.patch.object(gdrive, "list_native_files", return_value=common["list_native_files"]), \
             mock.patch.object(gdrive, "export_text", side_effect=counting_export):
            first = gdrive.sync(self.conn, self.cfg)
            second = gdrive.sync(self.conn, self.cfg)

        self.assertEqual(first["exported"], 2)
        # Second run: nothing changed, so no further export calls at all.
        self.assertEqual(second["exported"], 0)
        self.assertEqual(second["unchanged"], 2)
        self.assertEqual(calls["n"], 2)

    def test_a_failed_export_is_reported_not_fatal(self):
        def flaky(token, fid, mime):
            if fid == "sheet1":
                raise gdrive.GoogleError("403 forbidden")
            return "ok text"

        with mock.patch.object(gdrive, "refresh_access_token", return_value="token"), \
             mock.patch.object(gdrive, "list_native_files", return_value=self._files()), \
             mock.patch.object(gdrive, "export_text", side_effect=flaky):
            result = gdrive.sync(self.conn, self.cfg)

        self.assertEqual(result["exported"], 1)
        self.assertEqual(len(result["failed"]), 1)
        self.assertIn("Budget", result["failed"][0])

    def test_sync_requires_credentials(self):
        os.environ.pop("CANVAS_BRIEF_GOOGLE_CREDENTIALS", None)
        with mock.patch.object(gdrive.subprocess, "run", side_effect=OSError("no keychain")):
            with self.assertRaises(gdrive.GoogleError):
                gdrive.sync(self.conn, self.cfg)


class TestInteractionWithLocalScan(GdriveTestCase):
    """The two sources share one table and must not delete each other."""

    def test_local_prune_does_not_remove_exported_google_docs(self):
        now = 1_700_000_000.0
        store.upsert_docs(
            self.conn,
            [
                {
                    "path": "gdrive://doc1",
                    "title": "Essay",
                    "mtime": now,
                    "size": 10,
                    "sha256": "abc",
                    "excerpt": "hello",
                    "signals": [],
                }
            ],
        )
        self.assertEqual(store.count_google_docs(self.conn), 1)

        # A folder scan that sees no local files must not touch the gdrive row.
        removed = store.prune_docs(self.conn, keep_paths=[])
        self.assertEqual(removed, [])
        self.assertEqual(store.counts(self.conn)["docs"], 1)

    def test_forget_removes_rows_and_credentials(self):
        store.upsert_docs(
            self.conn,
            [
                {
                    "path": "gdrive://doc1",
                    "title": "Essay",
                    "mtime": 1.0,
                    "size": 1,
                    "sha256": "x",
                    "excerpt": "",
                    "signals": [],
                }
            ],
        )
        with mock.patch.object(gdrive, "clear_credentials") as cleared:
            removed = gdrive.forget(self.conn)
        self.assertEqual(removed, 1)
        self.assertEqual(store.count_google_docs(self.conn), 0)
        cleared.assert_called_once()


class TestLinkAllowlist(GdriveTestCase):
    def test_google_device_page_is_allowed(self):
        self.assertTrue(views.allowed_url("https://google.com/device", self.cfg))
        self.assertTrue(views.allowed_url("https://accounts.google.com/o/oauth2", self.cfg))

    def test_arbitrary_hosts_are_still_refused(self):
        self.assertFalse(views.allowed_url("https://evil.example.com/x", self.cfg))
        self.assertFalse(views.allowed_url("https://notgoogle.com/device", self.cfg))
        self.assertFalse(views.allowed_url("javascript:alert(1)", self.cfg))


if __name__ == "__main__":
    unittest.main()
