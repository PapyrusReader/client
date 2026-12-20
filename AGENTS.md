# Working on Papyrus

Use [DEVELOPMENT.md](DEVELOPMENT.md) for setup and component checks.
[CONTRIBUTING.md](CONTRIBUTING.md) covers branches, issues and the shared PR template.
Check the working tree before editing and keep unrelated changes intact.

| Scope | Instructions |
| --- | --- |
| Flutter app, offline storage, reader integration | [app/AGENTS.md](app/AGENTS.md) |
| Reading engine and public API | [reader/AGENTS.md](reader/AGENTS.md) |
| FastAPI, database migrations, media and sync | [server/AGENTS.md](server/AGENTS.md) |
| Monitoring and edge routing | [observability/AGENTS.md](observability/AGENTS.md) |
| Published manual, specifications and requirements | [docs/README.md](docs/README.md) |

## Editing and verification

- Follow [CODING_STYLE.md](CODING_STYLE.md) for changed client and server code.
  Use the shared `tools/flutter`, `tools/dart` and `tools/papyrus` wrappers.
- For changes across modules, inspect callers with `tools/papyrus architecture`
  and run `tools/papyrus check architecture`. Follow the
  [architecture guide](DEVELOPMENT.md#architecture-and-code-health) for setup
  and review existing exceptions before changing the baseline.
- When available, use CodeScene CodeHealth MCP to prioritize refactoring with
  `list_technical_debt_hotspots_for_project` and inspect specific files with
  `code_health_review`. Check the impact of a change with `analyze_change_set`.
- Preserve offline access, profile isolation, user media, queued writes and saved
  reading positions. Use the existing design tokens and e-ink motion preferences.
- Use the guarded CLI for database tests. Fixtures truncate data and rebuild
  schema for migration tests. Direct pytest runs need an isolated local test
  database and exclusive use of it. Provider auth smoke tests are opt-in.
- Name Markdown files with uppercase basenames and underscores. Preserve existing
  Sphinx `.rst` paths because they identify published pages and requirement sources.

## Agent workflows

Project skills live in `.agents/skills/` and roles in `.codex/agents/`. Use the
sync-contract skill for changes crossing Dart, HTTP, PostgreSQL and PowerSync.
When delegation is requested, assign disjoint files and run database tests serially.
For Dart runtime inspection use `app/` as the MCP root or use the pinned CLI.
Consult official docs or Context7 for version-specific library behavior.

Use the [project workflow](docs/implementation/github-workflow.rst) to claim
unassigned Ready tasks, check dependencies and record verification. Put related
changes in one PR to `development`. A human reviews the production promotion to
`master` as described in [RELEASING.md](RELEASING.md).
