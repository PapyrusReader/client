# Kindle decoder provenance

Vendored from [`kindle_unpack` 0.2.0](https://pub.dev/packages/kindle_unpack/versions/0.2.0),
[upstream repository](https://github.com/emaurel/kindle_unpack). The upstream GPL-3.0
license is retained in LICENSE and included in generated browser worker notices.

Papyrus changes:

- Use archive's pure Dart Inflate with a fixed output buffer for embedded
  fonts. Validate declared sizes and checksums on native and web.
- Limit recursive HUFF/CDIC expansion and cumulative book output, and check
  INDX record ranges and entry-local tag boundaries.

- Resolve KF8 indices relative to the KF8 section in dual-format files, retain
  shared images from the MOBI section, and recognize both boundary conventions.

Keep format-specific integration and sanitization in the reader's formats folder.
The source book is never rewritten. This package does not remove DRM.
