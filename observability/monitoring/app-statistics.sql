BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL statement_timeout = '5s';
SET LOCAL lock_timeout = '1s';
SET LOCAL idle_in_transaction_session_timeout = '10s';
SET LOCAL work_mem = '4MB';
SET LOCAL temp_file_limit = '64MB';
SET LOCAL max_parallel_workers_per_gather = 0;

WITH users AS (
    SELECT
        count(*) AS total,
        count(*) FILTER (WHERE created_at >= now() - interval '24 hours' AND created_at <= now()) AS day,
        count(*) FILTER (WHERE created_at >= now() - interval '7 days' AND created_at <= now()) AS week,
        count(*) FILTER (WHERE created_at >= now() - interval '30 days' AND created_at <= now()) AS month
    FROM public.users
), assets AS (
    SELECT count(*) AS files, COALESCE(sum(size_bytes), 0) AS bytes,
           count(DISTINCT lower(sha256)) FILTER (
               WHERE kind = 'book_file' AND sha256 ~ '^[0-9A-Fa-f]{64}$'
           ) AS distinct_contents
    FROM public.media_assets
)
SELECT jsonb_build_object(
    'users', users.total,
    'registrations', jsonb_build_object('24h', users.day, '7d', users.week, '30d', users.month),
    'books', (SELECT count(*) FROM public.books),
    'distinct_uploaded_contents', assets.distinct_contents,
    'files', assets.files,
    'file_bytes', assets.bytes
)
FROM users CROSS JOIN assets;
COMMIT;
