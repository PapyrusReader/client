import subprocess
import unittest
from pathlib import Path


class JourneySelectionTest(unittest.TestCase):
    def test_pull_request_job_selection(self):
        toolbar = "app/lib/widgets/shared/app_page_bar.dart"
        upload = "app/lib/powersync/papyrus_powersync_connector.dart"
        reader = "app/lib/reader/reader_bookmark_button.dart"
        gestures = "app/patrol_test/reader_gestures_test.dart"
        cases = [
            (["reader/lib/engine.dart"], "full", False),
            ([gestures], "full", False),
            ([gestures, toolbar, upload], "full", True),
            ([reader, gestures], "full", False),
            ([toolbar], "navigation", True),
            (["reader/AGENTS.md", toolbar], "navigation", True),
            ([upload], "none", False),
            ([toolbar, upload], "navigation", True),
            ([toolbar, reader], "pr", True),
            ([reader, toolbar], "pr", True),
            (["app/lib/data/data_store.dart"], "pr", True),
            (["app/pubspec.lock"], "pr", True),
            (["app/lib/pages/notes_page.dart"], "pr", False),
            (["tools/client/test_browser_history.py"], "none", True),
            (["app/test/pages/book_edit_page_layout_test.dart"], "none", False),
        ]
        for paths, android, history in cases:
            with self.subTest(paths=paths):
                output = subprocess.check_output(
                    ["bash", Path(__file__).with_name("select_journeys.sh")],
                    input="\0".join(paths) + "\0",
                    text=True,
                )
                self.assertEqual(
                    dict(line.split("=") for line in output.splitlines()),
                    {"android": android, "history": str(history).lower()},
                )
