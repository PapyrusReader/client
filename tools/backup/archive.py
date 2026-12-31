"""Capture a consistent Papyrus release backup and rehearse its PostgreSQL restore."""

import json
import re
import secrets
import shutil
import subprocess
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path

API = "papyrus-production-api-1"
DB = "papyrus-production-database-1"
COUNTS = """SELECT json_build_object('users',(SELECT count(*) FROM users),
'books',(SELECT count(*) FROM books),'media_assets',(SELECT count(*) FROM media_assets),
'migration',(SELECT version_num FROM alembic_version))"""
DEPLOY = Path("/srv/apps/papyrus/deploy")
LOKI_RESERVE = 8 * 1024**3
RESTORE_MARGIN = 512 * 1024**2


def require_capacity(job, payload_bytes, db_bytes=0):
    # Leave room for the isolated restore, archive overhead and concurrent writes.
    required = LOKI_RESERVE + payload_bytes + 3 * db_bytes + RESTORE_MARGIN
    if shutil.disk_usage(job).free < required:
        raise RuntimeError("Backup would encroach on the Loki disk reserve")


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def database(command, *args, **kwargs):
    return run(
        "docker",
        "exec",
        DB,
        "sh",
        "-ec",
        f'exec {command} -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$@"',
        "sh",
        *args,
        **kwargs,
    )


def database_size():
    return int(
        database(
            "psql",
            "-Atc",
            "SELECT pg_database_size(current_database())",
            capture_output=True,
        ).stdout
    )


def snapshot(job, request):
    info = json.loads(run("docker", "inspect", API, capture_output=True).stdout)[0]
    if not info["State"]["Running"]:
        raise RuntimeError("Production API must be running before the backup")
    media = next(
        m["Source"]
        for m in info["Mounts"]
        if m["Destination"] == "/var/lib/papyrus/media"
    )
    tree = job / "contents"
    (tree / "media").mkdir(parents=True)
    (tree / "deploy").mkdir()
    sync = ["rsync", "-a", "--delete", media + "/", str(tree / "media") + "/"]
    media_bytes = (
        int(run("du", "-sk", media, capture_output=True).stdout.split()[0]) * 1024
    )
    db_bytes = database_size()
    require_capacity(job, media_bytes, db_bytes)
    first = subprocess.run(sync, check=False).returncode
    if first not in (0, 24):
        raise RuntimeError(f"Media pre-copy failed ({first})")

    require_capacity(job, 0, db_bytes)
    try:
        run("docker", "stop", "--time", "30", API, stdout=subprocess.DEVNULL)
        run(sync[0], "--checksum", *sync[1:])
        with (tree / "database.dump").open("wb") as out:
            database("pg_dump", "-Fc", stdout=out)
        counts = json.loads(
            database("psql", "-Atc", COUNTS, capture_output=True).stdout
        )
        for name in ("production.env", "compose.yml", "Caddyfile"):
            shutil.copy2(DEPLOY / name, tree / "deploy" / name)
        shutil.copytree(DEPLOY / "secrets", tree / "deploy/secrets")
    finally:
        run("docker", "start", API, stdout=subprocess.DEVNULL)

    metadata = {
        "release": request,
        "source_image": info["Config"]["Image"],
        "counts": counts,
        "database_bytes": db_bytes,
        "database_image": json.loads(
            run("docker", "inspect", DB, capture_output=True).stdout
        )[0]["Config"]["Image"],
    }
    (tree / "metadata.json").write_text(json.dumps(metadata))
    return tree


@contextmanager
def archive_stream(tree):
    # Use the same immutable staging tree and member order for hashing and upload.
    command = [
        "tar", "-cf", "-", "-C", tree, "metadata.json", "database.dump", "deploy", "media",
    ]
    with subprocess.Popen(command, stdout=subprocess.PIPE) as tar:
        with tar.stdout as stream:
            yield stream
        if tar.wait():
            raise subprocess.CalledProcessError(tar.returncode, command)


def check_restore_capacity(archive, metadata, legacy_database_bytes):
    database_bytes = metadata.get("database_bytes", legacy_database_bytes)
    if type(database_bytes) is not int or database_bytes <= 0:
        raise ValueError("Missing or invalid database size. For older backups supply --legacy-database-bytes.")

    dump = archive.getmember("database.dump")
    if not dump.isfile() or dump.size <= 0:
        raise ValueError("Missing or invalid database dump")

    # Free space already reflects the downloaded tar. Budget the extra dump and the restore.
    require_capacity(Path(archive.name).parent, dump.size, database_bytes)


def restore_dump(archive, name):
    with tempfile.TemporaryFile(dir=Path(archive.name).parent) as dump:
        shutil.copyfileobj(archive.extractfile("database.dump"), dump)
        dump.seek(0)
        subprocess.run(
            [
                "docker",
                "exec",
                "-i",
                name,
                "pg_restore",
                "--exit-on-error",
                "--no-owner",
                "--no-privileges",
                "-U",
                "postgres",
                "-d",
                "postgres",
            ],
            stdin=dump,
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )


def restore_database(archive, metadata, job_id, *, legacy_database_bytes=None):
    image = metadata["database_image"]
    if not re.fullmatch(r"postgres:[0-9]+-alpine", image):
        raise ValueError("Unexpected PostgreSQL image")

    check_restore_capacity(archive, metadata, legacy_database_bytes)
    name = "papyrus-restore-" + job_id + "-" + secrets.token_hex(3)
    subprocess.run(
        [
            "docker",
            "run",
            "--rm",
            "--pull=never",
            "-d",
            "--network",
            "none",
            "--name",
            name,
            "-e",
            "POSTGRES_HOST_AUTH_METHOD=trust",
            image,
        ],
        stdout=subprocess.DEVNULL,
        check=True,
    )
    try:
        for _ in range(60):
            if (
                subprocess.run(
                    [
                        "docker",
                        "exec",
                        name,
                        "pg_isready",
                        "-h",
                        "127.0.0.1",
                        "-U",
                        "postgres",
                    ],
                    capture_output=True,
                    check=False,
                ).returncode
                == 0
            ):
                break
            time.sleep(1)
        else:
            raise TimeoutError(
                "Isolated PostgreSQL restore container did not become ready"
            )
        restore_dump(archive, name)
        counts = json.loads(
            subprocess.check_output(
                ["docker", "exec", name, "psql", "-U", "postgres", "-Atc", COUNTS]
            )
        )
        if counts != metadata["counts"]:
            raise ValueError(
                "Restored counts or migration revision differ from the backup"
            )
    finally:
        subprocess.run(
            ["docker", "rm", "-f", "-v", name], stdout=subprocess.DEVNULL, check=True
        )
