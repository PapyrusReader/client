"""Static project dependencies and architecture fitness functions."""

import ast
import json
import os
import posixpath
import subprocess
import sys
from collections import defaultdict
from pathlib import Path
from urllib.parse import unquote

HERE = Path(__file__).resolve().parent
SOURCES = ("app/lib/", "reader/lib/", "server/papyrus/")
PROCESSOR = "reader/lib/src/engine/epub/worker/epub_processor.dart"


def imported_modules(source, node):
    if isinstance(node, ast.Import):
        return [alias.name for alias in node.names]

    if not isinstance(node, ast.ImportFrom):
        return []

    module = node.module or ""

    if node.level:
        package = source.split("/")[1 : -node.level]
        module = ".".join(package + ([module] if module else []))

    return [module, *(f"{module}.{alias.name}" for alias in node.names)]


def python_edges(source, text, modules):
    """Include nested and type-only imports. Resolve relative imports against the importing package."""
    for node in ast.walk(ast.parse(text, source)):
        for name in imported_modules(source, node):
            if name in modules and modules[name] != source:
                yield modules[name]


def ast_grep():
    binary = HERE / "node_modules/.bin" / ("ast-grep.cmd" if os.name == "nt" else "ast-grep")

    if not binary.exists():
        raise RuntimeError("Run npm ci --prefix tools/architecture to install the pinned ast-grep CLI.")

    return binary


def dart_edges():
    """Read imports, exports, conditional branches and the library side of part directives."""
    matches = subprocess.check_output(
        [ast_grep(), "scan", "--rule", HERE / "dart-edges.yml", "--json=stream", "app/lib", "app/test", "reader/lib"],
        text=True,
    )

    for line in matches.splitlines():
        match = json.loads(line)
        source = Path(match["file"]).as_posix()
        yield source, dart_target(source, ast.literal_eval(match["text"]))


def dart_target(source, uri):
    uri = unquote(uri)

    if uri.startswith("package:papyrus/"):
        uri = "app/lib/" + uri.removeprefix("package:papyrus/")
    elif uri.startswith("package:papyrus_reader/"):
        uri = "reader/lib/" + uri.removeprefix("package:papyrus_reader/")
    elif ":" not in uri:
        uri = posixpath.join(posixpath.dirname(source), uri)

    return posixpath.normpath(uri)


def source_files():
    paths = subprocess.check_output(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", *SOURCES], text=True
    ).split("\0")
    files = sorted(path for path in paths if path.endswith((".dart", ".py")) and Path(path).is_file())

    for directory in SOURCES:
        if not any(path.startswith(directory) for path in files):
            raise RuntimeError(f"No sources found in {directory}")

    return files


def python_modules(files):
    return {
        path.removeprefix("server/").removesuffix(".py").replace("/", ".").removesuffix(".__init__"): path
        for path in files
        if path.endswith(".py")
    }


def scan():
    files = source_files()
    modules = python_modules(files)
    edges = defaultdict(set)
    sizes = {}

    for path in files:
        text = Path(path).read_text(encoding="utf-8")
        sizes[path] = len(text.splitlines())

        if path.endswith(".py"):
            edges[path].update(python_edges(path, text, modules))

    for source, target in dart_edges():
        edges[source].add(target)

    if not edges.get(PROCESSOR):
        raise RuntimeError(f"Check the EPUB processor path and ast-grep rule. No dependencies found for {PROCESSOR}.")

    return sizes, edges


def reachable(graph, source):
    pending = [source]
    seen = set()

    while pending:
        path = pending.pop()

        if path not in seen:
            seen.add(path)
            pending.extend(graph.get(path, ()))

    return seen


BOUNDARIES = [
    ("reader-public-api", "app/", "reader/lib/src/"),
    ("reader-test-only", ("app/lib/", "reader/lib/"), "reader/lib/testing.dart"),
    ("reader-independence", "reader/", "app/"),
    ("storage-without-pages", ("app/lib/data/", "app/lib/models/", "app/lib/powersync/"), "app/lib/pages/"),
    ("http-boundary", ("server/papyrus/services/", "server/papyrus/models/"), "server/papyrus/api/"),
    ("model-independence", "server/papyrus/models/", "server/papyrus/services/"),
]


def forbidden_imports(rule, source, targets, forbidden):
    for target in targets:
        if target.startswith(forbidden):
            yield f"{rule} {source} -> {target}"


def boundary_violations(source, targets):
    for rule, origin, forbidden in BOUNDARIES:
        if source.startswith(origin):
            yield from forbidden_imports(rule, source, targets, forbidden)


def violations(graph, edges):
    for source, targets in edges.items():
        yield from boundary_violations(source, targets)

    for source in reachable(graph, PROCESSOR):
        yield from forbidden_imports("pure-epub-processing", source, edges.get(source, ()), ("package:flutter/", "dart:ui"))

    yield from cycle_edges(graph)


def cycle_edges(graph):
    """Check individual cycle edges so new shortcuts in existing cycles are visible."""
    for target in graph:
        descendants = reachable(graph, target)

        for source in descendants:
            if target in graph[source]:
                yield f"cycle {source} -> {target}"


def analyze():
    sizes, edges = scan()
    graph = {path: edges[path].intersection(sizes) for path in sizes}
    findings = set(violations(graph, edges))
    baseline = set((HERE / "baseline.txt").read_text().splitlines())
    print(
        f"{len(sizes)} files, {sum(map(len, graph.values()))} dependencies, {len(findings & baseline)} known findings"
    )

    for item in sorted(findings - baseline):
        print(f"New architecture violation: {item}")

    for item in sorted(baseline - findings):
        print(f"Remove resolved entry from tools/architecture/baseline.txt: {item}")

    return sizes, graph, findings, baseline


if __name__ == "__main__":
    try:
        _, _, current, expected = analyze()
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))

    sys.exit(int(current != expected))
