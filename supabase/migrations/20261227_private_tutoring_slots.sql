-- Strictly additive migration: Private 1-on-1 tutoring support on public.schedules
-- Safe to re-run (idempotent). Zero drops, zero alterations to existing rows.

ALTER TABLE public.schedules
  ADD COLUMN IF NOT EXISTS session_type text NOT NULL DEFAULT 'GROUP'
    CHECK (session_type IN ('GROUP', 'PRIVATE'));

ALTER TABLE public.schedules
  ADD COLUMN IF NOT EXISTS assigned_student_id text;

ALTER TABLE public.schedules
  ADD COLUMN IF NOT EXISTS assigned_student_name text;

CREATE INDEX IF NOT EXISTS schedules_session_type_idx
  ON public.schedules (session_type);

CREATE INDEX IF NOT EXISTS schedules_assigned_student_idx
  ON public.schedules (assigned_student_id)
  WHERE assigned_student_id IS NOT NULL;
