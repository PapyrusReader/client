#!/usr/bin/env python3
"""Deploy a published server revision on a configured production host."""

import argparse
import fcntl
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

RELEASE_FILES = (
    "deploy/Caddyfile",
    "deploy/bootstrap-powersync.sql",
    "deploy/compose.yml",
    "deploy/deploy.sh",
    "deploy/validate_config.py",
    "powersync/service.yaml",
    "powersync/sync-config.yaml",
)


class JobError(RuntimeError):
    pass


def request_fields(request: object) -> tuple[str, str, str]:
    if not isinstance(request, dict):
        raise JobError("Expected a release request object")

    version = request.get("version", "")
    revision = request.get("revision", "")
    image = request.get("image", "")

    if not isinstance(version, str) or not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise JobError("Expected a server release version")

    if not isinstance(revision, str) or not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise JobError("Expected a full server revision")

    if not isinstance(image, str) or not re.fullmatch(r"ghcr\.io/papyrusreader/server@sha256:[0-9a-f]{64}", image):
        raise JobError("Expected a published server image digest")

    return version, revision, image


def set_image(path: Path, version: str, image: str) -> None:
    content = path.read_text()
    updated, count = re.subn(r"(?m)^PAPYRUS_VERSION=.*$", f"PAPYRUS_VERSION={version}", content)

    if count != 1:
        raise JobError("production.env must contain one PAPYRUS_VERSION entry")

    updated, count = re.subn(r"(?m)^PAPYRUS_SERVER_IMAGE=.*$", f"PAPYRUS_SERVER_IMAGE={image}", updated)

    if count > 1:
        raise JobError("production.env has multiple PAPYRUS_SERVER_IMAGE entries")

    if count == 0:
        updated = updated.rstrip("\n") + f"\nPAPYRUS_SERVER_IMAGE={image}\n"

    replace_file(path, updated.encode())


def replace_file(path: Path, content: bytes) -> None:
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temporary:
        written = Path(temporary.name)

        try:
            temporary.write(content)
            temporary.flush()
            os.fsync(temporary.fileno())
            written.chmod(path.stat().st_mode & 0o777 if path.exists() else 0o600)
            written.replace(path)
        finally:
            written.unlink(missing_ok=True)


def check_release(checkout: Path, revision: str, version: str) -> None:
    production = "refs/papyrus/production-master"
    subprocess.run(
        [
            "git",
            "fetch",
            "--quiet",
            "--no-tags",
            "https://github.com/PapyrusReader/client.git",
            f"+refs/heads/master:{production}",
        ],
        cwd=checkout,
        check=True,
    )
    approved = subprocess.check_output(["git", "rev-parse", production], cwd=checkout, text=True).strip()

    if revision != approved:
        raise JobError("Production master no longer authorizes this revision")

    manifest = subprocess.check_output(["git", "show", f"{revision}:app/pubspec.yaml"], cwd=checkout, text=True)

    if not re.search(rf"(?m)^version: {re.escape(version)}\+[1-9][0-9]*$", manifest):
        raise JobError("Version differs from the approved release")


def verify_running(container: str, image: str, revision: str, version: str) -> None:
    """Check the running image and migrated database before allowing publication."""
    state = json.loads(subprocess.check_output(["docker", "inspect", container], text=True))[0]
    labels = state["Config"]["Labels"]
    health = state["State"].get("Health", {}).get("Status")
    digests = json.loads(
        subprocess.check_output(
            ["docker", "image", "inspect", "--format", "{{json .RepoDigests}}", state["Image"]],
            text=True,
        )
    )

    if (
        not state["State"].get("Running")
        or health != "healthy"
        or image not in digests
        or labels.get("org.opencontainers.image.revision") != revision
    ):
        raise JobError("Running server health, revision or image digest differs from release")

    probe = """
import asyncio, json
from importlib.metadata import version
from alembic.config import Config
from alembic.script import ScriptDirectory
from sqlalchemy import text
from sqlalchemy.ext.asyncio import create_async_engine
from papyrus.config import get_settings

async def main():
    engine = create_async_engine(get_settings().database_url)
    try:
        async with engine.connect() as connection:
            heads = await connection.scalars(text("SELECT version_num FROM alembic_version"))
            expected = ScriptDirectory.from_config(Config("alembic.ini")).get_heads()
            print(json.dumps([version("papyrus-server"), sorted(heads), sorted(expected)]))
    finally:
        await engine.dispose()

asyncio.run(main())
"""
    package, database, expected = json.loads(
        subprocess.check_output(
            ["docker", "exec", container, "python", "-c", probe],
            text=True,
        )
    )

    if package != version or not expected or database != expected:
        raise JobError("Running server package or database migration heads differ from release")


def require_clean_checkout(checkout: Path) -> None:
    dirty = subprocess.check_output(
        ["git", "status", "--porcelain", "--untracked-files=no"],
        cwd=checkout,
        text=True,
    )

    if dirty:
        raise JobError("Server checkout has tracked changes")


def running_revision(container: str) -> str:
    revision = subprocess.check_output(
        ["docker", "inspect", "--format", '{{index .Config.Labels "org.opencontainers.image.revision"}}', container],
        text=True,
    ).strip()
    if not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise JobError("Could not identify the running server revision")

    return revision


def verify_copied_files(checkout: Path, deployment: Path, running: str, *, staged: str | None = None) -> None:
    """On a resumed deployment, each file can be either the old or the approved replacement."""
    has_prefix = (
        subprocess.run(
            ["git", "cat-file", "-e", f"{running}:server/deploy/compose.yml"],
            cwd=checkout,
            capture_output=True,
        ).returncode
        == 0
    )
    prefix = "server/" if has_prefix else ""

    for filename in RELEASE_FILES:
        deployed = deployment / filename
        published = subprocess.check_output(["git", "show", f"{running}:{prefix}{filename}"], cwd=checkout)

        if deployed.is_file() and not deployed.is_symlink():
            content = deployed.read_bytes()

            if content == published:
                continue

            if staged and content == subprocess.check_output(
                ["git", "show", f"{staged}:server/{filename}"], cwd=checkout
            ):
                continue

        raise JobError(f"Production file differs from the running release: {filename}")


def deploy(
    checkout: Path,
    backup_check: Path,
    request: object,
    *,
    deployment: Path | None = None,
    container: str = "papyrus-production-api-1",
) -> None:
    version, revision, image = request_fields(request)
    directory = (deployment or checkout) / "deploy"
    settings = directory / "production.env"

    if not settings.is_file() or settings.is_symlink():
        raise JobError("Expected a regular production.env in the server checkout")

    if not backup_check.is_file() or not os.access(backup_check, os.X_OK):
        raise JobError("The backup and restore check executable is unavailable")

    with (directory / ".release-job.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise JobError("Another server deployment job is running") from error

        require_clean_checkout(checkout)
        check_release(checkout, revision, version)

        receipt = directory / ".release-job-state.json"
        identity = {"version": version, "revision": revision, "image": image}
        running = running_revision(container)
        previous = running

        if receipt.exists():
            state = json.loads(receipt.read_text())

            if state.get("release") != identity:
                raise JobError("An interrupted deployment must be recovered before starting a different release")

            previous = state["previous"]

            if running not in {previous, revision}:
                raise JobError("Running revision changed during deployment recovery")

        if deployment is not None:
            verify_copied_files(checkout, deployment, previous, staged=revision if receipt.exists() else None)

        if running == revision and not receipt.exists():
            verify_running(container, image, revision, version)
            return

        subprocess.run(["docker", "pull", image], check=True, cwd=directory)
        labels = subprocess.check_output(
            ["docker", "image", "inspect", "--format", "{{json .Config.Labels}}", image],
            cwd=directory,
            text=True,
        )
        metadata = json.loads(labels) or {}

        if (
            metadata.get("org.opencontainers.image.revision") != revision
            or metadata.get("org.opencontainers.image.version") != version
        ):
            raise JobError("Pulled server image does not identify the requested release")

        if not receipt.exists():
            subprocess.run(
                [str(backup_check)],
                cwd=directory,
                input=json.dumps(request),
                text=True,
                check=True,
                pass_fds=(lock.fileno(),),
            )
            replace_file(receipt, json.dumps({"release": identity, "previous": previous}).encode())

        require_clean_checkout(checkout)
        check_release(checkout, revision, version)

        if deployment is not None:
            verify_copied_files(checkout, deployment, previous, staged=revision)

        subprocess.run(
            ["git", "checkout", "--quiet", "--no-overwrite-ignore", "--detach", revision], cwd=checkout, check=True
        )
        environment = {**os.environ, "PAPYRUS_VERSION": version, "PAPYRUS_SERVER_IMAGE": image}
        configuration = subprocess.check_output(
            [
                "docker",
                "compose",
                "--env-file",
                "production.env",
                "-f",
                str(checkout / "deploy/compose.yml"),
                "--project-directory",
                str(directory),
                "--profile",
                "maintenance",
                "config",
                "--format",
                "json",
            ],
            cwd=directory,
            env=environment,
            text=True,
        )
        services = json.loads(configuration)["services"]

        if any(services[name]["image"] != image for name in ("api", "migrate")):
            raise JobError("Released Compose configuration must pin API and migrations to the published digest")

        if deployment is not None:
            sources = {filename: (checkout / filename).read_bytes() for filename in RELEASE_FILES}

            for filename, content in sources.items():
                replace_file(deployment / filename, content)

        set_image(settings, version, image)
        subprocess.run(["sh", "deploy.sh"], cwd=directory, env=environment, check=True, pass_fds=(lock.fileno(),))
        verify_running(container, image, revision, version)
        receipt.unlink()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkout", type=Path, required=True)
    parser.add_argument("--backup-check", type=Path, required=True)
    parser.add_argument("--deployment-root", type=Path, help="Production directory populated from release files")
    parser.add_argument("--container", default="papyrus-production-api-1")
    options = parser.parse_args()

    try:
        deployment = options.deployment_root.resolve() if options.deployment_root else None
        deploy(
            options.checkout.resolve(),
            options.backup_check.resolve(),
            json.load(sys.stdin),
            deployment=deployment,
            container=options.container,
        )
    except (JobError, OSError, subprocess.CalledProcessError, ValueError, KeyError) as error:
        print(f"Server release job: {error}", file=sys.stderr)
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
