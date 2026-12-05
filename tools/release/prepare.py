"""Read or update the version entries consumed by Flutter, uv and the public API."""
import argparse
import json
import re
import subprocess
import tomllib
from pathlib import Path

from version import parse

APP = Path("app/pubspec.yaml")
SERVER = Path("server/pyproject.toml")
LOCK = Path("server/uv.lock")
SCHEMA = Path("docs/_static/openapi.json")


def check():
    version, build = parse(APP.read_text(), "client")
    project = tomllib.loads(SERVER.read_text())["project"]
    packages = tomllib.loads(LOCK.read_text())["package"]
    locked = [p["version"] for p in packages if p["name"] == project["name"]]
    if locked != [version] or project["version"] != version or json.loads(SCHEMA.read_text())["info"]["version"] != version:
        raise ValueError("Flutter, server, lock and OpenAPI versions must agree")
    return version, build


def next_release(bump, play_build):
    version, build = check()
    versions = [tuple(map(int, version.split(".")))]
    builds = [build, play_build]
    for tag in subprocess.check_output(["git", "tag", "--list", "v*+*"], text=True).splitlines():
        match = re.fullmatch(r"v(\d+\.\d+\.\d+)\+(\d+)", tag)
        if match:
            versions.append(tuple(map(int, match[1].split("."))))
            builds.append(int(match[2]))
    previous = max(versions)
    index = ("major", "minor", "patch").index(bump)
    parts = (*previous[:index], previous[index] + 1, *((0,) * (2 - index)))
    number = max(builds) + 1
    if number > 2100000000:
        raise ValueError("Android build exceeds the Play limit")
    return ".".join(map(str, parts)), number


def version_files(version, build, read):
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or not 0 < build <= 2100000000:
        raise ValueError("Invalid release number")
    changes = [
        (APP, r"(?m)^(version: )\d+\.\d+\.\d+\+\d+$", f"{version}+{build}"),
        (SERVER, r'(?m)(^\[project\]\n(?:[^\[]*?\n)?version = ")\d+\.\d+\.\d+(?=")', version),
        (LOCK, r'(?m)(^name = "papyrus-server"\nversion = ")\d+\.\d+\.\d+(?=")', version),
    ]
    files = {}

    for path, pattern, value in changes:
        content, count = re.subn(pattern, lambda match: match[1] + value, read(path))
        if count != 1:
            raise ValueError(f"Expected a single release version in {path}")
        files[path] = content

    schema = json.loads(read(SCHEMA))
    schema["info"]["version"] = version
    files[SCHEMA] = json.dumps(schema, indent=2, sort_keys=True) + "\n"
    return files


def write(version, build):
    for path, content in version_files(version, build, Path.read_text).items():
        path.write_text(content)

    check()


def verify_candidate(source):
    """The candidate must contain the reviewed development tree plus its release metadata."""
    version, build = check()

    def source_file(path):
        return subprocess.check_output(["git", "show", f"{source}:{path}"], text=True)

    expected = version_files(version, build, source_file)
    paths = subprocess.check_output(["git", "diff", "--no-renames", "--name-only", "-z", source, "HEAD"]).split(b"\0")
    allowed = {str(path).encode() for path in expected} | {b"docs/RELEASE_NOTES.md", b""}

    if set(paths) - allowed or any(path.read_text() != content for path, content in expected.items()):
        raise ValueError("Merge outstanding production changes into development before preparing the release")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("check")
    preview = commands.add_parser("next")
    preview.add_argument("bump", choices=["major", "minor", "patch"])
    preview.add_argument("--play-build", required=True, type=int)
    candidate = commands.add_parser("verify-candidate")
    candidate.add_argument("source")
    update = commands.add_parser("write")
    update.add_argument("version")
    update.add_argument("build", type=int)
    args = parser.parse_args()
    if args.command == "write":
        write(args.version, args.build)
    elif args.command == "verify-candidate":
        verify_candidate(args.source)
    elif args.command == "next":
        print("{}+{}".format(*next_release(args.bump, args.play_build)))
    else:
        check()
