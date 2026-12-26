-- =============================================================================
-- TOPGRADE CRM — Additive Zelle Manual Verification Migration (DO NOT AUTO-RUN)
-- Date: 2026-12-26
-- Target: Live Supabase public schema (zznzmzwiewsnmykcbcni)
--
-- SAFETY GUARANTEES:
--   * Strictly ADDITIVE (ADD COLUMN IF NOT EXISTS, CREATE TABLE IF NOT EXISTS,
--     CREATE UNIQUE INDEX IF NOT EXISTS).
--   * Zero DROP TABLE / DROP COLUMN / DELETE / TRUNCATE / type conversions.
--   * Does NOT modify existing token_wallets balances or historical orders.
--   * Does NOT create Stripe-only tables (stripe_processed_events omitted).
--   * Preserves all historical Stripe columns if they already exist.
--   * Enables RLS on any newly created table and revokes anon/authenticated access.
--
-- REVIEW & RUN supabase/rollbacks/20261226_zelle_manual_verification_preview.sql
-- FIRST before executing this file in Supabase SQL Editor.
-- =============================================================================

BEGIN;

-- 1. Extend public.token_orders with minimal columns required for Zelle manual verification
ALTER TABLE public.token_orders
  ADD COLUMN IF NOT EXISTS reference_code text,
  ADD COLUMN IF NOT EXISTS plan text NOT NULL DEFAULT 'HOURS',
  ADD COLUMN IF NOT EXISTS expires_at timestamptz,
  ADD COLUMN IF NOT EXISTS bank_transaction_id text,
  ADD COLUMN IF NOT EXISTS confirmed_by text,
  ADD COLUMN IF NOT EXISTS confirmed_at timestamptz,
  ADD COLUMN IF NOT EXISTS amount_received numeric(12, 2),
  ADD COLUMN IF NOT EXISTS mismatch_note text;

-- Unique reference code for non-null Zelle memo codes (never alters existing null rows)
CREATE UNIQUE INDEX IF NOT EXISTS idx_token_orders_reference_code_unique
  ON public.token_orders (reference_code)
  WHERE reference_code IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_token_orders_status_provider
  ON public.token_orders (status, provider);

-- 2. Extend public.institute_settings for Zelle display & toggles (no changes to existing values)
ALTER TABLE public.institute_settings
  ADD COLUMN IF NOT EXISTS zelle_display_name text,
  ADD COLUMN IF NOT EXISTS zelle_tag text,
  ADD COLUMN IF NOT EXISTS payment_instructions_note text,
  ADD COLUMN IF NOT EXISTS zelle_enabled boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS card_enabled boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS pending_order_expiry_days integer NOT NULL DEFAULT 7,
  ADD COLUMN IF NOT EXISTS auto_confirm_strong_matches boolean NOT NULL DEFAULT false;

-- 3. Optional bank_transactions table for future manual CSV import (service-role only)
--    CSV import remains disabled in code unless ENABLE_BANK_CSV_IMPORT=true.
CREATE TABLE IF NOT EXISTS public.bank_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bank_tx_id text,
  transaction_date date NOT NULL,
  amount numeric(12, 2) NOT NULL CHECK (amount > 0),
  sender_name text NOT NULL DEFAULT '',
  memo text NOT NULL DEFAULT '',
  row_hash text NOT NULL UNIQUE,
  status text NOT NULL DEFAULT 'UNMATCHED'
    CHECK (status IN ('UNMATCHED', 'MATCHED', 'MANUAL_MATCHED', 'IGNORED')),
  matched_order_id uuid REFERENCES public.token_orders(id) ON DELETE SET NULL,
  matched_at timestamptz,
  matched_by text,
  is_manual boolean NOT NULL DEFAULT true,
  raw_data jsonb,
  imported_at timestamptz NOT NULL DEFAULT now(),
  imported_by text
);

ALTER TABLE public.bank_transactions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.bank_transactions FROM anon, authenticated;

-- 4. Token-credit idempotency guard on public.token_ledger
--    Prevents duplicate (reason, ref) credits across concurrent retries/confirmations.
--    Only applies to rows where both reason and ref are non-null.
CREATE UNIQUE INDEX IF NOT EXISTS idx_token_ledger_reason_ref_unique
  ON public.token_ledger (reason, ref)
  WHERE reason IS NOT NULL AND ref IS NOT NULL;

COMMIT;

-- =============================================================================
-- NOTE ON HISTORICAL STATUS VALUES:
-- Existing live rows in public.token_orders may have status='PENDING' (created
-- under legacy check constraint). This migration intentionally does NOT alter
-- or delete those historical rows.
--
-- If public.token_orders currently enforces token_orders_status_check without
-- 'PENDING_PAYMENT' or 'PARTIAL', run the SELECT check in the preview file first
-- and only update the CHECK constraint after confirming existing distinct statuses.
-- =============================================================================
