#!/usr/bin/env python3
"""Upload an encrypted release snapshot to R2, then verify a fresh download before deployment."""

import argparse
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import uuid
from contextlib import closing
from pathlib import Path

from archive import archive_stream, require_capacity, restore_database, snapshot

CONFIG = Path("/etc/papyrus-release/r2")
SPOOL = Path("/var/lib/papyrus-release-r2")
OBJECT = re.compile(
    r"backups/([0-9]+\.[0-9]+\.[0-9]+)/([0-9a-f]{32})-([0-9a-f]{64})\.tar\.age"
)


def upload(client, bucket, tree, version):
    from boto3.s3.transfer import TransferConfig

    with archive_stream(tree) as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()

    key = f"backups/{version}/{uuid.uuid4().hex}-{digest}.tar.age"
    command = ["age", "-R", CONFIG / "recipients"]
    with archive_stream(tree) as stream, subprocess.Popen(
        command, stdin=stream, stdout=subprocess.PIPE,
    ) as age:
        with age.stdout as encrypted:
            client.upload_fileobj(encrypted, bucket, key, Config=TransferConfig(use_threads=False))
        if age.wait():
            raise subprocess.CalledProcessError(age.returncode, command)

    return key


def download(client, bucket, key, job):
    restored = job / "restored.tar"
    response = client.get_object(Bucket=bucket, Key=key)
    with closing(response["Body"]) as encrypted:
        require_capacity(job, response["ContentLength"])
        command = ["age", "-d", "-i", CONFIG / "identity", "-o", restored]
        with subprocess.Popen(command, stdin=subprocess.PIPE) as age:
            with age.stdin as stream:
                shutil.copyfileobj(encrypted, stream, length=1024**2)
            if age.wait():
                raise subprocess.CalledProcessError(age.returncode, command)

    return restored


def connect(settings):
    import boto3
    from botocore.config import Config

    account = settings["account_id"]
    if not re.fullmatch("[0-9a-f]{32}", account):
        raise ValueError("Expected a Cloudflare account ID")
    return boto3.client(
        "s3",
        endpoint_url=f"https://{account}.eu.r2.cloudflarestorage.com",
        region_name="auto",
        aws_access_key_id=settings["access_key_id"],
        aws_secret_access_key=settings["secret_access_key"],
        config=Config(
            request_checksum_calculation="when_required",
            response_checksum_validation="when_required",
        ),
    )


def validate_request(request):
    if not (
        re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", request["version"])
        and re.fullmatch(r"[0-9a-f]{40}", request["revision"])
        and re.fullmatch(
            r"ghcr\.io/papyrusreader/server@sha256:[0-9a-f]{64}", request["image"]
        )
    ):
        raise ValueError("Invalid release request")


def verify(client, bucket, key, job, expected=None, *, legacy_database_bytes=None):
    match = OBJECT.fullmatch(key)
    if not match:
        raise ValueError("Expected a Papyrus backup object key")
    version, job_id, digest = match.groups()
    restored = download(client, bucket, key, job)
    with restored.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
            raise ValueError(
                "Downloaded archive checksum differs from the captured snapshot"
            )
    with tarfile.open(restored, "r:") as archive:
        metadata = json.load(archive.extractfile("metadata.json"))
        request = metadata["release"]
        validate_request(request)
        if request["version"] != version or (
            expected is not None and request != expected
        ):
            raise ValueError("Downloaded archive has the wrong release request")
        if not archive.getmember("media").isdir():
            raise ValueError("Missing media directory")
        for filename in (
            "production.env",
            "Caddyfile",
            "compose.yml",
            "secrets/powersync-private.pem",
            "secrets/powersync-public.pem",
        ):
            member = archive.getmember("deploy/" + filename)
            if not member.isfile() or not member.size:
                raise ValueError(f"Missing deployment file {filename}")
        restore_database(archive, metadata, job_id, legacy_database_bytes=legacy_database_bytes)
    return {
        "bucket": bucket,
        "key": key,
        "sha256": digest,
        "bytes": restored.stat().st_size,
        "release": request,
    }


def backup(client, bucket, job, request):
    validate_request(request)
    if not shutil.which("age") or not all(
        (CONFIG / name).is_file() for name in ("recipients", "identity")
    ):
        raise RuntimeError(
            "Install age and configure the backup recipient and restore identity"
        )
    client.head_bucket(Bucket=bucket)
    tree = snapshot(job, request)
    key = upload(client, bucket, tree, request["version"])
    shutil.rmtree(tree)
    receipt = verify(client, bucket, key, job, request)
    with tempfile.NamedTemporaryFile("w", dir=job, delete=False) as output:
        json.dump(receipt, output)
        output.flush()
        os.fsync(output.fileno())
    os.replace(output.name, SPOOL / "last-verified.json")
    return receipt


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--verify",
        metavar="OBJECT_KEY",
        help="Repeat the restore drill for an existing backup",
    )
    parser.add_argument(
        "--legacy-database-bytes",
        type=int,
        help="Upper estimate of the original PostgreSQL database size for backups without a recorded size",
    )
    args = parser.parse_args()
    if args.legacy_database_bytes is not None:
        if not args.verify:
            parser.error("--legacy-database-bytes requires --verify")
        if args.legacy_database_bytes <= 0:
            parser.error("--legacy-database-bytes requires a positive byte count")

    return args


def main():
    args = parse_args()
    os.umask(0o077)
    settings = json.loads((CONFIG / "storage.json").read_text())
    client = connect(settings)
    SPOOL.mkdir(mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=SPOOL) as tmp:
        job = Path(tmp)
        if args.verify:
            receipt = verify(
                client, settings["bucket"], args.verify, job,
                legacy_database_bytes=args.legacy_database_bytes,
            )
        else:
            receipt = backup(client, settings["bucket"], job, json.load(sys.stdin))
    print(
        f"Verified PostgreSQL restore from {receipt['bucket']}/{receipt['key']}",
        flush=True,
    )


if __name__ == "__main__":

    def terminate(signum, frame):
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, terminate)
    main()
