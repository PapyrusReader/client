import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "deploy"))
from release_job import RELEASE_FILES, JobError, check_release, deploy  # noqa: E402


class ReleaseJobTests(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.checkout = root / "mono" / "server"
        self.checkout.mkdir(parents=True)
        subprocess.run(["git", "init", "--quiet", "-b", "master", self.checkout.parent], check=True)
        self.git("config", "user.name", "Release Test")
        self.git("config", "user.email", "test@example.test")
        self.git("config", "commit.gpgsign", "false")
        self.directory = self.checkout / "deploy"
        self.directory.mkdir()
        (self.directory / ".gitignore").write_text("production.env\njob.log\n.release-job.lock\n")
        self.settings = self.directory / "production.env"
        self.settings.write_text("PAPYRUS_VERSION=1.0.0\nOTHER=example\n")
        self.settings.chmod(0o600)

        for filename in RELEASE_FILES:
            path = self.checkout / filename
            path.parent.mkdir(exist_ok=True)
            path.write_text("previous configuration\n")

        (self.directory / "deploy.sh").write_text(
            'set -eu\nprintf "deploy %s %s\\n" "$PAPYRUS_VERSION" "$PAPYRUS_SERVER_IMAGE" >> job.log\n'
        )
        self.git("add", ".")
        self.git("commit", "--quiet", "-m", "Previous deployment")
        self.previous = self.git("rev-parse", "HEAD")
        self.production = root / "production"
        shutil.copytree(self.checkout, self.production, ignore=shutil.ignore_patterns(".git"))
        (self.directory / "release.txt").write_text("new configuration\n")
        (self.directory / "compose.yml").write_text("new configuration\n")
        app = self.checkout.parent / "app"
        app.mkdir()
        (app / "pubspec.yaml").write_text("version: 1.0.1+2\n")
        self.git("add", "../app")
        self.git("add", "deploy/release.txt", "deploy/compose.yml")
        self.git("commit", "--quiet", "-m", "New release")
        revision = self.git("rev-parse", "HEAD")
        remote = root / "server.git"
        self.git("clone", "--quiet", "--bare", str(self.checkout.parent), str(remote))
        self.git("remote", "add", "origin", str(remote))
        self.git("checkout", "--quiet", "--detach", self.previous)
        image = "ghcr.io/papyrusreader/server@sha256:" + "a" * 64
        self.request = {"version": "1.0.1", "revision": revision, "image": image}
        self.backup = root / "backup-check"
        self.backup.write_text(
            "#!/bin/sh\nset -eu\ngrep -qx PAPYRUS_VERSION=1.0.0 production.env\n"
            'test "$(git -C "$FIXTURE_CHECKOUT" rev-parse HEAD)" = "$FIXTURE_OLD_REVISION"\n'
            "printf 'backup\n' >> job.log\ncat >/dev/null\n"
        )
        self.backup.chmod(0o700)
        binary = root / "docker"
        binary.write_text(
            '#!/bin/sh\nset -eu\ncase "$1" in\n'
            'pull) test "$2" = "$FIXTURE_IMAGE" ;;\n'
            'inspect) printf "%s\\n" "$FIXTURE_OLD_REVISION" ;;\n'
            'image) printf \'{"org.opencontainers.image.revision":"%s",'
            '"org.opencontainers.image.version":"1.0.1"}\\n\' "$FIXTURE_NEW_REVISION" ;;\n'
            'compose) printf \'{"services":{"api":{"image":"%s"},"migrate":{"image":"%s"}}}\\n\' '
            '"$PAPYRUS_SERVER_IMAGE" "$PAPYRUS_SERVER_IMAGE" ;;\n'
            "*) exit 1 ;;\nesac\n"
        )
        binary.chmod(0o700)
        environment = patch.dict(
            os.environ,
            {
                "PATH": f"{root}{os.pathsep}{os.environ['PATH']}",
                "FIXTURE_OLD_REVISION": self.previous,
                "FIXTURE_NEW_REVISION": revision,
                "FIXTURE_IMAGE": image,
                "FIXTURE_CHECKOUT": str(self.checkout),
                "GIT_CONFIG_COUNT": "1",
                "GIT_CONFIG_KEY_0": f"url.{remote.as_uri()}.insteadOf",
                "GIT_CONFIG_VALUE_0": "https://github.com/PapyrusReader/client.git",
            },
        )
        environment.start()
        self.addCleanup(environment.stop)
        inspect = patch("release_job.verify_running")
        self.verify_running = inspect.start()
        self.addCleanup(inspect.stop)

    def git(self, *args: str) -> str:
        return subprocess.check_output(["git", *args], cwd=self.checkout, text=True).strip()

    def test_pins_both_services_and_checks_backup_before_deploy(self) -> None:
        deploy(self.checkout, self.backup, self.request)
        self.assertEqual(self.git("rev-parse", "HEAD"), self.request["revision"])
        self.assertEqual(
            self.settings.read_text(),
            f"PAPYRUS_VERSION=1.0.1\nOTHER=example\nPAPYRUS_SERVER_IMAGE={self.request['image']}\n",
        )
        self.assertEqual(self.settings.stat().st_mode & 0o777, 0o600)
        actions = (self.directory / "job.log").read_text().splitlines()
        self.assertEqual(actions, ["backup", f"deploy 1.0.1 {self.request['image']}"])

    def test_interrupted_deploy_reuses_verified_backup_and_finishes_staged_files(self) -> None:
        with patch("release_job.verify_running", side_effect=JobError("interrupted")), self.assertRaises(JobError):
            deploy(self.checkout, self.backup, self.request, deployment=self.production)

        deploy(self.checkout, self.backup, self.request, deployment=self.production)
        self.assertFalse((self.production / "deploy/.release-job-state.json").exists())
        self.assertEqual((self.production / "deploy/job.log").read_text().splitlines().count("backup"), 1)

    def test_backup_failure_leaves_source_and_settings_at_previous_deployment(self) -> None:
        self.backup.write_text("#!/bin/sh\nexit 1\n")

        with self.assertRaises(subprocess.CalledProcessError):
            deploy(self.checkout, self.backup, self.request)

        self.assertEqual(self.git("rev-parse", "HEAD"), self.previous)
        self.assertIn("PAPYRUS_VERSION=1.0.0", self.settings.read_text())
        self.assertFalse((self.directory / "job.log").exists())

    def test_wrong_revision_and_mutable_image_fail_before_backup(self) -> None:
        for overrides, message in (
            ({"revision": self.previous}, "no longer authorizes"),
            ({"image": "ghcr.io/papyrusreader/server:1.0.1"}, "image digest"),
        ):
            with self.subTest(overrides=overrides), self.assertRaisesRegex(JobError, message):
                deploy(self.checkout, self.backup, self.request | overrides)

        self.assertFalse((self.directory / "job.log").exists())

    def test_master_authorizes_only_its_revision_and_version(self) -> None:
        revision = self.request["revision"]
        check_release(self.checkout, revision, "1.0.1")

        with self.assertRaisesRegex(JobError, "approved release"):
            check_release(self.checkout, revision, "1.0.2")

        with self.assertRaisesRegex(JobError, "no longer authorizes"):
            check_release(self.checkout, self.previous, "1.0.1")

    def test_registry_image_must_label_the_requested_revision(self) -> None:
        with (
            patch.dict(os.environ, {"FIXTURE_NEW_REVISION": self.previous}),
            self.assertRaisesRegex(JobError, "does not identify"),
        ):
            deploy(self.checkout, self.backup, self.request)

        self.assertFalse((self.directory / "job.log").exists())

    def test_copied_deployment_updates_release_files_and_preserves_local_settings(self) -> None:
        local = self.production / "deploy/local-config"
        local.write_text("keep\n")
        deploy(self.checkout, self.backup, self.request, deployment=self.production)

        self.assertEqual((self.production / "deploy/compose.yml").read_text(), "new configuration\n")
        self.assertEqual(
            (self.production / "deploy/production.env").read_text(),
            f"PAPYRUS_VERSION=1.0.1\nOTHER=example\nPAPYRUS_SERVER_IMAGE={self.request['image']}\n",
        )
        self.assertEqual(local.read_text(), "keep\n")

    def test_copied_deployment_stops_when_live_files_have_drifted(self) -> None:
        changed = self.production / "deploy/Caddyfile"
        changed.write_text("host override\n")

        with self.assertRaisesRegex(JobError, "Production file differs from the running release: deploy/Caddyfile"):
            deploy(self.checkout, self.backup, self.request, deployment=self.production)

        self.assertEqual(changed.read_text(), "host override\n")
        self.assertFalse((self.production / "deploy/job.log").exists())
