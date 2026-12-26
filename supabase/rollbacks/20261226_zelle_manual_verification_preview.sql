-- =============================================================================
-- TOPGRADE CRM — SELECT-ONLY Preview Queries for Zelle Payment Restructuring
-- Date: 2026-12-26
-- Strictly read-only. Safe to execute in Supabase SQL Editor.
-- =============================================================================

-- 1. Inspect current columns & types on public.token_orders
SELECT column_name, data_type, is_nullable, column_default
FROM information_schema.columns
WHERE table_schema = 'public' AND table_name = 'token_orders'
ORDER BY ordinal_position;

-- 2. Check existing CHECK constraints on public.token_orders (especially status check)
SELECT conname, pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid = 'public.token_orders'::regclass
  AND contype = 'c';

-- 3. Summarize existing token_orders by status & provider (no PII)
SELECT status, provider, currency, count(*) AS order_count, sum(amount_total) AS total_usd
FROM public.token_orders
GROUP BY status, provider, currency
ORDER BY order_count DESC;

-- 4. Verify zero duplicate (reason, ref) rows exist before creating unique index on token_ledger
SELECT reason, ref, count(*) AS duplicate_count
FROM public.token_ledger
WHERE reason IS NOT NULL AND ref IS NOT NULL
GROUP BY reason, ref
HAVING count(*) > 1;

-- 5. Inspect current token_wallets totals (verify untouched before/after migration)
SELECT count(*) AS wallet_rows, sum(balance) AS total_balance, sum(total_purchased) AS total_purchased, sum(total_used) AS total_used
FROM public.token_wallets;

-- 6. Inspect current institute_settings payment columns (no secrets)
SELECT column_name, data_type
FROM information_schema.columns
WHERE table_schema = 'public' AND table_name = 'institute_settings'
ORDER BY ordinal_position;

-- 7. Check if bank_transactions already exists
SELECT to_regclass('public.bank_transactions') AS bank_transactions_table;
