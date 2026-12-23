import unittest

from affected import CONTRACT, FLUTTER, LANES, reader_tests_only, review_notes, select


class AffectedTests(unittest.TestCase):
    def test_selects_affected_consumers(self):
        for path, jobs in [
            ("app/lib/widgets/buttons/action.dart", {"app"}),
            ("app/test/goals/fixtures/projections.json", {"app", "server"}),
            ("server/papyrus/services/email.py", {"server"}),
            ("reader/lib/engine.dart", {"reader", "app", "linux", "windows"}),
            ("reader/test/reader_test.dart", {"reader"}),
            ("tools/papyrus", {"tooling", "server"}),
            ("tools/architecture/baseline.txt", {"tooling"}),
            (".github/workflows/resilience.yml", {"tooling"}),
            (".github/workflows/prepare-release.yml", {"tooling"}),
            (".github/workflows/delivery.yml", {"tooling"}),
            (".github/workflows/release.yml", {"tooling", "layout", "android", "linux", "windows"}),
            ("app/test/fixtures/update_installer.dart", {"app", "windows"}),
            ("tools/client/tests/test_android_apk.py", {"tooling"}),
            ("tools/client/tests/test_appimage.py", {"tooling"}),
            ("tools/client/check_android_distribution.py", {"tooling", "android"}),
            ("tools/client/run_packaged_smoke.py", {"tooling", "linux", "windows"}),
            ("docs/manual/reader.rst", {"docs"}),
            ("server/papyrus/services/library_sync.py", CONTRACT),
            ("app/lib/acquisition/acquisition_api_client.dart", CONTRACT),
            ("docs/_static/openapi.json", CONTRACT | {"docs", "tooling"}),
            ("server/deploy/deploy.sh", {"server", "layout"}),
            ("observability/edge/Caddyfile", {"observability", "layout"}),
            (".fvmrc", FLUTTER),
            (".github/scripts/affected.py", LANES),
            ("new-component/input.json", LANES),
            ("CONTRIBUTING.md", set()),
            ("reader/AGENTS.md", set()),
            ("reader/docs/VALIDATION.md", set()),
            ("server/README.md", {"server"}),
            (".vscode/tasks.json", set()),
            ("docs/INSTALL.md", {"docs", "windows"}),
            ("server/frontend/dev-pages/src/lib/api.ts", {"dev_pages"}),
            ("server/frontend/dev-pages/package-lock.json", {"dev_pages"}),
            ("server/frontend/dev-pages/templates/base.html", {"dev_pages", "server"}),
        ]:
            with self.subTest(path=path):
                self.assertEqual(select([path]), sorted(jobs))

    def test_reader_builds_stay_enabled_for_mixed_changes(self):
        tests = ["reader/test/book_test.dart", "reader/example/test/app_test.dart", "reader/tool/browser/smoke.mjs"]
        self.assertTrue(reader_tests_only(tests))
        self.assertFalse(reader_tests_only([*tests, "reader/lib/book.dart"]))
        self.assertFalse(reader_tests_only([*tests, "reader/example/pubspec.yaml"]))

    def test_sandbox_and_backend_changes_run_both_jobs(self):
        paths = ["server/frontend/dev-pages/package.json", "reader/AGENTS.md", "server/papyrus/config.py"]
        self.assertEqual(select(paths), ["dev_pages", "server"])

    def test_review_notes_combine_sensitive_areas_without_flagging_ordinary_docs(self):
        self.assertEqual(review_notes(["docs/manual/reader.rst"]), [])
        paths = ["server/alembic/versions/change.py", "app/lib/powersync/papyrus_schema.dart", "reader/lib/engine.dart"]
        self.assertEqual(len(review_notes(paths)), 3)

    def test_multiple_changes_include_removed_source_and_new_destination(self):
        paths = ["app/lib/widgets/original.dart", "docs/manual/new.rst"]
        self.assertEqual(select(paths), ["app", "docs"])
        self.assertEqual(select(reversed(paths)), select(paths))
