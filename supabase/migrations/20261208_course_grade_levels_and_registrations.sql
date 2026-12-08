-- ============================================================================
-- Migration: 20261208_course_grade_levels_and_registrations.sql
-- Goal:
-- 1. Add courses.grade_levels (TEXT[]) and backfill from existing metadata/age_group.
-- 2. Ensure course_enrollment_requests supports free course-level registration
--    (nullable slot_id, status PENDING/ACCEPTED/APPROVED/REJECTED, max 1 PENDING per student+course).
-- 3. Standardize primary admin/support email in institute_settings to tglbiz101@gmail.com.
-- Idempotent / safe to run multiple times.
-- ============================================================================

-- 1. Add courses.grade_levels column
ALTER TABLE public.courses
  ADD COLUMN IF NOT EXISTS grade_levels TEXT[] DEFAULT '{}'::TEXT[];

-- Backfill grade_levels from course_material->'grade_eligibility' JSON array when empty
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'courses' AND column_name = 'course_material'
  ) THEN
    EXECUTE $sql$
      UPDATE public.courses
      SET grade_levels = ARRAY(
        SELECT jsonb_array_elements_text((course_material::jsonb)->'grade_eligibility')
      )
      WHERE (grade_levels IS NULL OR array_length(grade_levels, 1) IS NULL)
        AND course_material IS NOT NULL
        AND course_material::text ~ '^\s*\{'
        AND jsonb_typeof((course_material::jsonb)->'grade_eligibility') = 'array';
    $sql$;
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'courses' AND column_name = 'age_group'
  ) THEN
    EXECUTE $sql$
      UPDATE public.courses
      SET grade_levels = string_to_array(regexp_replace(age_group, '\s*,\s*', ',', 'g'), ',')
      WHERE (grade_levels IS NULL OR array_length(grade_levels, 1) IS NULL)
        AND age_group IS NOT NULL
        AND btrim(age_group) <> '';
    $sql$;
  END IF;
END $$;

-- 2. Ensure course_enrollment_requests table exists & supports course-level requests (slot_id nullable)
CREATE TABLE IF NOT EXISTS public.course_enrollment_requests (
  id TEXT PRIMARY KEY,
  student_id TEXT NOT NULL,
  student_name TEXT,
  course_id TEXT NOT NULL,
  course_name TEXT,
  slot_id TEXT,
  slot_details TEXT,
  requested_plan TEXT DEFAULT 'COURSE_REGISTRATION',
  requested_hours INTEGER DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'PENDING',
  notes TEXT,
  reviewed_by TEXT,
  reviewed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc', now())
);

ALTER TABLE public.course_enrollment_requests
  ADD COLUMN IF NOT EXISTS requested_plan TEXT DEFAULT 'COURSE_REGISTRATION',
  ADD COLUMN IF NOT EXISTS requested_hours INTEGER DEFAULT 0,
  ADD COLUMN IF NOT EXISTS reviewed_by TEXT,
  ADD COLUMN IF NOT EXISTS reviewed_at TIMESTAMPTZ;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'course_enrollment_requests' AND column_name = 'slot_id' AND is_nullable = 'NO'
  ) THEN
    ALTER TABLE public.course_enrollment_requests ALTER COLUMN slot_id DROP NOT NULL;
  END IF;
END $$;

-- Allow unlimited re-requests after rejection, but max 1 PENDING request per (student_id, course_id)
CREATE UNIQUE INDEX IF NOT EXISTS uq_course_enrollment_pending_per_student
  ON public.course_enrollment_requests (student_id, course_id)
  WHERE UPPER(status) = 'PENDING';

CREATE INDEX IF NOT EXISTS idx_course_enrollment_requests_student
  ON public.course_enrollment_requests (student_id, course_id, status);

-- 3. Standardize admin/support email in institute_settings
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = 'public' AND table_name = 'institute_settings'
  ) THEN
    ALTER TABLE public.institute_settings
      ADD COLUMN IF NOT EXISTS support_email TEXT NOT NULL DEFAULT 'tglbiz101@gmail.com';

    IF EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'institute_settings' AND column_name = 'support_email'
    ) THEN
      EXECUTE $sql$
        ALTER TABLE public.institute_settings
          ALTER COLUMN support_email SET DEFAULT 'tglbiz101@gmail.com';
      $sql$;

      EXECUTE $sql$
        UPDATE public.institute_settings
        SET support_email = 'tglbiz101@gmail.com'
        WHERE support_email IS NULL
           OR btrim(support_email) = ''
           OR LOWER(support_email) IN (
             'admin@topgrade.edu',
             'admin@topgradelearning.com',
             'support@topgradelearning.com',
             'support@topgrade.edu',
             'billing@topgradelearning.com',
             'billing@topgrade.org',
             'accounts@topgradelearning.com'
           );
      $sql$;
    END IF;

    IF EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'institute_settings' AND column_name = 'zelle_email'
    ) THEN
      EXECUTE $sql$
        UPDATE public.institute_settings
        SET zelle_email = 'tglbiz101@gmail.com'
        WHERE LOWER(COALESCE(zelle_email, '')) IN (
          'admin@topgrade.edu',
          'admin@topgradelearning.com',
          'support@topgradelearning.com',
          'support@topgrade.edu',
          'billing@topgradelearning.com',
          'billing@topgrade.org',
          'accounts@topgradelearning.com'
        );
      $sql$;
    END IF;

    IF EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'institute_settings' AND column_name = 'admin_notification_emails'
    ) THEN
      EXECUTE $sql$
        ALTER TABLE public.institute_settings
          ALTER COLUMN admin_notification_emails SET DEFAULT ARRAY['tglbiz101@gmail.com'];
      $sql$;

      EXECUTE $sql$
        UPDATE public.institute_settings
        SET admin_notification_emails = ARRAY['tglbiz101@gmail.com']
        WHERE admin_notification_emails IS NULL
           OR cardinality(admin_notification_emails) = 0
           OR EXISTS (
             SELECT 1
             FROM unnest(admin_notification_emails) AS elem
             WHERE LOWER(elem) IN (
               'admin@topgrade.edu',
               'admin@topgradelearning.com',
               'support@topgradelearning.com',
               'support@topgrade.edu',
               'billing@topgradelearning.com',
               'billing@topgrade.org',
               'accounts@topgradelearning.com'
             )
           );
      $sql$;
    END IF;
  END IF;
END $$;
