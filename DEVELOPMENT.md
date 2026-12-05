# Development tooling

Papyrus uses Flutter, SQLite and PowerSync in the app, a local Dart reader package, and FastAPI, PostgreSQL and Alembic on the server.

## Setup

The workspace uses Flutter **3.47.9 / Dart 3.13.7**, matching client CI and release
workflows. FVM installs that SDK separately from the machine's global Flutter.
Keep `.fvmrc` and the workflow version pins aligned when upgrading deliberately.

```bash
dart pub global activate fvm
tools/papyrus sdk
tools/papyrus deps all
tools/papyrus doctor
```

Put `~/.pub-cache/bin` on PATH for the `fvm` command. The workspace CLI also finds
FVM there if it is not on PATH. If local config is missing, follow the root README
setup workflow; dependency commands do not create config or start services.

Useful optional CLIs on macOS:

```bash
brew install gh jq shellcheck
gh auth login --web
```

GitHub sign-in is interactive and enables `gh` issue/PR/CI operations. No token is
stored in this repository. Use `gh pr view`, `gh run list`, and `gh run view --log-failed`
from the repository root. `jq` inspects JSON responses; ShellCheck checks shell
wrappers. Existing `uv`, Docker Compose and Codex provide the other core tools.

VS Code recommendations and settings configure Dart/Flutter, Python and Ruff,
the FVM SDK and `server/.venv`. Format on save is enabled for
Dart/Python. The installed `code` CLI can open this workspace with `code .`.

## Branch workflow

Create feature branches from `origin/development`. Use a single PR for related changes across components. CI selects the affected jobs. The reviewed promotion to `master` builds and delivers one source revision. See [releasing](RELEASING.md).

## Everyday commands

Run these from the workspace root, or invoke the CLI by its path from another
directory. All subprocesses use the appropriate component directory.

| Command | Purpose |
| --- | --- |
| `tools/papyrus doctor` | Inspect tools, config, SDK, repos, Docker and GitHub authentication |
| `tools/papyrus sdk` | Install/link the FVM version from `.fvmrc` |
| `tools/papyrus deps client` | Install client dependencies with its committed lock |
| `tools/papyrus deps reader` | Install reader dependencies with its committed lock |
| `tools/papyrus deps server` | Install server/dev dependencies with the uv lock |
| `tools/papyrus check client` | Non-writing Dart format check, Flutter analysis, web bootstrap and worker tests |
| `tools/papyrus check server` | Ruff lint, Ruff format check, strict Mypy |
| `tools/papyrus check reader` | Formatting, library and example analysis |
| `tools/papyrus check tooling` | CLI regression tests and ShellCheck |
| `tools/papyrus check all` | Tooling, client, reader and server; reports independent failures |
| `tools/papyrus test client -- test/auth/token_store_test.dart` | Focused Flutter tests; pass options after `--` |
| `tools/papyrus test client -- --coverage` | Full client suite and coverage |
| `tools/papyrus test server -- tests/services/test_sync.py` | Focused backend tests |
| `tools/papyrus test server` | Full backend suite excluding provider auth smoke tests |
| `tools/papyrus run client` | Chrome app with local Dart defines on port 3000 |
| `tools/papyrus run server` | Reloading API on port 8080 |

Use `tools/flutter` and `tools/dart` when a command is not covered by the CLI. These
wrappers fail if the pinned SDK is missing. They do not silently use global Flutter.
Reader `deps`, `check`, and `test` commands also use the pinned SDK and committed
lockfile. Run the reader browser suite after UI, layout, focus, or worker changes
as described in `reader/docs/VALIDATION.md`.

Native timer XCTest needs the synthetic notification host so the production
provider does not clear its test sessions. On an isolated iOS simulator, from
`app/ios`:

```sh
xcodebuild test -workspace Runner.xcworkspace -scheme Runner \
  -destination 'platform=iOS Simulator,name=YOUR_TEST_SIMULATOR' \
  -only-testing:RunnerTests -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO \
  FLUTTER_TARGET=integration_test/support/timer_notification_app.dart
```

For Android notification actions after backgrounding or process termination, run
that same host from `app` with
`../tools/flutter run -t integration_test/support/timer_notification_app.dart`.

Website checks run in the independent website repository. Documentation checks
use `uv sync --locked --extra dev && make build` in `docs/` (Graphviz required).

Production on Hetzner uses four independent Compose projects: the shared HTTPS
entry point in `observability/edge`, app services in `server/deploy`, the public
website in the website repository, and monitoring in `observability/monitoring`. Only the entry point owns public ports 80/443;
the other projects expose internal services through the `papyrus-edge` network.
Run `python3 tools/check_deployments.py` to validate project separation, routing
aliases, published ports and private database networks without starting services.
Each project's runbook covers its own deployment and releases.

The app resolves the reader from `../reader` in its manifest. Run reader and app checks together after changing the reader API.

Server pytest fixtures drop and recreate test tables. The CLI checks for a separate
local database named `*_test` or `test_*` and locks overlapping CLI server test runs.
Direct pytest runs must not overlap on that database. If a killed process leaves
`.local/server-test.lock`, remove it only after confirming no server test is active.
Most endpoint tests need PostgreSQL even without an `integration` marker. The
Storage task or `docker compose up -d database` from `server/` provides it.

For TS sandbox changes, use the existing lock and scripts:

```bash
npm --prefix server/frontend/dev-pages ci
npm --prefix server/frontend/dev-pages run typecheck
npm --prefix server/frontend/dev-pages run build
```

## Skills and agents

The [Papyrus GitHub project](https://github.com/orgs/PapyrusReader/projects/1)
tracks requirements and component issues. Requirements and bounded tasks are
defined in the docs repository. From `docs`, run `make project-plan` to preview
synchronization and `make project-sync` to apply it after committing and pushing
the specification.

To work on a Ready task locally, run from `docs`:

```bash
uv run --locked python scripts/work_issue.py https://github.com/PapyrusReader/client/issues/NUMBER --check
uv run --locked python scripts/work_issue.py https://github.com/PapyrusReader/client/issues/NUMBER --launch
```

The launcher checks dependencies and the merged specification, claims the issue,
and creates an isolated checkout. Omit `--launch` to prepare a prompt for another
local agent. See [the workflow guide](docs/implementation/github-workflow.rst)
for ownership, recovery, review, and completion.

`AGENTS.md` maps ownership and tools. `app/AGENTS.md` covers Flutter conventions,
while `server/AGENTS.md` retains its service-layer, testing and migration rules.

Repo skills are in `.agents/skills` and can be selected automatically or invoked
explicitly as `$papyrus-client`, `$papyrus-server`, and `$papyrus-sync-contract`.
The contract skill includes paths for the Dart/HTTP/database/replication round trip.
Launch Codex from this workspace root to discover the workspace skills and roles.

Project roles in `.codex/agents` are `papyrus_client`, `papyrus_server`, and
`papyrus_contract_reviewer`. They inherit the chosen model and reasoning. The
reviewer is configured read-only. The project caps delegated agents at two;
ordinary work remains a single-agent workflow unless delegation is requested.

Example: “Use the client and server agents to implement this agreed payload change
in disjoint files, then use the contract reviewer. Run database tests serially.”

## Dart MCP and documentation

`.codex/config.toml` starts the official Dart tooling MCP through `tools/dart-mcp`,
which uses the pinned SDK. The launcher finds the workspace from the root or a
nested component directory. It provides analysis, tests,
hot reload, widget inspection and runtime-error inspection.

Restart the Codex session to load new project MCP/agent configuration if needed.
Use `app` as the MCP project root. Use CLI checks if the active session
does not expose the new server yet. Runtime tools need a running instrumented app.
Context7 is already configured for framework/library documentation; existing
computer-use tools cover browser inspection when available.

The layout follows [Codex skills](https://learn.chatgpt.com/docs/build-skills),
[custom agents](https://learn.chatgpt.com/docs/agent-configuration/subagents),
and [Dart MCP setup](https://docs.flutter.dev/ai/get-started). FVM's
[project configuration](https://fvm.app/documentation/getting-started/configuration)
keeps SDK selection separate from the global toolchain.

## Coordinated releases

See [RELEASING.md](RELEASING.md) for release preparation, production promotion, and delivery.
