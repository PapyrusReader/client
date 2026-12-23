"""Public documentation export must be independent of local configuration."""

import json
import os
import subprocess
import sys
from pathlib import Path


def test_export_matches_public_snapshot_despite_local_settings() -> None:
    snapshot = Path(__file__).resolve().parents[2] / "docs/_static/openapi.json"
    environment = {
        **os.environ,
        "DEBUG": "true",
        "API_PREFIX": "/private-prefix",
        "PUBLIC_BASE_URL": "https://private-environment.example",
        "SECRET_KEY": "private-environment-secret",
    }

    subprocess.run([sys.executable, "scripts/export_openapi.py", str(snapshot), "--check"], env=environment, check=True)
    baseline = snapshot.read_text()
    assert "private-environment" not in baseline
    schema = json.loads(baseline)
    assert all(not path.startswith("/__dev") for path in schema["paths"])
    assert {"/v1/books", "/v1/auth/login", "/v1/opds/relay", "/v1/sync/powersync-upload"} <= schema["paths"].keys()
    registration = schema["paths"]["/v1/auth/register"]["post"]["responses"]["201"]
    assert registration["content"]["application/json"]["schema"]["$ref"].endswith("/PendingVerificationResponse")
    assert "access_token" not in schema["components"]["schemas"]["PendingVerificationResponse"]["properties"]
    assert schema["info"]["contact"]["url"] == "https://github.com/PapyrusReader/client"
