#!/usr/bin/env python3
"""Validate Compose routing, public ports and private database boundaries."""

import json
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def sample_environment(sample: Path) -> dict[str, str]:
    values = {}
    for line in sample.read_text().splitlines():
        if line.strip() and not line.startswith("#"):
            key, value = line.split("=", 1)
            values[key] = value

    for key in ("POSTGRES_PASSWORD", "POWERSYNC_SOURCE_PASSWORD", "POWERSYNC_STORAGE_PASSWORD", "SECRET_KEY"):
        if key in values:
            values[key] = "a" * 64
    if "ACME_EMAIL" in values:
        values["ACME_EMAIL"] = "deployment@example.org"
    if "FORWARDED_ALLOW_IPS" in values:
        values["FORWARDED_ALLOW_IPS"] = "172.20.0.2"
    return values


def compose(source: Path, sample: Path) -> dict:
    with tempfile.TemporaryDirectory() as directory:
        target = Path(directory)
        shutil.copyfile(source, target / "compose.yml")
        values = sample_environment(sample)
        environment = target / "production.env"
        environment.write_text("".join(f"{key}={value}\n" for key, value in values.items()))
        output = subprocess.check_output([
            "docker", "compose", "--env-file", str(environment), "-f",
            str(target / "compose.yml"), "config", "--format", "json",
        ], text=True)
        return json.loads(output)


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def main() -> None:
    edge = compose(ROOT / "observability/edge/compose.yml", ROOT / "observability/edge/edge.env.example")
    app = compose(ROOT / "server/deploy/compose.yml", ROOT / "server/deploy/production.env.example")
    monitoring = compose(ROOT / "observability/monitoring/compose.yml", ROOT / "observability/monitoring/monitoring.env.example")

    require(
        {edge["name"], app["name"], monitoring["name"]} == {"papyrus-edge", "papyrus-production", "papyrus-observability"},
        "Each deployment must have its own Compose project",
    )

    for project in (edge, app):
        network = project["networks"]["edge"]
        require(network["external"] and network["name"] == "papyrus-edge", "Unexpected edge network")

    validate_proxy(edge["services"])

    for project in (app, monitoring):
        for name, service in project["services"].items():
            if project is app and name == "database":
                continue

            require(not service.get("ports"), f"{name} must not publish ports")

    validate_app(app["services"])
    validate_monitoring(monitoring)
    print("Three independent Compose projects validated. Only the edge publishes public ports.")


def validate_proxy(services: dict) -> None:
    require(set(services) == {"proxy"}, "Only the proxy belongs in the edge project")
    proxy = services["proxy"]
    ports = {int(port["published"]) for port in proxy["ports"]}
    require(ports == {80, 443}, "The edge proxy must publish only HTTP and HTTPS")

    require(
        {volume["target"] for volume in proxy["volumes"]} == {"/etc/caddy/Caddyfile", "/data", "/config"},
        "The edge proxy must not mount app or website content",
    )


def validate_tls_volume(services: dict, volume: str, reader: str) -> None:
    mounts = [
        (name, mount.get("read_only", False))
        for name, service in services.items()
        for mount in service.get("volumes", [])
        if mount.get("source") == volume
    ]
    require(
        sorted(mounts) == sorted([("database-tls", False), (reader, True)]),
        f"Only the issuer and {reader} may mount {volume}",
    )


def validate_database_tls(services: dict) -> None:
    issuer = services["database-tls"]
    require(issuer["image"] == services["api"]["image"], "Issue certificates with the released server image")
    require(issuer.get("network_mode") == "none", "Keep certificate issuance offline")
    require("/tmp" in issuer.get("tmpfs", []), "Keep the signing key on tmpfs")
    validate_tls_volume(services, "database-tls", "database")
    validate_tls_volume(services, "storage-tls", "powersync-storage")
    validate_tls_volume(services, "database-ca", "powersync")


def validate_app(services: dict) -> None:
    validate_database_tls(services)
    ports = services["database"].get("ports", [])
    require(len(ports) == 1, "Publish exactly one PostgreSQL port for SSH tunnels")
    port = ports[0]

    require(
        port.get("host_ip") == "127.0.0.1"
        and port["published"] == "5432"
        and port["target"] == 5432
        and port["protocol"] == "tcp",
        "PostgreSQL must bind only to 127.0.0.1:5432 over TCP",
    )

    for database in ("database", "powersync-storage"):
        require(set(services[database]["networks"]) == {"default"}, f"{database} must stay on the private network")

    for name, alias in (("api", "papyrus-api"), ("powersync", "papyrus-sync"), ("web", "papyrus-app")):
        require(alias in services[name]["networks"]["edge"]["aliases"], f"{name} must use the edge alias {alias}")

    require(
        any(volume["target"] == "/srv/web" and volume["read_only"] for volume in services["web"]["volumes"]),
        "Mount the web parent directory read-only so atomic symlink replacements are visible",
    )


def validate_monitoring(monitoring: dict) -> None:
    services = monitoring["services"]
    require(set(services) == {"grafana", "prometheus", "loki", "alloy"}, "Unexpected monitoring services")

    for service in ("prometheus", "loki"):
        require(set(services[service]["networks"]) == {"monitoring"}, f"{service} must stay on the monitoring network")

    require(
        monitoring["networks"]["application"]["name"] == "papyrus-production_default",
        "Monitoring must use the production application network",
    )


if __name__ == "__main__":
    main()
