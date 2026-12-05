"""Configure the local server using the same dotenv parser as its settings."""

import argparse
import os
import subprocess
from pathlib import Path

from dotenv import load_dotenv


def bootstrap(setup_only: bool) -> None:
    defaults = [Path(".local/powersync/private.pem"), Path(".local/powersync/public.pem")]
    private_key = os.environ.get("POWERSYNC_JWT_PRIVATE_KEY_FILE")
    public_key = os.environ.get("POWERSYNC_JWT_PUBLIC_KEY_FILE")
    keys = [Path(private_key or defaults[0]), Path(public_key or defaults[1])]

    if not all(path.is_file() for path in keys):
        if keys != defaults:
            raise SystemExit(f"Create the configured PowerSync keys before setup: {keys[0]}, {keys[1]}")

        subprocess.run(["./scripts/generate_dev_powersync_keys.sh"], check=True)

    subprocess.run(["docker", "compose", "up", "-d", "--wait", "database", "powersync-storage", "mailpit"], check=True)
    subprocess.run(["alembic", "upgrade", "head"], check=True)
    subprocess.run(["./scripts/setup_local_powersync.sh"], check=True)

    if not setup_only:
        subprocess.run(["docker", "compose", "up", "-d", "--build", "--wait", "server", "powersync"], check=True)
        print(f"Papyrus API: http://localhost:{os.environ.get('PORT') or '8080'}")
        print(f"PowerSync: http://localhost:{os.environ.get('POWERSYNC_SERVICE_PORT') or '8081'}")
        print("Mailpit: http://localhost:8025")


def configure_powersync(database: str | None) -> None:
    for key in (
        "POSTGRES_USER",
        "POSTGRES_DB",
        "POSTGRES_PASSWORD",
        "POWERSYNC_SOURCE_ROLE",
        "POWERSYNC_SOURCE_PASSWORD",
    ):
        if not os.environ.get(key):
            raise SystemExit(f"{key} is required")

    os.environ["PGPASSWORD"] = os.environ["POSTGRES_PASSWORD"]
    args = [
        "docker",
        "compose",
        "exec",
        "-T",
        "-e",
        "PGPASSWORD",
        "-e",
        "POWERSYNC_SOURCE_ROLE",
        "-e",
        "POWERSYNC_SOURCE_PASSWORD",
        "database",
        "psql",
        "-X",
        "-v",
        "ON_ERROR_STOP=1",
        "-U",
        os.environ["POSTGRES_USER"],
        "-d",
        database or os.environ["POSTGRES_DB"],
    ]
    os.execvp(args[0], args)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("bootstrap").add_argument("--setup-only", action="store_true")
    commands.add_parser("powersync").add_argument("database", nargs="?")
    args = parser.parse_args()
    load_dotenv(".env", override=False)

    if args.command == "bootstrap":
        bootstrap(args.setup_only)
    else:
        configure_powersync(args.database)
