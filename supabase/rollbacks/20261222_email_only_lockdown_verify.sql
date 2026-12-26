-- ============================================================================
-- Read-Only Verification Queries for 20261222_email_only_lockdown.sql
-- ============================================================================

-- 1. Confirm email_log columns match backend expectations
SELECT column_name, data_type, is_nullable, column_default
FROM information_schema.columns
WHERE table_schema = 'public' AND table_name = 'email_log'
ORDER BY ordinal_position;

-- 2. Confirm all 27 templates seeded and new tables exist
SELECT COUNT(*) AS template_count FROM public.email_templates;
SELECT table_name FROM information_schema.tables
WHERE table_schema = 'public'
  AND table_name IN ('email_log', 'email_templates', 'email_unsubscribes', 'domain_events');

-- 3. Confirm RLS policies (must show ONLY "admin_all" on email_log, NO users_read_own_email_logs)
SELECT tablename, policyname, cmd, roles
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN ('email_log', 'email_templates', 'email_unsubscribes', 'domain_events')
ORDER BY tablename, policyname;

-- 4. Confirm scheduled once-per-day unique index exists & zero duplicates remain
SELECT indexname, indexdef
FROM pg_indexes
WHERE schemaname = 'public'
  AND tablename = 'email_log'
ORDER BY indexname;

SELECT kind, subject_key, send_date, COUNT(*) AS dup_count
FROM public.email_log
WHERE kind IN (
  'BIRTHDAY',
  'TEACHER_BIRTHDAY',
  'EXAM_GOOD_LUCK',
  'NO_BIRTHDAY_ALERT',
  'CLASS_REMINDER_24H',
  'TEACHER_DAILY_AGENDA',
  'MONTHLY_PROGRESS',
  'ADMIN_DAILY_DIGEST',
  'LOW_HOURS_ALERT',
  'PACKAGE_EXPIRING_7D',
  'WELCOME_SERIES_WEEK_1',
  'WELCOME_SERIES_WEEK_2',
  'WELCOME_SERIES_WEEK_3',
  'WE_MISS_YOU_14_DAYS',
  'UPSELL_SUGGESTION'
)
GROUP BY kind, subject_key, send_date
HAVING COUNT(*) > 1;

-- 5. Confirm EVERY backup table has RLS enabled and ALL privileges revoked from anon and authenticated
--    Expected: 0 rows returned if no backup tables exist yet; otherwise every row must show
--    rowsecurity = true, anon_has_any_priv = false, authenticated_has_any_priv = false, policy_count = 0.
SELECT
  t.schemaname,
  t.tablename,
  t.rowsecurity,
  has_table_privilege('anon', format('%I.%I', t.schemaname, t.tablename), 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER') AS anon_has_any_priv,
  has_table_privilege('authenticated', format('%I.%I', t.schemaname, t.tablename), 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER') AS authenticated_has_any_priv,
  (
    SELECT COUNT(*)
    FROM pg_policies p
    WHERE p.schemaname = t.schemaname
      AND p.tablename = t.tablename
  ) AS policy_count
FROM pg_tables t
WHERE t.schemaname = 'public'
  AND (
    t.tablename = 'email_log_dedupe_backup'
    OR t.tablename LIKE '%\_rollback\_backup\_%' ESCAPE '\'
  )
ORDER BY t.tablename;

-- 6. READ-ONLY PREVIEW: Exact public.email_log rows the duplicate-removal SQL would move
--    to email_log_dedupe_backup and delete (rn > 1), alongside the row that would be kept (rn = 1).
WITH ranked AS (
  SELECT
    id,
    kind,
    subject_key,
    send_date,
    recipients,
    subject,
    status,
    error,
    created_at,
    updated_at,
    ROW_NUMBER() OVER (
      PARTITION BY kind, subject_key, send_date
      ORDER BY
        CASE status
          WHEN 'sent' THEN 1
          WHEN 'simulated' THEN 2
          WHEN 'sending' THEN 3
          ELSE 4
        END ASC,
        created_at DESC,
        id DESC
    ) AS rn,
    FIRST_VALUE(id) OVER (
      PARTITION BY kind, subject_key, send_date
      ORDER BY
        CASE status
          WHEN 'sent' THEN 1
          WHEN 'simulated' THEN 2
          WHEN 'sending' THEN 3
          ELSE 4
        END ASC,
        created_at DESC,
        id DESC
    ) AS kept_row_id
  FROM public.email_log
  WHERE kind IN (
    'BIRTHDAY',
    'TEACHER_BIRTHDAY',
    'EXAM_GOOD_LUCK',
    'NO_BIRTHDAY_ALERT',
    'CLASS_REMINDER_24H',
    'TEACHER_DAILY_AGENDA',
    'MONTHLY_PROGRESS',
    'ADMIN_DAILY_DIGEST',
    'LOW_HOURS_ALERT',
    'PACKAGE_EXPIRING_7D',
    'WELCOME_SERIES_WEEK_1',
    'WELCOME_SERIES_WEEK_2',
    'WELCOME_SERIES_WEEK_3',
    'WE_MISS_YOU_14_DAYS',
    'UPSELL_SUGGESTION'
  )
)
SELECT
  id AS would_remove_id,
  kept_row_id,
  rn AS rank_in_group,
  kind,
  subject_key,
  send_date,
  status,
  recipients,
  subject,
  error,
  created_at,
  updated_at
FROM ranked
WHERE rn > 1
ORDER BY kind, subject_key, send_date, rn;
