-- Strictly additive migration: Admin-approved password reset requests
-- Safe to re-run (idempotent). Zero drops, zero alterations to existing tables.

CREATE TABLE IF NOT EXISTS public.password_reset_requests (
  id text PRIMARY KEY,
  user_id text NOT NULL,
  role text NOT NULL CHECK (role IN ('TEACHER', 'PARENT', 'STUDENT')),
  user_code text,
  full_name text NOT NULL,
  email text NOT NULL,
  reason text,
  status text NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING', 'APPROVED', 'REJECTED', 'COMPLETED')),
  reviewed_by text,
  reviewed_at timestamptz,
  rejection_reason text,
  completed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- Allow at most one active PENDING request per user
CREATE UNIQUE INDEX IF NOT EXISTS password_reset_requests_one_pending_per_user
  ON public.password_reset_requests (user_id)
  WHERE status = 'PENDING';

CREATE INDEX IF NOT EXISTS password_reset_requests_status_created_idx
  ON public.password_reset_requests (status, created_at DESC);

ALTER TABLE public.password_reset_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.password_reset_requests FROM anon, authenticated;
