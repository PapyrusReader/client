# Observability

Self-hosted production monitoring for Papyrus, which includes Grafana dashboards and email alerts,
Prometheus metrics, Loki logs, and Alloy collection. This directory also contains the configuration for the
shared Caddy HTTPS proxy and WireGuard access.

## Dashboard

Activate your Papyrus WireGuard tunnel, then open
[monitor.papyrus-reader.com](https://monitor.papyrus-reader.com) and sign in.
The two dashboards show global app statistics and resource usage, including
service health. Grafana Explore provides access to retained warnings and errors. Public access, including the login page, is blocked.

## Runbooks

- [Monitoring](monitoring/README.md): installation, retention, capacity, privacy, and recovery
- [VPN](vpn/README.md): device setup, access revocation, and troubleshooting
- [HTTPS proxy](edge/README.md): routing, certificates, and deployment

## Development

Keep dashboards, alerts, and configuration in Git. Target `development` for changes
and promote to `master` before deploying. Application deployment files live in
[`server/deploy/`](../server/deploy/README.md).

From the monorepo root, validate the observability configuration and its generated files.

```sh
cd observability
python3 tools/check.py
python3 -m unittest discover -s tests
python3 tools/render.py && git diff --exit-code -- .
python3 tools/smoke.py
sh tools/vpn_smoke.sh
```
