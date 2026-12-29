#!/usr/bin/env sh
set -eu

exec uv run --locked python scripts/local_setup.py powersync "$@" <<'SQL'
\getenv role POWERSYNC_SOURCE_ROLE
\getenv password POWERSYNC_SOURCE_PASSWORD
SELECT format('CREATE ROLE %I WITH REPLICATION BYPASSRLS LOGIN', :'role')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'role')
\gexec
ALTER ROLE :"role" WITH REPLICATION BYPASSRLS LOGIN PASSWORD :'password';
BEGIN;
GRANT USAGE ON SCHEMA public TO :"role";
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE SELECT ON TABLES FROM :"role";
REVOKE SELECT ON ALL TABLES IN SCHEMA public FROM :"role";
GRANT SELECT ON TABLE public.books, public.shelves, public.tags, public.notes, public.annotations, public.bookmarks, public.book_shelves, public.book_tags, public.reading_timers, public.reading_goals, public.reading_activities, public.goal_periods, public.statistics_resets, public.powersync_demo_items TO :"role";
COMMIT;
SELECT 'CREATE PUBLICATION powersync' WHERE NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'powersync')
\gexec
ALTER PUBLICATION powersync SET TABLE public.books, public.shelves, public.tags, public.notes, public.annotations, public.bookmarks, public.book_shelves, public.book_tags, public.reading_timers, public.reading_goals, public.reading_activities, public.goal_periods, public.statistics_resets, public.powersync_demo_items;
SQL
