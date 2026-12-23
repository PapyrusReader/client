"""Regression cases for dependencies that simple import searches miss."""

import unittest

from tools.architecture import graph


class ArchitectureTest(unittest.TestCase):
    def test_relative_service_imports_and_indirect_cycles(self):
        api = "server/papyrus/api/deps.py"
        service = "server/papyrus/services/history.py"
        model = "server/papyrus/models/history.py"
        modules = {"papyrus.api.deps": api}
        imports = set(graph.python_edges(service, "from ..api import deps", modules))
        edges = {service: imports, api: {model}, model: {service}}

        self.assertEqual(
            set(graph.violations(edges, edges)),
            {
                f"http-boundary {service} -> {api}",
                f"model-independence {model} -> {service}",
                f"cycle {service} -> {api}",
                f"cycle {api} -> {model}",
                f"cycle {model} -> {service}",
            },
        )

    def test_flutter_is_allowed_in_web_transport_but_not_in_processor_dependencies(self):
        helper = "reader/lib/src/engine/formats/helper.dart"
        graph_edges = {graph.PROCESSOR: {helper}, helper: set()}
        edges = {
            **graph_edges,
            helper: {"dart:ui"},
            "reader/lib/src/engine/epub/worker/epub_worker_web.dart": {"package:flutter/services.dart"},
        }

        self.assertEqual(
            list(graph.violations(graph_edges, edges)),
            [f"pure-epub-processing {helper} -> dart:ui"],
        )

    def test_reader_fixtures_are_only_available_to_tests(self):
        target = "reader/lib/testing.dart"
        for source in ("app/lib/main.dart", "reader/lib/papyrus_reader.dart"):
            self.assertEqual(list(graph.boundary_violations(source, {target})), [f"reader-test-only {source} -> {target}"])

        self.assertEqual(list(graph.boundary_violations("app/test/reader_test.dart", {target})), [])

    def test_relative_package_and_encoded_imports_reach_the_same_boundary(self):
        for uri in (
            "package:papyrus_reader/src/private.dart",
            "../../reader/lib/src/private.dart",
            "package:papyrus_reader/%73rc/private.dart",
        ):
            with self.subTest(uri=uri):
                self.assertEqual(graph.dart_target("app/lib/main.dart", uri), "reader/lib/src/private.dart")
