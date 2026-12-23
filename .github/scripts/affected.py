"""Select CI jobs from a NUL-delimited list of changed paths."""
import argparse
import json
import os
import sys
from fnmatch import fnmatchcase


FLUTTER = {"app", "reader", "linux", "windows", "android", "sync"}
CONTRACT = {"app", "server", "sync"}
LANES = FLUTTER | CONTRACT | {"docs", "observability", "layout", "tooling", "dev_pages"}
CONTRACT_PATHS = (
    "app/lib/auth/**", "app/lib/powersync/**", "app/lib/media/**", "app/lib/acquisition/**",
    "app/lib/opds/opds_http_client.dart", "app/lib/services/*api_client.dart",
    "app/lib/services/book_download_service*.dart", "app/lib/services/metadata_service.dart",
    "app/lib/providers/auth_provider.dart", "app/lib/providers/sync_settings_provider.dart",
    "app/test/powersync/**", "app/integration_test/powersync*", "server/papyrus/main.py",
    "server/papyrus/api/**", "server/papyrus/schemas/**", "server/papyrus/models/**",
    "server/papyrus/services/auth/**", "server/papyrus/services/*sync*.py",
    "server/papyrus/services/*validation.py", "server/papyrus/services/media.py",
    "server/papyrus/services/account_deletion.py", "server/powersync/**", "server/alembic/**",
    "server/deploy/bootstrap-powersync.sql", "server/scripts/export_openapi.py",
    "docs/_static/openapi.json", "tools/client/run_sync_fault.sh",
)
RULES = [
    (("app/**",), {"app"}),
    (("app/test/goals/fixtures/projections.json",), {"server"}),
    (("reader/**",), {"reader"}),
    (("reader/lib/**", "reader/bin/**", "reader/assets/**", "reader/third_party/**",
      "reader/pubspec.yaml", "reader/tool/epub_worker.dart", "reader/LICENSE"), {"app", "linux", "windows"}),
    (("server/**",), {"server"}),
    (("docs/**",), {"docs"}),
    (("observability/**",), {"observability", "layout"}),
    (CONTRACT_PATHS, CONTRACT),
    (("server/deploy/**", "server/powersync/**", "server/docker-compose.yml", "server/tools/**",
      "server/pyproject.toml", "tools/check_deployments.py"), {"layout"}),
    (("app/linux/**", "packaging/linux/**", "tools/client/*linux*", "tools/client/*appimage*",
      "tools/client/setup_packaging_apparmor.sh", "tools/client/check_packaged_reader.sh"), {"linux"}),
    (("app/windows/**", "app/test/fixtures/update_installer.dart", "packaging/windows/**", "tools/client/*.ps1",
      "docs/INSTALL.md", "docs/WINDOWS_TESTING.md"), {"windows"}),
    (("app/lib/reader/**", "app/integration_test/*desktop*", "app/lib/updates/**", "app/pubspec.*",
      "tools/client/run_packaged_smoke.py"), {"windows", "linux"}),
    (("app/android/**", "app/lib/updates/**", "app/pubspec.*", "tools/client/check_android_distribution.py"), {"android"}),
    (("tools/papyrus",), {"server", "tooling"}),
    ((".github/scripts/test_affected.py", "tools/dart", "tools/flutter", "tools/dart-mcp",
      "tools/architecture/**", ".github/workflows/resilience.yml", ".github/workflows/prepare-release.yml",
      ".github/workflows/delivery.yml",
      "tools/client/**", "tools/release/**", "tools/backup/**", "tools/tests/**",
      "app/pubspec.yaml", "server/pyproject.toml", "server/uv.lock", "docs/_static/openapi.json"), {"tooling"}),
    ((".fvmrc", ".github/actions/setup-flutter/**"), FLUTTER),
    ((".github/workflows/client-ci.yml", "codecov.yml"), {"app"}),
    ((".github/workflows/reader-ci.yml",), {"reader"}),
    ((".github/workflows/server-ci.yml",), {"server"}),
    ((".github/workflows/docs-*.yml",), {"docs"}),
    ((".github/workflows/linux-packaging.yml",), {"linux"}),
    ((".github/workflows/windows-packaging.yml",), {"windows"}),
    ((".github/workflows/release-checks.yml",), {"android"}),
    ((".github/workflows/observability-ci.yml",), {"observability", "layout"}),
    ((".github/workflows/sync-ci.yml",), {"sync"}),
    ((".github/workflows/release.yml",), {"tooling", "layout", "android", "linux", "windows"}),
    ((".vscode/**", "public/**", "*.md", ".agents/**", ".codex/**",
      ".github/ISSUE_TEMPLATE/**", ".github/FUNDING.yml", ".gitattributes", "LICENSE"), set()),
]


REVIEW_AREAS = [
    (CONTRACT_PATHS, "Check profile isolation, offline retries and compatibility with released clients."),
    (("reader/lib/**", "app/lib/reader/**", "app/lib/pages/reader_page.dart"),
     "Verify saved positions, page turns and responsiveness on affected reader formats."),
    (("server/alembic/**", "server/deploy/**", "tools/release/**", ".github/workflows/**"),
     "Review migration safety, credentials, deployment scope and recovery as applicable."),
    (("tools/architecture/**",), "Review changes to the dependency rules and justify each new baseline entry."),
]


def review_notes(paths):
    """Request targeted human review without changing the existing merge policy."""
    return [
        note for patterns, note in REVIEW_AREAS
        if any(fnmatchcase(path, pattern) for path in paths for pattern in patterns)
    ]


def reader_tests_only(paths):
    tests = ("reader/test/", "reader/example/test/", "reader/tool/browser/")
    return bool(paths) and all(path.startswith(tests) for path in paths)


def documentation_only(path):
    directories = ("app/", "reader/docs/", "server/deploy/", "observability/")
    return path.endswith("/AGENTS.md") or (path.endswith(".md") and path.startswith(directories))


def jobs_for(path):
    if documentation_only(path):
        return set()
    if path.startswith("tools/client/tests/"):
        return {"tooling"}
    if path.startswith("server/frontend/dev-pages/templates/"):
        return {"dev_pages", "server"}
    if path.startswith("server/frontend/dev-pages/"):
        return {"dev_pages"}

    matches = [jobs for patterns, jobs in RULES if any(fnmatchcase(path, pattern) for pattern in patterns)]
    return set().union(*matches) if matches else LANES


def select(paths):
    return sorted(set().union(*(jobs_for(path) for path in paths)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--all", action="store_true")
    args = parser.parse_args()
    if args.all:
        print(json.dumps(sorted(LANES)))
    else:
        paths = sys.stdin.buffer.read().decode("utf-8", "surrogateescape").split("\0")
        changed = list(filter(None, paths))
        print(json.dumps(select(changed)))
        if reader_tests_only(changed) and os.environ.get("GITHUB_OUTPUT"):
            with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
                print("reader_tests_only=true", file=output)
        notes = review_notes(changed)
        if notes and os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
                print("### Areas for human review", file=summary)
                for note in notes:
                    print(f"- {note}", file=summary)
