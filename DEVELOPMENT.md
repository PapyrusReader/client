# Local development

Run these commands from the repository root. Start with the component you want
to change. The Flutter app can run in guest mode with no server account.

## Run the app

Install Git, Python 3 and FVM (for example, `dart pub global activate fvm`).
Use a Chrome installation for the web target below. The project wrappers use
the Flutter version in [.fvmrc](.fvmrc).

```sh
tools/papyrus sdk
tools/papyrus deps client
cp -n app/.dart_defines.example app/.dart_defines
tools/papyrus run client
```

Open the URL printed by Flutter and enter the guest library. The local web host
is `papyrus.localhost:3000`. If it does not resolve, add `127.0.0.1 papyrus.localhost`
and `::1 papyrus.localhost` to your hosts file. For another target, run
`../tools/flutter devices` from `app/`, then `../tools/flutter run -d DEVICE_ID --dart-define-from-file=.dart_defines`.
Shell examples use a POSIX shell.

The web app ships a compiled PowerSync database worker. After updating PowerSync
or its SQLite dependencies, rebuild the worker against the app's lockfile from
`app/`:

```sh
../tools/dart compile js --packages=.dart_tool/package_config.json -O4 --no-source-maps \
  -o .dart_tool/powersync_db.worker.js package:powersync/web_worker.dart
cp .dart_tool/powersync_db.worker.js web/powersync_db.worker.js
```

## Work on a component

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
