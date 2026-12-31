"""A release may advance only after its own downloaded archive passes the restore check."""

import contextlib
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backup"))
import release_backup_r2 as backup
import archive


class RestoreGateTests(unittest.TestCase):
    def test_restore_checks_remaining_space_before_docker_starts(self):
        gib = 1024**3
        dump_bytes = 16 * 1024**2
        tar = Mock(name="downloaded archive")
        tar.name = "/spool/job/restored.tar"
        tar.getmember.return_value.size = dump_bytes
        metadata = {"database_image": "postgres:17-alpine", "database_bytes": gib}
        required = archive.LOKI_RESERVE + archive.RESTORE_MARGIN + dump_bytes + 3 * gib

        with (
            patch.object(archive.shutil, "disk_usage") as usage,
            patch.object(archive.subprocess, "run", side_effect=AssertionError("Docker started")) as docker,
        ):
            usage.return_value.free = required - 1
            with self.assertRaisesRegex(RuntimeError, "Loki"):
                archive.restore_database(tar, metadata, "test")

            tar.getmember.assert_called_once_with("database.dump")
            usage.assert_called_once_with(Path("/spool/job"))
            docker.assert_not_called()

    def test_legacy_restore_needs_an_expanded_size_estimate(self):
        tar = Mock()
        tar.name = "/spool/job/restored.tar"
        tar.getmember.return_value.size = 1024
        metadata = {"database_image": "postgres:17-alpine"}
        with (
            patch.object(archive.shutil, "disk_usage") as usage,
            patch.object(archive.subprocess, "run", side_effect=AssertionError("Docker started")) as docker,
        ):
            usage.return_value.free = 9 * 1024**3
            with self.assertRaisesRegex(ValueError, "legacy-database-bytes"):
                archive.restore_database(tar, metadata, "test")
            with self.assertRaisesRegex(RuntimeError, "Loki"):
                archive.restore_database(tar, metadata, "test", legacy_database_bytes=1024**3)

            docker.assert_not_called()

    def test_capacity_includes_loki_reserve_for_capture(self):
        gib = 1024**3
        with patch.object(archive.shutil, "disk_usage") as usage:
            usage.return_value.free = 14 * gib
            archive.require_capacity(".", 5 * gib, 32 * 1024**2)
            usage.return_value.free = 13 * gib
            with self.assertRaisesRegex(RuntimeError, "Loki"):
                archive.require_capacity(".", 5 * gib, 32 * 1024**2)

    def test_restore_drill_checks_size_before_decrypting(self):
        client = Mock()
        body = Mock()
        client.get_object.return_value = {"Body": body, "ContentLength": 5 * 1024**3}
        key = f"backups/1.2.3/{'a' * 32}-{'b' * 64}.tar.age"
        with patch.object(archive.shutil, "disk_usage") as usage:
            usage.return_value.free = 13 * 1024**3
            with self.assertRaisesRegex(RuntimeError, "Loki"):
                backup.verify(client, "bucket", key, Path("."))

        body.read.assert_not_called()
        body.close.assert_called_once()

    def test_failed_restore_preserves_last_verified_receipt(self):
        with (
            tempfile.TemporaryDirectory() as directory,
            contextlib.ExitStack() as patches,
        ):
            root = Path(directory)
            prior = {"key": "previously verified object"}
            previous = root / "last-verified.json"
            previous.write_text(json.dumps(prior))
            for filename in ("recipients", "identity"):
                (root / filename).touch()
            work = root / "capture"
            work.mkdir()
            source = work / "contents"
            source.mkdir()
            patches.enter_context(patch.object(backup, "SPOOL", root))
            patches.enter_context(patch.object(backup, "CONFIG", root))
            patches.enter_context(
                patch.object(backup.shutil, "which", return_value="/bin/age")
            )
            patches.enter_context(patch.object(backup, "snapshot", return_value=source))
            upload = patches.enter_context(patch.object(backup, "upload", return_value="key"))
            patches.enter_context(
                patch.object(backup, "verify", side_effect=ValueError("restore failed"))
            )
            client = Mock()
            request = {
                "version": "1.2.3",
                "revision": "a" * 40,
                "image": "ghcr.io/papyrusreader/server@sha256:" + "b" * 64,
            }
            with self.assertRaisesRegex(ValueError, "restore failed"):
                backup.backup(client, "bucket", work, request)
            upload.assert_called_once()
            self.assertFalse(source.exists())
            self.assertEqual(json.loads(previous.read_text()), prior)

    def test_unrelated_object_key_rejected_before_download(self):
        client = Mock()
        with self.assertRaisesRegex(ValueError, "object key"):
            backup.verify(client, "bucket", "backups/latest.tar.age", None)
        client.get_object.assert_not_called()
