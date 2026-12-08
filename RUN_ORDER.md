# TopGrade CRM Database Migration Run Order

This document specifies the exact migrations and their definitive execution order for fresh setups, resets (`npm run reset:supabase`), and live deployments.

---

## Complete Migration Run Order (Fresh Database & Reset Order)

For a fresh Supabase database or a schema reset (`npm run reset:supabase`), execute all **31 forward migrations** in the exact chronological order below (skipping `*_rollback.sql` files unless reverting a migration):

1. `supabase/migrations/20260812_rbac_setup.sql`
   - Baseline RBAC setup: core roles, permissions, initial profiles, students, teachers, courses, attendance, fees, teacher assignments.
2. `supabase/migrations/20260812_seed_test_accounts.sql`
   - Seeding helper and initial test roles.
3. `supabase/migrations/20260817_core_architecture.sql`
   - Native enum types, admissions, dossiers, leads, token wallets, token ledger.
4. `supabase/migrations/20260910_schedules_and_history.sql`
   - Early schedules, history, and lead interactions.
5. `supabase/migrations/20260914_exam_date_and_addresses.sql`
   - Student address extensions and exam dates.
6. `supabase/migrations/20261010_role_access_lockdown.sql`
   - Strict RLS lockdown: admin all, teachers own classes/roster, parents own children only, students self only.
7. `supabase/migrations/20261011_student_dossiers.sql`
   - Student dossiers table and RLS policies.
8. `supabase/migrations/20261012_email_log.sql`
   - Email dispatch log and audit trail.
9. `supabase/migrations/20261013_tokens_and_slot_claims.sql`
   - Lesson token balance tracking, token orders, and teacher open slot claims.
10. `supabase/migrations/20261014_attendance_records.sql`
    - Attendance roll-call records and daily status logging.
11. `supabase/migrations/20261015_schedules_and_single_store.sql`
    - Supabase as the single store of truth for schedules, roster mappings, and teacher availability.
12. `supabase/migrations/20261016_institute_settings.sql`
    - Singleton `institute_settings` table holding timezone, business contact, currency, and settings.
13. `supabase/migrations/20261017_hour_based_classes_and_enrollments.sql`
    - Hour-based and package course enrollments with claim-based automated expiry tracking.
14. `supabase/migrations/20261018_task4_students_teachers_courses_schedule.sql`
    - Centers and partner schools `locations` table, program types, course categories, and student notes.
15. `supabase/migrations/20261019_email_templates_and_automation.sql`
    - Seeded email templates for all 12 system events, retry tracking, email unsubscribes, and monthly progress notes.
16. `supabase/migrations/20261020_growth_engagement_and_referrals.sql`
    - Referral codes with privacy, referred student tracking, audience campaigns, and engagement sequences.
17. `supabase/migrations/20261021_task8b_hardening_and_password_change.sql`
    - Forced password change flag `must_change_password` on `public.profiles` for accounts provisioned with shared initial passwords.
18. `supabase/migrations/20261022_task15_client_changes_and_remove_referrals.sql`
    - Client changes: drop referrals completely, add course duration & rate columns, btree_gist exclusion constraints for teacher and room collisions, trigger for student collision prevention, performance indexes.
19. `supabase/migrations/20261025_task16_zelle_payment_reconciliation.sql`
    - Zelle automated and manual payment reconciliation with receipts and token credit.
20. `supabase/migrations/20261025_task16b_dual_payments_stripe_and_zelle.sql`
    - Dual payment methods: Stripe hosted card checkout and Zelle reconciliation.
21. `supabase/migrations/20261026_task17_final_role_rules_schedules_security.sql`
    - TASK 17 Database Guarantees: Unique lower(email) index on profiles, student_parents table, sibling uniqueness trigger, institute_settings self_enrollment_mode, course fee structure audit, and server-side user_sessions.
22. `supabase/migrations/20261112_attendance_functions.sql`
    - Attendance RPC and helper functions for atomic roll-call recording.
23. `supabase/migrations/20261112_cancellation_functions.sql`
    - Slot and session cancellation helper functions (0 token deductions on cancellation).
24. `supabase/migrations/20261112_unified_token_architecture.sql`
    - Unified token wallet, ledger, and order constraints for 1 token = 1 hour accounting.
25. `supabase/migrations/20261114_task19_single_source_of_truth.sql`
    - TASK 19 Single Source of Truth: Canonical `schedules`, `student_enrollments`, `token_wallets`, `token_ledger`, and `attendance`. Drops deprecated duplicate tables (`schedule_slots`, `schedule_students`, `bookings`, `hour_wallets`, `hour_ledger`). Adds `domain_events` transactional outbox table and `reconcile_token_ledger()` verification function. (Rollback: `20261114_task19_single_source_of_truth_rollback.sql`).
26. `supabase/migrations/20261119_task21_client_fixes_fees_zelle.sql`
    - TASK 21 Client Meeting Fixes, Fee Dues with Automatic Reminders, and Zelle Payments: Deployment parity tables (`courses.updated_at`, `schedules`, `daily_job_claims`, `student_enrollments.starts_on`), duplicate guarantees (`profiles.lower(email)` and `student_parents`), 1-to-1 `student_exam_dates`, and `fee_dues` with `fee_due_claims` and Zelle configuration in `institute_settings`. (Rollback: `20261119_task21_client_fixes_fees_zelle_rollback.sql`).
27. `supabase/migrations/20261120_task22_automated_zelle_and_admissions.sql`
    - TASK 22 Automated Zelle payments, low-hours & payment reminders, admissions automations, one payable object (`payment_requests`), `payer_aliases`, `bank_transactions`, `automation_previews`, `automation_claims`, `low_hours_crossings`, `trial_bookings`, and `waitlist_entries`. (Rollback: `20261120_task22_automated_zelle_and_admissions_rollback.sql`).
28. `supabase/migrations/20261123_token_wallets_and_apply_fix.sql`
    - Token wallet & `token_apply` concurrency/balance synchronization fixes.
29. `supabase/migrations/20261126_default_one_dollar_continuous_courses.sql`
    - Defaults course `hourly_rate` to `$1.00/hr` (1 token = $1/hr) and `duration` to `'Continuous (No End Date)'`; backfills `token_wallets` from `token_ledger`.
30. `supabase/migrations/20261126_exact_36_courses_and_parents.sql`
    - Seeds/reconciles the canonical 36 courses (`TGC###`) and `public.parents` directory records (`TGP###`) with `student_course_balance` view compatibility.
31. `supabase/migrations/20261126_sequential_ids_and_cleanup.sql`
    - Drops `campaigns`, `*_legacy*`, `attendance_logs`, and `schedule_students`; purges synthetic dummy student rows; normalizes sequential IDs (`TGST001`, `TGT001`, `TGC001`, `TGSC001`).

---

## Verification Check Query

To verify that all tables and columns are properly configured after running all 31 forward migrations:

```sql
SELECT
    to_regclass('public.profiles') IS NOT NULL AS profiles_exists,
    to_regclass('public.courses') IS NOT NULL AS courses_exists,
    to_regclass('public.teachers') IS NOT NULL AS teachers_exists,
    to_regclass('public.students') IS NOT NULL AS students_exists,
    to_regclass('public.schedules') IS NOT NULL AS schedules_exists,
    to_regclass('public.locations') IS NOT NULL AS locations_exists,
    to_regclass('public.institute_settings') IS NOT NULL AS settings_exists,
    to_regclass('public.student_enrollments') IS NOT NULL AS enrollments_exists,
    to_regclass('public.email_templates') IS NOT NULL AS templates_exists,
    to_regclass('public.referral_codes') IS NULL AS referrals_dropped,
    EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'courses'
          AND column_name = 'duration_months'
    ) AS course_duration_months_exists,
    EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'profiles'
          AND column_name = 'must_change_password'
    ) AS must_change_password_column_exists;
```

**Expected Result**: All boolean columns return `true`.
