# Flutter client

The Flutter package is `app/`, not the repository root. Commands below run from
`app/`; the workspace CLI handles that automatically.

## Code ownership

- `lib/main.dart`: dependency composition and startup.
- `lib/config/app_router.dart`, `lib/pages`, `lib/widgets`: navigation and presentation.
- `lib/providers`: Provider/ChangeNotifier application state.
- `lib/data`: DataStore and repository interfaces; preserve persistence boundaries.
- `lib/powersync`: SQLite schemas, row mapping, local database modes and uploads.
- `lib/auth`: HTTP auth, token storage and configured server URLs.
- `lib/media`, `lib/services`, `lib/acquisition`: caches, import/download workflows and server-managed jobs.
- `lib/opds`: parsing, catalog state, HTTP/relay access and resource caching.
- `lib/reader`: adapts the local `papyrus_reader` package.
- `lib/themes`, `lib/utils/responsive.dart`: shared design, motion and responsive rules.
- `test`: mirrors domains; `integration_test` contains an opt-in live sync test.

## Implementation

Follow the [coding style](../CODING_STYLE.md) for Dart formatting, naming and layout.
For Settings sections and nested pages, follow the [Settings layout and component
guide](SETTINGS.md). Use Appearance as the alignment reference and let
`ProfilePage` own page spacing and navigation.

### Behavior and integration

Keep business logic in existing services, repositories and providers. Reuse shared
widgets and theme tokens. Preserve e-ink behavior, keyboard/focus handling, compact
and wide layouts. Use existing platform adapters and conditional imports; do not
introduce unconditional `dart:io` into code that must compile for the web.

Library writes must go through persistence, not only DataStore's in-memory maps.
Guest libraries, signed-in users, different server profiles and their cached
media must stay isolated. Test asynchronous profile switches, offline writes,
logout/reconnect and queued uploads when those paths change.

The app resolves the reader from the sibling `reader/` directory. Run both app integration and reader checks after a reader change.

## Validation

Use the [development guide](../DEVELOPMENT.md) for the pinned CLI and focused
widget tests. The [client CI workflow](../.github/workflows/client-ci.yml) lists
the browser-specific cover, drag-and-drop and web update checks. Run those when
changing browser behavior. For native reading and navigation use the
[journey guide](../docs/JOURNEY_TESTING.md).

Add the narrowest regression for changed behavior. UI changes need a relevant
widget test and visual verification when a running target is available. Analyze
and run relevant tests before broadening to full suites. Report warnings and
unrun platform checks accurately; passing desktop tests alone does not prove web
or mobile behavior. Live sync and OPDS network tests are opt-in and need services.

For auth/sync contract changes, inspect the corresponding server schemas, routes,
services and the [PowerSync rules](../server/powersync/sync-config.yaml), using the workspace sync-contract skill.
