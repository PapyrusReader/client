"""Build the offline Papyrus architecture explorer with optional reader timings."""

import json
import subprocess
from pathlib import Path

from .graph import HERE, SOURCES, analyze

OUTPUT = Path(".local")


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def measurements(path):
    """Keep only format, size and timings. Raw stress results can contain book text and paths."""
    if not path:
        return []

    results = json.loads(Path(path).read_text())

    if isinstance(results, dict):
        return [
            {key: item[key] for key in ("format", "bytes", "passed", "open", "navigation", "cancel", "rss")}
            for item in results["stress"]
        ]

    return [
        {
            "format": Path(item["file"]).suffix.lower(),
            "bytes": item["bytes"],
            "passed": item["functionalPass"],
            "open": item.get("openMs"),
            "navigation": item.get("navigation", {}).get("p99FrameGapMs"),
            "cancel": item.get("cancelMs"),
            "rss": item.get("peakBrowserRssMiB"),
        }
        for item in results
    ]


def main(options):
    sizes, graph, findings, baseline = analyze()
    stress = measurements(options.stress_results)
    snapshot = {
        "revision": git("rev-parse", "--short", "HEAD"),
        "branch": git("branch", "--show-current"),
        "modified": bool(git("status", "--porcelain", "--", *SOURCES, "app/test/")),
        "files": {path: {"lines": lines, "dependencies": sorted(graph[path])} for path, lines in sizes.items()},
        "new": sorted(findings - baseline),
        "existing": sorted(findings & baseline),
        "removed": sorted(baseline - findings),
        "stress": stress,
        "previous": measurements(options.compare_stress),
    }

    OUTPUT.mkdir(exist_ok=True)

    if options.stress_results:
        (OUTPUT / "reader-stress.json").write_text(json.dumps({"stress": stress}) + "\n", encoding="utf-8")

    template = (HERE / "explorer.html").read_text(encoding="utf-8")
    payload = json.dumps(snapshot, separators=(",", ":")).replace("<", "\\u003c")
    page = OUTPUT / "papyrus-architecture.html"
    page.write_text(template.replace("__SNAPSHOT__", payload), encoding="utf-8")
    print(page.resolve().as_uri())
    return 0
