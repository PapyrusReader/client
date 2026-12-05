"""Select CI jobs from a NUL-delimited list of changed paths."""
import argparse
import json
import sys
from fnmatch import fnmatchcase


FLUTTER = {"app", "reader", "linux", "windows", "android", "journeys"}
CONTRACT = {"app", "server", "contract", "journeys"}
LANES = FLUTTER | CONTRACT | {"docs", "observability", "layout", "tooling", "dev_pages"}
COMPONENT_INSTRUCTIONS = {
    "app/AGENTS.md", "reader/AGENTS.md", "server/AGENTS.md", "observability/AGENTS.md",
}
RULES = [
    (("app/**",), {"app", "journeys"}),
    (("reader/**",), {"reader", "app", "linux", "windows", "journeys"}),
    (("server/**",), {"server"}),
    (("docs/**",), {"docs"}),
    (("observability/**",), {"observability", "layout"}),
    ((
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
    ), CONTRACT),
    (("server/deploy/**", "server/powersync/**", "server/docker-compose.yml", "server/tools/**",
      "server/pyproject.toml", "tools/check_deployments.py"), {"layout"}),
    (("app/linux/**", "packaging/linux/**", "tools/client/*linux*", "tools/client/*appimage*",
      "tools/client/setup_packaging_apparmor.sh", "docs/INSTALL.md"), {"linux"}),
    (("app/windows/**", "packaging/windows/**", "tools/client/*.ps1", "docs/INSTALL.md",
      "docs/WINDOWS_TESTING.md"), {"windows"}),
    (("app/lib/reader/**", "app/integration_test/*desktop*", "app/test/fixtures/update_installer.dart",
      "app/lib/updates/**", "app/pubspec.*", "tools/client/*packaged*", "tools/client/run_packaged_smoke.py"),
     {"windows", "linux"}),
    (("app/android/**", "app/lib/updates/**", "app/pubspec.*", "tools/client/*android*"), {"android"}),
    ((".vscode/tasks.json", "tools/client/**", "tools/release/**", "tools/backup/**", "tools/tests/**", "app/pubspec.yaml",
      "server/pyproject.toml", "server/uv.lock", "docs/_static/openapi.json"), {"tooling"}),
    (("tools/client/*journey*", "tools/client/*resilience*", "tools/client/test_browser_history.py",
      ".github/scripts/select_journeys.sh", ".github/scripts/test_journey_selection.py"), {"journeys"}),
    (("tools/client/generate_icons.py", "tools/client/test_public_covers.py", "public/**", "codecov.yml"), {"app"}),
    ((".github/scripts/select_journeys.sh", ".github/scripts/test_journey_selection.py"), {"tooling"}),
    ((".fvmrc", ".github/actions/setup-flutter/**"), FLUTTER),
    ((".github/workflows/client-ci.yml", ".github/scripts/*test_report*", ".github/scripts/*test_timing*"), {"app"}),
    ((".github/workflows/reader-ci.yml",), {"reader"}),
    ((".github/workflows/server-ci.yml",), {"server"}),
    ((".github/workflows/docs-*.yml",), {"docs"}),
    ((".github/workflows/linux-packaging.yml",), {"linux"}),
    ((".github/workflows/windows-packaging.yml",), {"windows"}),
    ((".github/workflows/release-checks.yml",), {"android"}),
    ((".github/workflows/observability-ci.yml",), {"observability", "layout"}),
    ((".github/workflows/resilience.yml",), {"journeys", "contract"}),
    ((".github/workflows/release.yml", ".github/workflows/prepare-release.yml", ".github/workflows/delivery.yml"),
     {"tooling", "layout", "android", "linux", "windows"}),
    (("*.md", ".agents/**", ".codex/**", ".github/ISSUE_TEMPLATE/**",
      ".github/FUNDING.yml", ".gitattributes", "LICENSE"), set()),
]


def select(paths):
    selected = set()
    for path in paths:
        if path in COMPONENT_INSTRUCTIONS:
            continue
        if path == "server/README.md":
            # uv builds the server package (including its README) in the contract job.
            selected.add("contract")
            continue
        if path.startswith("server/frontend/dev-pages/"):
            selected.add("dev_pages")
            if path.startswith("server/frontend/dev-pages/templates/"):
                selected.add("server")
            continue
        matched = False
        for patterns, lanes in RULES:
            if any(fnmatchcase(path, pattern) for pattern in patterns):
                selected.update(lanes)
                matched = True
        if not matched:
            return sorted(LANES)
    return sorted(selected)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--all", action="store_true")
    args = parser.parse_args()
    paths = sys.stdin.buffer.read().decode("utf-8", "surrogateescape").split("\0")
    print(json.dumps(sorted(LANES) if args.all else select(filter(None, paths))))
