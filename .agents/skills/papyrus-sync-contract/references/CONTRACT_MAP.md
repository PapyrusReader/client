# Contract entry points

File paths are relative to the repository root.

| Contract | Client | Server |
| --- | --- | --- |
| API base/prefix | `app/lib/auth/papyrus_api_config.dart` | `server/papyrus/config.py`, `server/papyrus/main.py` |
| Auth/token lifecycle | `app/lib/auth/{auth_api_client,auth_repository,token_store}.dart`, `app/lib/providers/auth_provider.dart` | `server/papyrus/api/routes/auth.py`, `server/papyrus/schemas/auth.py`, `server/papyrus/services/auth/` |
| PowerSync credentials and upload queue | `app/lib/powersync/papyrus_powersync_connector.dart` | `server/papyrus/api/routes/sync.py`, `server/papyrus/schemas/sync.py`, `server/papyrus/services/sync.py` |
| Library schema and row mapping | `app/lib/powersync/{papyrus_schema,powersync_book_mapper,library_row_mapper,library_database}.dart` | `server/papyrus/models/sync.py`, `server/papyrus/schemas/book.py`, `server/papyrus/services/library_validation.py`, `server/papyrus/services/library_sync.py` |
| Replication projection | `app/lib/powersync/papyrus_schema.dart` | `server/powersync/sync-config.yaml`, `server/scripts/setup_local_powersync.sh` |
| Profiles and repository watches | `app/lib/powersync/{powersync_service,sync_profile_switch_queue}.dart`, `app/lib/data/data_store.dart` | JWT user identity and row ownership predicates |
| Media upload/cache | `app/lib/media/`, `app/lib/services/book_download_service*` | `server/papyrus/api/routes/media.py`, `server/papyrus/services/media.py`, `server/papyrus/schemas/media.py` |
| OPDS relay | `app/lib/opds/opds_http_client.dart` | `server/papyrus/api/routes/opds.py`, `server/papyrus/services/opds.py`, `server/papyrus/schemas/opds.py` |
| Managed acquisition | `app/lib/acquisition/`, `app/lib/providers/acquisition_downloads_provider.dart` | `server/papyrus/api/routes/acquisition.py`, `server/papyrus/services/acquisition/`, `server/papyrus/services/acquisition_monitor.py` |

## Useful existing regressions

- Client sync: `app/test/powersync/`, especially mapper, persistence, connector,
  live-library, schema-mode and profile-switch tests.
- Client auth: `app/test/auth/`, `app/test/providers/auth_provider_test.dart`.
- Client media isolation: `app/test/media/media_profile_switch_contract_test.dart`,
  `app/test/media/media_storage_scope_test.dart`, and `app/test/media/media_upload_queue_test.dart`.
- Server batches/ownership/deletion: `server/tests/api/routes/test_sync.py`,
  `server/tests/api/routes/test_library_sync.py`, `server/tests/api/routes/test_bookmark_sync.py`, `server/tests/services/test_sync.py`.
- Server schema/projection: `server/tests/test_powersync_sync_config.py`,
  `server/tests/test_library_migration.py`, `server/tests/test_bookmark_migration.py`.
- Server auth: `server/tests/api/routes/test_auth.py`, `server/tests/services/test_auth.py`.
- End-to-end: `app/integration_test/powersync_books_integration_test.dart`
  is gated by `RUN_POWERSYNC_INTEGRATION=true`. It registers temporary users and
  validates two clients, offline reconnect, deletion and isolation against live
  services. It imports `dart:io`; do not describe it as a browser integration test.

Run these commands from the repository root. The test paths after `--` are relative
to `app/` or `server/`.

```bash
tools/papyrus test client -- test/powersync/papyrus_powersync_connector_test.dart
tools/papyrus test server -- tests/api/routes/test_sync.py tests/services/test_sync.py
```

For a deliberately requested live run on an available native device:

```bash
tools/papyrus test client -- integration_test/powersync_books_integration_test.dart \
  -d macos --dart-define=RUN_POWERSYNC_INTEGRATION=true \
  --dart-define-from-file=.dart_defines
```

Check `tools/flutter devices` first. Configure server auth/email requirements for
the disposable test users before running. Never equate the test's default skip
with a successful live sync run.
