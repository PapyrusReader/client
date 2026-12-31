# Monitoring operations

Run local checks from `observability/`. On the host, run monitoring commands from
`/srv/apps/papyrus-observability`, which contains the contents of that directory. The independent Compose project is
`papyrus-observability`, with persistent named volumes. The shared proxy remains
at `/srv/apps/papyrus-edge`, preserving its project, network, and certificate volumes.
Grafana requires WireGuard and a login. Other monitoring services have no public ports.

See [App statistics](APP_STATISTICS.md) for user, book, file, and storage counts.

## Dashboards and alerts

**App statistics** shows global counts and trends. **Resources** shows CPU,
memory, disk, network, container health and public probes. For incident details,
use Explore with Loki and filter by project and service.

Alloy forwards the metrics used by dashboards, alert rules and acceptance checks.
Caddy request counts for the outer subroute handler support the HTTP error alert.
Prometheus keeps scrape health and selected ingestion and storage metrics.
Database, replication, VPN and TLS alerts remain active without dedicated dashboards.

A disk guard pause emits one Loki alert. Other services continue to report failures.
Capacity forecasts use three days of samples and must persist for two hours.
The immediate free space thresholds and guard still apply during short spikes.
Replacing a container during deployment does not count as a Docker restart.

## Installation

First validate with `python3 tools/check.py`, `python3 -m unittest discover -s tests`,
`python3 tools/render.py` (must leave no diff), and `python3 tools/smoke.py`.
The smoke test uses isolated networks, volumes, fake credentials and localhost ports.
It does not access production databases or send email. The production collector
uses Docker's containerd image store and its `moby` namespace. The socket at
`/rootfs/run/containerd/containerd.sock` follows host socket replacement through
the existing host root mount. Linux collector acceptance
must additionally run on the actual Linux host, not the Docker Desktop guest.

1. Deploy the [PowerSync configuration](../../server/powersync/service.yaml) with metrics on port 9090.
   Restart only PowerSync and check `/probes/readiness`. Do not publish that port.
2. Install the contents of `observability/` from the reviewed monorepo `master` revision
   into `/srv/apps/papyrus-observability`, preserving generated configuration and secrets.
   Synchronize the provisioned dashboard directory exactly. Remove the retired
   `overview.json`, `traffic.json`, `live-traffic.json` and `database-sync.json` files
   on upgrade. Grafana removes missing dashboards managed by this file provider.
3. As root run `python3 tools/bootstrap.py --recipient YOUR_ALERT_ADDRESS`.
   It reads existing SMTP settings locally and provisions `papyrus_monitor` roles
   with `pg_monitor`, no application-table grants, and random separate passwords.
   Generated secrets stay in `monitoring/secrets/` under a root-only directory.
   The bind-mounted secret files are readable by their container users. Do not
   print them or use secrets in shell arguments. Existing secrets are preserved.
4. Run `sh monitoring/deploy.sh`. For a configuration upgrade, recreate the monitoring
   services with `docker compose --env-file monitoring/monitoring.env -f monitoring/compose.yml up -d --force-recreate`
   to reload file mounts, rules and dashboard provisioning. Keep the named volumes.
   On upgrade, run `systemctl start papyrus-app-statistics.service` after updating its collector
   and SQL together. No application stack is recreated by these commands.
5. Install the units in `systemd/` into `/etc/systemd/system`, then run
   `systemctl daemon-reload` and `systemctl enable --now papyrus-observability.timer`.
   Run `systemctl start papyrus-observability.service` for initial measurements.
6. Install and verify WireGuard using [the VPN runbook](../vpn/README.md). Copy the
   new edge Caddyfile into the existing bind-mounted file, preserving its inode.
   Validate and reload using [the edge runbook](../edge/README.md). The proxy's
   Compose name, volumes and production directory must not change.
7. Verify DNS, TLS, authenticated dashboards, private endpoint isolation, alert
   firing and recovery email delivery, and collection correctness. Retrieve the
   initial password privately from `monitoring/secrets/grafana_admin_password`.

A narrow `docker compose --env-file production.env restart powersync`
from the existing app deployment directory applies PowerSync's configuration.
Do not run the application's full deployment script just to enable monitoring.

## Capacity and privacy

Prometheus retains up to 90 days or 3 GB of blocks, whichever expires first.
The head and WAL consume additional space. Alloy's metrics WAL retains at most
one hour. Loki retains 14 days, with bounded ingestion and query concurrency.
Grafana is capped at 768 MiB and 0.5 CPU, with a 512 MiB Go memory target.
The other services are capped at 512 MiB and 0.25 CPU each.
Docker continues to rotate local logs at 10 MB times three files.
These limits must be checked under representative load.

The host collector stops Loki at 6 GiB of Loki data or less than 8 GiB free root
space. Metrics remain available. Log delivery retries are bounded and eventually
drop logs rather than buffer indefinitely. Alert thresholds start earlier.
The guard marker persists across deployments and requires deliberate recovery.

Caddy limits access logs to errors and removes request URIs, client addresses
and headers before writing them. Alloy retains lines matching warning or failure
terms and redacts query strings, tokens, IPv4 addresses, emails and common
user and media identifiers. Free-form messages can still contain sensitive data.
Keep secrets and book content out of the application logs. Alloy has privileged
host and Docker access and must stay private.

Host-origin probes cannot report a whole-host outage. External uptime monitoring,
tracing, visitor analytics, and historical telemetry backups are deferred.
Provisioned configuration is recoverable from Git; local historical data is not
recoverable if the VM is lost. The existing public status page is unchanged.

## Recovery and rollback

For a disk guard event, inspect `df -h` and volume measurements in Grafana. Resolve
capacity pressure or reduce retention through reviewed configuration. Do not
remove application volumes or blindly delete database, Loki, or Prometheus files.
After capacity is safe, run `python3 tools/host_metrics.py --resume`, then
`sh monitoring/deploy.sh`. The command refuses recovery while the thresholds fail.

To roll back, disable the host timer and run `docker compose --env-file
monitoring/monitoring.env -f monitoring/compose.yml stop` from `/srv/apps/papyrus-observability`.
Restore and reload the previous edge configuration and restore the previous
PowerSync YAML if necessary. Keep all named volumes and monitoring roles for a
subsequent restart. Never use `down -v` in production.

Acceptance requires a 24-hour observation window with no monitoring OOM events,
no missing required collections, at least 512 MiB available memory, and usable
dashboards. Record measured ingestion and disk growth before increasing retention.

Once all required scrapes are healthy, record the Unix timestamp in
`/var/lib/papyrus-observability/observation-started` and enable
`papyrus-observability-acceptance.timer`. It evaluates the full-day window after
24 hours and five minutes, writes `/var/lib/papyrus-observability/acceptance.json`,
and exports its result through the host textfile collector. The report checks
sample coverage, available memory, OOMs, scrape health, collector freshness, and
the log guard, and records ingestion and storage trends. A failure needs human
review; it never changes resource limits or restarts the application.
