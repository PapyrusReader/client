# Papyrus reader

This Flutter package is consumed by the sibling app. Use `../tools/flutter` and `../tools/dart` from this directory.

Read `docs/ARCHITECTURE.md` before changing architecture or expanding formats.

- Domain types are host-facing and serializable. Implement the current locator contract
  without compatibility shims for older app versions.
  EPUB content offsets are chapter-local normalized UTF-16 offsets, never page
  numbers. Standardized EPUB CFI interoperability is not implemented.
- The host owns bytes, persistence, routing and account/profile isolation.
  Package engines own transient resources and must release them on cancellation.
- EPUB document processing is pure Dart in `lib/src/engine/epub/worker`. Native
  isolates and browser workers use the same request/response protocol. Never
  move ZIP, XML or chapter HTML parsing back onto the Flutter UI thread.
- Flutter 3.47 or newer generates the browser worker automatically during web
  builds through `bin/compile_epub_worker.dart`. Keep its dependency report complete
  so imported source and license changes invalidate the generated asset. Native
  builds exclude it. Do not commit generated JavaScript or third-party notices.
  This package commits `pubspec.lock` and uses the root `.fvmrc` SDK pin.
- UI text measurement belongs in Flutter. Preserve semantic runs, Unicode,
  illustrations and content offsets when reflowing. Layout must use actual viewport
  constraints, system insets and text scaling.
  Temporary shell panels overlay the viewport without changing pagination or
  the reading position; opening them must not trigger a reflow.
- Keep custom engines/renderers/builders usable. Don't silently expose settings
  that the active engine cannot apply.
- Use in-process transport in widget tests with fake clocks; exercise native and
  browser transports independently. Run `../tools/papyrus check reader`, `../tools/papyrus test reader`, and
  the example checks. Build web for conditional-import and worker changes.
- The app uses this package directly through `path: ../reader` in
  `app/pubspec.yaml`. Include affected app callers and tests in the same PR.

Native example Podfiles are intentional platform setup. Generated build/cache
folders are not source. Keep performance claims limited to measurements actually
made; synthetic tests do not certify arbitrary publisher content or every device.
