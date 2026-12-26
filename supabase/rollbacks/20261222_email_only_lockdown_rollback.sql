-- ============================================================================
-- Safe Rollback for 20261222_email_only_lockdown.sql (DO NOT RUN UNAPPROVED)
-- Guarantees:
--   1. Restores the exact pre-migration RLS policy ("admin_all") on public.email_log.
--   2. Never drops public.email_log, email_log_once_per_day, or email_log_created_at_idx.
--   3. Never drops any added column or new table that holds data without first
--      creating a persistent backup table (*_rollback_backup_20261222).
--   4. Restores any rows from email_log_dedupe_backup back into public.email_log
--      before dropping email_log_scheduled_once_per_day.
-- ============================================================================

BEGIN;

-- 1. Drop new unique index & restore any archived duplicate rows into email_log
DROP INDEX IF EXISTS public.email_log_scheduled_once_per_day;

DO $$
BEGIN
  IF to_regclass('public.email_log_dedupe_backup') IS NOT NULL THEN
    ALTER TABLE public.email_log_dedupe_backup ENABLE ROW LEVEL SECURITY;
    REVOKE ALL ON TABLE public.email_log_dedupe_backup FROM PUBLIC, anon, authenticated;

    INSERT INTO public.email_log (
      id, kind, subject_key, send_date, recipients, subject, status, error, created_at, updated_at
    )
    SELECT
      id, kind, subject_key, send_date, recipients, subject, status, error, created_at, updated_at
    FROM public.email_log_dedupe_backup
    ON CONFLICT (id) DO NOTHING;
  END IF;
END $$;

-- 2. Back up public.email_log if it holds any data before dropping newly added columns
DO $$
DECLARE
  v_count BIGINT := 0;
BEGIN
  SELECT COUNT(*) INTO v_count FROM public.email_log;
  IF v_count > 0 THEN
    CREATE TABLE IF NOT EXISTS public.email_log_rollback_backup_20261222 AS
    SELECT * FROM public.email_log;
  END IF;

  IF to_regclass('public.email_log_rollback_backup_20261222') IS NOT NULL THEN
    ALTER TABLE public.email_log_rollback_backup_20261222 ENABLE ROW LEVEL SECURITY;
    REVOKE ALL ON TABLE public.email_log_rollback_backup_20261222 FROM PUBLIC, anon, authenticated;
  END IF;
END $$;

DROP INDEX IF EXISTS public.idx_email_log_retries;
DROP INDEX IF EXISTS public.idx_email_log_status;

ALTER TABLE public.email_log DROP COLUMN IF EXISTS metadata;
ALTER TABLE public.email_log DROP COLUMN IF EXISTS body_preview;
ALTER TABLE public.email_log DROP COLUMN IF EXISTS next_retry_at;
ALTER TABLE public.email_log DROP COLUMN IF EXISTS retry_count;

-- 3. Restore exact pre-migration RLS policy on public.email_log (from 20261012_email_log.sql)
ALTER TABLE public.email_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "users_read_own_email_logs" ON public.email_log;
DROP POLICY IF EXISTS "admin_all_email_log" ON public.email_log;
DROP POLICY IF EXISTS "admin_all" ON public.email_log;
CREATE POLICY "admin_all" ON public.email_log
  FOR ALL TO authenticated
  USING (public.get_current_user_role() = 'ADMIN')
  WITH CHECK (public.get_current_user_role() = 'ADMIN');

-- 4. Back up and drop newly created tables ONLY after preserving any data they hold
DO $$
DECLARE
  v_count BIGINT := 0;
BEGIN
  IF to_regclass('public.domain_events') IS NOT NULL THEN
    SELECT COUNT(*) INTO v_count FROM public.domain_events;
    IF v_count > 0 THEN
      CREATE TABLE IF NOT EXISTS public.domain_events_rollback_backup_20261222 AS
      SELECT * FROM public.domain_events;
    END IF;
    IF to_regclass('public.domain_events_rollback_backup_20261222') IS NOT NULL THEN
      ALTER TABLE public.domain_events_rollback_backup_20261222 ENABLE ROW LEVEL SECURITY;
      REVOKE ALL ON TABLE public.domain_events_rollback_backup_20261222 FROM PUBLIC, anon, authenticated;
    END IF;
    DROP TABLE public.domain_events;
  END IF;

  IF to_regclass('public.email_unsubscribes') IS NOT NULL THEN
    SELECT COUNT(*) INTO v_count FROM public.email_unsubscribes;
    IF v_count > 0 THEN
      CREATE TABLE IF NOT EXISTS public.email_unsubscribes_rollback_backup_20261222 AS
      SELECT * FROM public.email_unsubscribes;
    END IF;
    IF to_regclass('public.email_unsubscribes_rollback_backup_20261222') IS NOT NULL THEN
      ALTER TABLE public.email_unsubscribes_rollback_backup_20261222 ENABLE ROW LEVEL SECURITY;
      REVOKE ALL ON TABLE public.email_unsubscribes_rollback_backup_20261222 FROM PUBLIC, anon, authenticated;
    END IF;
    DROP TABLE public.email_unsubscribes;
  END IF;

  IF to_regclass('public.email_templates') IS NOT NULL THEN
    SELECT COUNT(*) INTO v_count FROM public.email_templates;
    IF v_count > 0 THEN
      CREATE TABLE IF NOT EXISTS public.email_templates_rollback_backup_20261222 AS
      SELECT * FROM public.email_templates;
    END IF;
    IF to_regclass('public.email_templates_rollback_backup_20261222') IS NOT NULL THEN
      ALTER TABLE public.email_templates_rollback_backup_20261222 ENABLE ROW LEVEL SECURITY;
      REVOKE ALL ON TABLE public.email_templates_rollback_backup_20261222 FROM PUBLIC, anon, authenticated;
    END IF;
    DROP TABLE public.email_templates;
  END IF;
END $$;

COMMIT;
