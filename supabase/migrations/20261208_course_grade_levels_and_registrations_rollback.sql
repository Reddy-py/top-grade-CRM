-- ============================================================================
-- Rollback: 20261208_course_grade_levels_and_registrations_rollback.sql
-- ============================================================================

DROP INDEX IF EXISTS public.uq_course_enrollment_pending_per_student;
DROP INDEX IF EXISTS public.idx_course_enrollment_requests_student;

ALTER TABLE public.courses
  DROP COLUMN IF EXISTS grade_levels;
