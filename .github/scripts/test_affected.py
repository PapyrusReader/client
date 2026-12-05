import unittest

from affected import CONTRACT, FLUTTER, LANES, select


class AffectedTests(unittest.TestCase):
    def test_selects_affected_consumers(self):
        for path, jobs in [
            ("app/lib/widgets/buttons/action.dart", {"app", "journeys"}),
            ("server/papyrus/services/email.py", {"server"}),
            ("reader/lib/engine.dart", {"reader", "app", "linux", "windows", "journeys"}),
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
        ]:
            with self.subTest(path=path):
                self.assertEqual(select([path]), sorted(jobs))

    def test_multiple_changes_include_removed_source_and_new_destination(self):
        paths = ["app/lib/widgets/original.dart", "docs/manual/new.rst"]
        self.assertEqual(select(paths), ["app", "docs", "journeys"])
        self.assertEqual(select(reversed(paths)), select(paths))
