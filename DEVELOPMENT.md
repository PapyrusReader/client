# Local development

## Run the app

You can run Papyrus in Chrome without starting a server. To test sign-in or
sync, also follow the [server setup](server/README.md#local-setup).

### 1. Get the code

Install Git, Python 3, Google Chrome and [Flutter Version Management (FVM)](https://fvm.app/documentation/getting-started/installation).
In a POSIX shell such as Bash or Zsh, clone the development branch. If you
already have a checkout, open a terminal at its root and go to step 2.

```sh
git clone --branch development https://github.com/PapyrusReader/client.git
cd client
```

### 2. Set up the app

From the repository root, install the pinned Flutter SDK and the app's
dependencies, then copy the example settings to a local file.

```sh
tools/papyrus sdk
tools/papyrus deps client
cp -n app/.dart_defines.example app/.dart_defines
```

### 3. Start Papyrus in Chrome

```sh
tools/papyrus run client
```

Chrome opens `http://papyrus.localhost:3000`. On the welcome screen, select
**Continue offline** to open your library. Press `q` in the terminal to
stop the app. Next time, run just this step.

If Flutter reports that it cannot resolve `papyrus.localhost`, add these entries
to your system's hosts file and run the start command again.

```text
127.0.0.1 papyrus.localhost
::1 papyrus.localhost
```

### Run on a phone or desktop

After step 2, list the devices Flutter can use. Run these commands from the
repository root.

```sh
cd app
../tools/flutter devices
```

From the same terminal, replace `DEVICE_ID` with an ID from the list.

```sh
../tools/flutter run -d DEVICE_ID --dart-define-from-file=.dart_defines
```

## Work on a component

Run the component commands from the repository root.

| Component | Setup and checks |
| --- | --- |
| App | `tools/papyrus check client` checks formatting, analysis and web scripts (Node.js required). For a focused test, run `tools/papyrus test client -- test/auth/token_store_test.dart`. |
| Reader | `tools/papyrus sdk`, then `tools/papyrus deps reader`, `tools/papyrus check reader` and `tools/papyrus test reader`. The app uses this package directly. Check its callers when changing the reader API. See [browser, example and format checks](reader/docs/VALIDATION.md). |
| Server | Install uv, Python 3.12 and Docker with Compose. Run `tools/papyrus deps server`, then `(cd server && ./scripts/bootstrap_local.sh)` to start the local API, PostgreSQL, Mailpit and PowerSync. Run `tools/papyrus check server` or `tools/papyrus test server -- tests/services/test_sync.py`. See [server setup](server/README.md) for auth and the development sandbox. |
| Documentation | Install uv, Python 3.12, Make and Graphviz. Run `make -C docs install-dev`, then `make -C docs serve` to preview or `make -C docs build` to check the published pages. See the [docs guide](docs/README.md). |
| Tooling and operations | Run `tools/papyrus check tooling` for tooling tests and shell checks (ShellCheck required). Run `python3 tools/check_deployments.py` for Compose routing and network checks. See [observability](observability/README.md) for service-specific checks. |

Server tests truncate data and migration tests rebuild tables. Use a separate local
test database named `*_test` or `test_*`. The CLI validates the target and
serializes runs. Run direct pytest commands one at a time against that database.
Provider-backed auth tests require separate credentials and are opt-in.

### Continuous integration

| When | What runs |
| --- | --- |
| PR to `development` or `master` | [CI](.github/workflows/ci.yml) runs [affected checks](.github/scripts/affected.py). Unknown paths select every job. The required **Code quality checks** status fails if any selected job group fails, is cancelled or is skipped. |
| Manual **CI** run | All component, platform, packaging and sync checks. |
| Merge to either branch | [Client CI](.github/workflows/client-ci.yml) refreshes Codecov coverage when client inputs change. |
| Monday or manual **Reader journeys and recovery** | [Browser history, native journeys](docs/JOURNEY_TESTING.md), architecture explorer and reader measurements. |
| Production | [Release preparation, publication and retry](RELEASING.md) have separate controls. [Pages](.github/workflows/docs-deploy.yml) publishes documentation changes from `master`. |

Changes confined to reader tests or browser scripts run the reader and web tests
without building the three desktop examples. Android checks both distributions
on one runner. The app and server share the [goal projection cases](app/test/goals/fixtures/projections.json).
Changing those cases selects both suites.

To preview the selected jobs after committing a change, run
`git diff --no-renames --name-only -z origin/development...HEAD | python3 .github/scripts/affected.py`.
Before adding a job, identify the failure it catches and check whether an existing
component command already covers it. Put repeatable checks in the owning suite.
Keep one-off investigations out of the default run.

### Architecture and code health

Use Python 3.12 and Node.js 22. Install the locked ast-grep CLI once per
checkout and after changes to its lockfile. The combined `tools/papyrus check`
also runs the architecture check.

```sh
npm ci --prefix tools/architecture
tools/papyrus check architecture
tools/papyrus architecture
```

Open `.local/papyrus-architecture.html` in a browser. Rebuild it after source
changes. The runtime overview is maintained in `tools/architecture/explorer.html`.
The dependency graph is generated from Dart directives and Python imports,
including conditional branches and type-only imports. It cannot infer dynamic
calls. Follow a file link to see its direct dependencies and the files that
reference it. The graph includes local edits and works with a shallow clone.

CI checks the reader public API, package independence, EPUB processor
dependencies, storage and HTTP boundaries, and cycles. Each exception in
`tools/architecture/baseline.txt` identifies one directed edge. Remove resolved
entries with the fix. Explain any new exception in the PR and request human
review. The CI summary flags sensitive areas for review. The client schema
test separately compares replicated columns with PowerSync projections.

Use [Papyrus in CodeScene](https://codescene.io/projects/89497) for code health,
hotspots and files that change together. CodeScene analyzes `development`
weekly and posts findings as annotations on GitHub pull request checks.

In the Technical Debt system map, use **Search by path or glob** to review
production and test code separately without removing tests from the analysis.

| Scope | Search pattern |
| --- | --- |
| App, web, reader and server source | `client/{app/lib,app/web,server/papyrus,reader/lib}/**` |
| Unit, widget, integration and Patrol tests | `**/{test,tests,integration_test,patrol_test}/**` |

The [reader workflow](.github/workflows/resilience.yml) publishes the explorer
in the `papyrus-architecture` artifact. When reader results are available,
it includes `reader-stress.json` with measurements only. Keep raw screenshots, book paths and extracted text local.

Compare [browser stress runs](reader/docs/VALIDATION.md#large-book-stress-checks)
on the same hardware and books. Both options accept raw results or saved
measurements. The current measurements are saved in `.local/reader-stress.json`.

```sh
tools/papyrus architecture --stress-results RESULTS.json --compare-stress previous/reader-stress.json
```

### Rebuild the web database worker

The web app includes a compiled PowerSync worker. Rebuild it after updating
PowerSync or its SQLite dependencies. From the repository root, run

```sh
cd app
../tools/dart compile js --packages=.dart_tool/package_config.json -O4 --no-source-maps \
  -o .dart_tool/powersync_db.worker.js package:powersync/web_worker.dart
cp .dart_tool/powersync_db.worker.js web/powersync_db.worker.js
```

## Other entry points

- `tools/papyrus --help` lists commands. `tools/papyrus doctor` diagnoses a full
  workspace, including optional tools for work outside your component.
- Open the monorepo root (`client/`, which contains `app/` and `server/`) in
  VS Code. For first-time setup, follow the app setup above and run
  `(cd server && ./scripts/bootstrap_local.sh --setup-only)` to prepare storage
  for the host API. Under **Tasks → Run Task**, start **Storage**, then
  **Back-end** for the API and **Client** for the Flutter app in Chrome.
- For native reader, notification and offline recovery checks, use the
  [journey guide](docs/JOURNEY_TESTING.md). For desktop and browser updater
  checks, use the [update guide](docs/UPDATE_TESTING.md).
- [CONTRIBUTING.md](CONTRIBUTING.md) covers pull requests and [RELEASING.md](RELEASING.md)
  covers production promotion.
