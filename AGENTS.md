# Papyrus workspace

Papyrus is an offline-first, cross-platform book library and reader. This repo
contains the application, reader, server, documentation and shared operations.

## Find the owner

| Component | Location | Responsibility |
| --- | --- | --- |
| Client | `app` | Flutter UI, Provider state, local persistence, auth, PowerSync uploads, OPDS |
| Server | `server/papyrus` | FastAPI routes, async services, PostgreSQL models, auth, media, sync validation |
| Reader | `reader/lib` | EPUB/PDF reading engine and public reader API |
| Docs | `docs` | Sphinx documentation |
| Observability | `observability` | Shared HTTPS proxy, metrics, logs, dashboards, alerts |
| Website | `PapyrusReader/website` (independent repository) | Public landing page |

Read `app/AGENTS.md`, `reader/AGENTS.md`, or `server/AGENTS.md` for component-specific instructions. Check repository status before editing.

## Coding style

Read `CODING_STYLE.md` before writing or changing client or server code. It records
the maintainer's reviewed preferences with examples. Apply its naming, block
spacing, branching, and multiline layout rules to changed code. Component
`AGENTS.md` files summarize the applicable rules for standalone checkouts. Keep
changes scoped; do not reformat unrelated code.

Name Markdown documentation with uppercase basenames and underscores between words,
for example `INSTALL.md` and `WINDOWS_TESTING.md`. Keep `.rst` filenames unchanged
because they define published Sphinx URLs and requirement source paths.

## Branches and releases

Integrate through PRs to `development`. A human reviews the release promotion into protected `master`. GitHub Actions builds and deploys that commit. See `RELEASING.md`.

## Tools and checks

`tools/papyrus` resolves paths from its own location and runs from the correct repo.
Flutter is pinned in `.fvmrc` to the client CI version; use `tools/flutter` and
`tools/dart` rather than the machine's potentially newer SDK.

- `tools/papyrus doctor`: tools, SDK, local configuration, GitHub auth.
- `tools/papyrus deps client|reader|server|all`: locked dependency setup.
- `tools/papyrus check client|reader|server|tooling|all`: non-mutating quality checks.
- `tools/papyrus test client -- test/path_test.dart`: focused Flutter test.
- `tools/papyrus test server -- tests/services/test_sync.py`: focused pytest run.
- `tools/papyrus run client|server`: development processes.

Server fixtures drop and recreate test tables. The CLI checks for a separate local
test database and prevents overlapping CLI server test runs. Direct pytest runs
must also use a distinct test database and must not overlap on that database.
Most route tests need PostgreSQL even if they lack the `integration` marker.
Provider-backed auth smoke tests are excluded by the CLI; run them explicitly only
when that external provider test is requested and configured.

For Flutter runtime inspection, use the project Dart MCP server with `app`
as a root, or the CLI when MCP is unavailable. Consult Context7 or official
documentation for version-specific library behavior. No extra browser MCP is
needed when the session already provides browser/computer-use tools.

## Reusable workflows

Requirements and implementation tasks use the [Papyrus GitHub project](https://github.com/orgs/PapyrusReader/projects/1).
Follow `docs/implementation/github-workflow.rst` for synchronization and local
agent claims. Work from scoped Ready issues, honor dependencies, and link the
owning issue and requirement IDs in PRs targeting `development`.

Use the [shared Papyrus PR template](https://github.com/PapyrusReader/.github/blob/master/PULL_REQUEST_TEMPLATE.md) when creating PRs in any
Papyrus repository, including through the CLI or API. Fill in its three sections
in order and keep the instructions out of the submitted body.

Project skills live in `.agents/skills`:

- `papyrus-client`: client implementation and platform verification.
- `papyrus-server`: backend services, migrations and database tests.
- `papyrus-sync-contract`: changes crossing the Dart/HTTP/PostgreSQL/PowerSync boundary.

Custom roles in `.codex/agents` cover client work, server work and contract review.
Use them when delegation is requested. Give editing agents disjoint files. Share
contract decisions with both implementers and run database tests serially.

Follow the existing design tokens and e-ink motion preferences. Library operations
must work offline and remain isolated across guest, user, and server profiles.
Treat stored reading positions and user media as durable data. See
`DEVELOPMENT.md` for setup, checks and integration workflow.
