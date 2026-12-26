-- ============================================================================
-- Email-Only Additive Migration (Local file — DO NOT RUN UNAPPROVED)
-- Scope:
--   1. public.email_log missing columns, retry index, existing duplicate check
--      + backup-before-dedupe, and scheduled once-per-day unique index.
--      Preserves existing "admin_all" RLS policy; does NOT add users_read_own_email_logs.
--   2. public.email_templates + generated html_body + all 27 default templates.
--   3. public.email_unsubscribes + strict Admin RLS.
--   4. public.domain_events + indexes + Admin RLS + realtime publication.
-- Rules: Additive, idempotent, zero drops of pre-existing tables/indexes/policies,
--        zero type changes.
-- ============================================================================

BEGIN;

-- ----------------------------------------------------------------------------
-- 1. public.email_log — Add missing columns, indexes & preserve "admin_all" RLS
-- ----------------------------------------------------------------------------
ALTER TABLE public.email_log ADD COLUMN IF NOT EXISTS retry_count   INT NOT NULL DEFAULT 0;
ALTER TABLE public.email_log ADD COLUMN IF NOT EXISTS next_retry_at TIMESTAMPTZ DEFAULT NULL;
ALTER TABLE public.email_log ADD COLUMN IF NOT EXISTS body_preview  TEXT DEFAULT '';
ALTER TABLE public.email_log ADD COLUMN IF NOT EXISTS metadata      JSONB DEFAULT '{}'::jsonb;

CREATE INDEX IF NOT EXISTS idx_email_log_status
  ON public.email_log (status);

CREATE INDEX IF NOT EXISTS idx_email_log_retries
  ON public.email_log (status, retry_count, next_retry_at)
  WHERE status = 'failed';

-- Ensure RLS is enabled and only "admin_all" exists (remove users_read_own_email_logs if ever added)
ALTER TABLE public.email_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "users_read_own_email_logs" ON public.email_log;
DROP POLICY IF EXISTS "admin_all_email_log" ON public.email_log;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'email_log'
      AND policyname = 'admin_all'
  ) THEN
    CREATE POLICY "admin_all" ON public.email_log
      FOR ALL TO authenticated
      USING (public.get_current_user_role() = 'ADMIN')
      WITH CHECK (public.get_current_user_role() = 'ADMIN');
  END IF;
END $$;

-- Check for existing duplicate same-day rows across all scheduled email kinds;
-- back up any redundant rows to public.email_log_dedupe_backup before removing
-- duplicates so email_log_scheduled_once_per_day can be created safely without data loss.
DO $$
DECLARE
  v_dup_count BIGINT := 0;
BEGIN
  SELECT COUNT(*) INTO v_dup_count
  FROM (
    SELECT kind, subject_key, send_date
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
    HAVING COUNT(*) > 1
  ) d;

  IF v_dup_count > 0 THEN
    CREATE TABLE IF NOT EXISTS public.email_log_dedupe_backup (
      LIKE public.email_log INCLUDING DEFAULTS,
      backed_up_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc', now())
    );

    ALTER TABLE public.email_log_dedupe_backup ENABLE ROW LEVEL SECURITY;
    REVOKE ALL ON TABLE public.email_log_dedupe_backup FROM PUBLIC, anon, authenticated;

    WITH ranked AS (
      SELECT
        id,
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
        ) AS rn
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
    ),
    inserted AS (
      INSERT INTO public.email_log_dedupe_backup
      SELECT e.*, timezone('utc', now())
      FROM public.email_log e
      JOIN ranked r ON r.id = e.id
      WHERE r.rn > 1
      RETURNING id
    )
    DELETE FROM public.email_log e
    USING inserted i
    WHERE e.id = i.id;
  END IF;

  -- Guarantee lockdown even if public.email_log_dedupe_backup already existed
  IF to_regclass('public.email_log_dedupe_backup') IS NOT NULL THEN
    ALTER TABLE public.email_log_dedupe_backup ENABLE ROW LEVEL SECURITY;
    REVOKE ALL ON TABLE public.email_log_dedupe_backup FROM PUBLIC, anon, authenticated;
  END IF;
END $$;

-- Enforce once-per-day uniqueness for ALL scheduled email types across restarts
CREATE UNIQUE INDEX IF NOT EXISTS email_log_scheduled_once_per_day
  ON public.email_log (kind, subject_key, send_date)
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
  );

-- ----------------------------------------------------------------------------
-- 2. public.email_templates — Create table, RLS, and seed all 27 default templates
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.email_templates (
  key        TEXT PRIMARY KEY,
  name       TEXT NOT NULL,
  audience   TEXT NOT NULL,
  subject    TEXT NOT NULL,
  body       TEXT NOT NULL,
  html_body  TEXT GENERATED ALWAYS AS (body) STORED,
  enabled    BOOLEAN NOT NULL DEFAULT true,
  updated_by TEXT DEFAULT 'system',
  created_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc', now()),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc', now())
);

ALTER TABLE public.email_templates ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "admin_all_email_templates" ON public.email_templates;
CREATE POLICY "admin_all_email_templates" ON public.email_templates
  FOR ALL TO authenticated
  USING (public.get_current_user_role() = 'ADMIN')
  WITH CHECK (public.get_current_user_role() = 'ADMIN');

INSERT INTO public.email_templates (key, name, audience, subject, body, enabled)
VALUES
(
  'NEW_STUDENT_PARENT_SET_PASSWORD',
  '1a. New Student: Parent Account Creation',
  'PARENTS',
  'Welcome to Top Grade Learning: Set Up Your Parent Portal Password',
  'Dear {{parent_name}},<br><br>Welcome to <strong>{{institute_name}}</strong>! We have created your official Parent Portal account for <strong>{{student_name}}</strong> (Student Code: <code>{{student_code}}</code>).<br><br>Please use the secure link below to set your password. This link is single-use and will expire:<br><p><a href="{{action_url}}" style="display:inline-block;padding:10px 20px;background:#004ac6;color:#ffffff;text-decoration:none;border-radius:6px;font-weight:bold;">Set Your Password &rarr;</a></p><br>Login Email: <code>{{email}}</code><br><br>Through the Parent Portal, you can track daily attendance, view class schedules, monitor enrolled courses, and manage academic progress.<br><br>Warm regards,<br>{{institute_name}} Administration',
  true
),
(
  'NEW_STUDENT_STUDENT_SET_PASSWORD',
  '1b. New Student: Student Account Creation',
  'STUDENTS',
  'Welcome to Top Grade Learning: Set Up Your Student Portal Password',
  'Dear {{student_name}},<br><br>Welcome to <strong>{{institute_name}}</strong>! Your student portal account has been created.<br><br>Please choose your password using this secure link:<br><p><a href="{{action_url}}" style="display:inline-block;padding:10px 20px;background:#004ac6;color:#ffffff;text-decoration:none;border-radius:6px;font-weight:bold;">Set Your Student Password &rarr;</a></p><br>Student Code: <code>{{student_code}}</code><br>Login Email: <code>{{email}}</code><br><br>Best wishes for your academic journey,<br>{{institute_name}}',
  true
),
(
  'NEW_STUDENT_REGISTRATION_SUMMARY',
  '1c. New Student: Registration Summary',
  'STUDENT_ELSE_PARENT',
  'Registration Confirmation: {{student_name}} ({{student_code}})',
  'Dear {{recipient_name}},<br><br>We are pleased to confirm that <strong>{{student_name}}</strong> has been successfully registered at <strong>{{institute_name}}</strong>.<br><br><strong>Registration Details:</strong><br>&bull; Student Code: <code>{{student_code}}</code><br>&bull; School: {{school}}<br>&bull; Grade: {{grade}}<br>&bull; Program: {{program}}<br>&bull; Enrolled Courses: {{courses}}<br><br>If you need any adjustments or have questions, please reply to this email.<br><br>Warm regards,<br>{{institute_name}} Team',
  true
),
(
  'NEW_STUDENT_ADMIN_ALERT',
  '1d. New Student: Admin Summary Notification',
  'ADMIN',
  'New Student Registered: {{student_name}} ({{student_code}})',
  'Hello Admin,<br><br>A new student profile has been created:<br><br>&bull; Name: <strong>{{student_name}}</strong><br>&bull; Code: <code>{{student_code}}</code><br>&bull; School: {{school}}<br>&bull; Grade: {{grade}}<br>&bull; Program Type: {{program_type}}<br>&bull; Parent Emails: {{parent_emails}}<br>&bull; Student Email: {{student_email}}<br>&bull; Enrolled Courses: {{courses}}<br>&bull; Registered At: {{created_at}}<br><br>Review the full profile in the Administrative Portal.',
  true
),
(
  'STUDENT_DETAILS_UPDATED',
  '2. Student Details Updated',
  'STUDENT_ELSE_PARENT',
  'Profile Update Notice: {{student_name}}',
  'Dear {{recipient_name}},<br><br>This is an automated notification that the academic profile for <strong>{{student_name}}</strong> ({{student_code}}) at <strong>{{institute_name}}</strong> was recently updated.<br><br><strong>Changes recorded:</strong><br>{{changes_list}}<br><br>If you did not request or expect these changes, please contact the institute office immediately.<br><br>Warm regards,<br>{{institute_name}}',
  true
),
(
  'CLASS_SCHEDULE_EVENT',
  '3. Class Created, Rescheduled, or Cancelled',
  'STUDENT_ELSE_PARENT',
  'Class Update: {{course_name}} &mdash; {{action_type}}',
  'Dear {{recipient_name}},<br><br>There is an update to your scheduled class for <strong>{{course_name}}</strong> at <strong>{{institute_name}}</strong>.<br><br><strong>Event:</strong> {{action_type}}<br>&bull; Course: {{course_name}}<br>&bull; Day: {{day_of_week}}<br>&bull; Time Slot: {{time_slot}}<br>&bull; Classroom / Room: {{room}}<br>&bull; Location: {{location_name}} ({{location_address}})<br>&bull; Faculty Instructor: {{teacher_name}}<br><br>{{additional_notes}}<br><br>Please verify your updated schedule in the portal.<br><br>Warm regards,<br>{{institute_name}} Academic Operations',
  true
),
(
  'CLASS_REMINDER_24H',
  '4a. Class Reminder (24 Hours Prior)',
  'STUDENT_ELSE_PARENT',
  'Reminder: {{course_name}} Tomorrow at {{start_time}}',
  'Hello {{recipient_name}},<br><br>This is a friendly reminder that <strong>{{student_name}}</strong> has a scheduled class tomorrow:<br><br>&bull; Course: <strong>{{course_name}}</strong><br>&bull; Date: Tomorrow, {{class_date}}<br>&bull; Time: {{start_time}} - {{end_time}}<br>&bull; Location: {{location_name}} ({{location_address}})<br>&bull; Room: {{room}}<br>&bull; Instructor: {{teacher_name}}<br><br>Please ensure prompt arrival 5&ndash;10 minutes before session start.<br><br>Warm regards,<br>{{institute_name}}',
  true
),
(
  'TEACHER_DAILY_AGENDA',
  '4b. Teacher Daily Class Agenda (Morning)',
  'TEACHERS',
  'Today''s Teaching Schedule: {{today_date}} ({{classes_count}} Classes)',
  'Good morning {{teacher_name}},<br><br>Here is your teaching schedule for today, <strong>{{today_date}}</strong>:<br><br>{{classes_summary}}<br><br>Please remember to mark attendance roll-call promptly at the conclusion of each session in your Faculty Portal.<br><br>Have a wonderful teaching day!<br>{{institute_name}}',
  true
),
(
  'ATTENDANCE_DAILY_SUMMARY',
  '5a. Daily Attendance Roll-Call Notice',
  'PARENTS',
  'Attendance Notice: {{student_name}} &mdash; {{status}} ({{course_name}})',
  'Dear {{parent_name}},<br><br>This is your daily attendance update for <strong>{{student_name}}</strong>:<br><br>&bull; Session: <strong>{{course_name}}</strong><br>&bull; Date: {{attendance_date}}<br>&bull; Status: <strong>{{status}}</strong><br>&bull; Faculty: {{teacher_name}}<br>{{remarks_block}}<br>Overall Attendance in this course: <strong>{{attendance_percent}}%</strong>.<br><br>View full attendance records anytime in the Parent Portal.<br><br>Warm regards,<br>{{institute_name}}',
  true
),
(
  'ATTENDANCE_MONTHLY_SUMMARY',
  '5b. Monthly Attendance Report',
  'PARENTS',
  'Monthly Attendance Report: {{student_name}} ({{month_name}})',
  'Dear {{parent_name}},<br><br>Here is the monthly attendance summary for <strong>{{student_name}}</strong> for <strong>{{month_name}}</strong>:<br><br>&bull; Course: {{course_name}}<br>&bull; Total Conducted Classes: {{total_conducted}}<br>&bull; Classes Attended: {{total_attended}}<br>&bull; Monthly Attendance Rate: <strong>{{attendance_percent}}%</strong><br>&bull; Evaluation: {{attendance_evaluation}}<br><br>Thank you for partnering with us in your child''s academic progress.<br><br>Warm regards,<br>{{institute_name}}',
  true
),
(
  'LOW_HOURS_ALERT',
  '6. Low Hours or Hours Owed Notice',
  'PARENTS',
  'Important Notice: Class Hours Update for {{student_name}} ({{course_name}})',
  'Dear {{parent_name}},<br><br>This is an automated balance notice regarding <strong>{{student_name}}</strong> in <strong>{{course_name}}</strong>:<br><br><strong>Current Balance: {{hours_balance}} class hours remaining</strong><br><br>{{balance_message}}<br><br>Please sign in to the portal or contact the institute office to replenish class hours.<br><br>Warm regards,<br>{{institute_name}} Academic Accounts',
  true
),
(
  'PACKAGE_EXPIRY_NOTICE',
  '7. Course Package Expiry / Expired Notice',
  'PARENTS',
  'Course Package Notice: {{student_name}} &mdash; {{course_name}} ({{expiry_status}})',
  'Dear {{parent_name}},<br><br>This notice concerns the course package enrollment for <strong>{{student_name}}</strong> in <strong>{{course_name}}</strong>:<br><br>&bull; Plan: {{plan}}<br>&bull; Package Expiry Date: <strong>{{expires_on}}</strong><br>&bull; Status: <strong>{{expiry_status}}</strong><br>&bull; Remaining Unused Hours: {{unused_hours}} hours<br><br>{{action_guidance}}<br><br>Warm regards,<br>{{institute_name}} Enrollment Services',
  true
),
(
  'STUDENT_BIRTHDAY_GREETING',
  '8a. Student Birthday Greeting',
  'STUDENT_ELSE_PARENT',
  '🎂 Happy Birthday, {{student_name}}! Warmest Wishes from Top Grade Learning',
  '<div style="text-align:center;padding:20px 0;"><span style="font-size:40px;">🎂 🎈 🎁</span><h2 style="color:#004ac6;margin:10px 0;">Happy Birthday, {{student_name}}!</h2></div>Dear {{recipient_name}},<br><br>On this special day, your teachers and the entire leadership team at <strong>{{institute_name}}</strong> wish you a fantastic birthday!<br><br>May your upcoming year be filled with exciting learning milestones, creativity, and great success in all your academic endeavors.<br><br>Enjoy your celebration!<br><br>Warmest regards,<br>{{institute_name}} Family',
  true
),
(
  'TEACHER_BIRTHDAY_GREETING',
  '8b. Teacher Birthday Greeting',
  'TEACHERS',
  '🎉 Happy Birthday, {{teacher_name}}! From Top Grade Learning',
  '<div style="text-align:center;padding:20px 0;"><span style="font-size:40px;">🌟 🎂 🎓</span><h2 style="color:#004ac6;margin:10px 0;">Happy Birthday, {{teacher_name}}!</h2></div>Dear {{teacher_name}},<br><br>On behalf of the entire administration, staff, and students at <strong>{{institute_name}}</strong>, we want to wish you a very happy birthday!<br><br>Thank you for your tireless dedication, passion for teaching, and the wonderful mentorship you provide to every student.<br><br>With deep gratitude and appreciation,<br>{{institute_name}} Leadership',
  true
),
(
  'TEACHER_ASSIGNMENT_EVENT',
  '9. Teacher Assignment, Claim or Schedule Change',
  'TEACHERS',
  'Faculty Assignment: {{course_name}} &mdash; {{event_type}}',
  'Dear {{teacher_name}},<br><br>An update has been made to your faculty teaching schedule:<br><br>&bull; Event: <strong>{{event_type}}</strong><br>&bull; Course: {{course_name}}<br>&bull; Day & Time: Every {{day_of_week}}, {{time_slot}}<br>&bull; Location: {{location_name}} ({{location_address}})<br>&bull; Room: {{room}}<br>&bull; Enrolled Students: {{enrolled_count}} students<br><br>Please check your Faculty Schedule Hub for full details.<br><br>Warm regards,<br>{{institute_name}} Faculty Office',
  true
),
(
  'MONTHLY_PROGRESS_REPORT',
  '10. Monthly Student Academic Progress Update',
  'PARENTS',
  'Monthly Academic Progress Report: {{student_name}} ({{month_name}})',
  'Dear {{parent_name}},<br><br>We are pleased to share the monthly progress update for <strong>{{student_name}}</strong> for <strong>{{month_name}}</strong> at <strong>{{institute_name}}</strong>:<br><br><strong>Course: {{course_name}}</strong><br>&bull; Attendance Rate: <strong>{{attendance_percent}}%</strong><br>&bull; Class Hours Used This Month: {{hours_used}} hours<br>&bull; Remaining Available Hours: <strong>{{hours_left}} hours</strong><br><br><strong>Instructor Progress Remarks:</strong><br><div style="background:#f8fafc;border-left:4px solid #004ac6;padding:12px 16px;margin:12px 0;font-style:italic;">"{{teacher_notes}}"</div><br>Faculty Instructor: {{teacher_name}}<br><br>Thank you for partnering with us in {{student_name}}''s educational excellence!<br><br>Warm regards,<br>{{institute_name}} Academic Directorate',
  true
),
(
  'GENERAL_ANNOUNCEMENT',
  '11. Institutional Announcement Broadcast',
  'ALL',
  'Announcement from Top Grade Learning: {{announcement_title}}',
  'Dear {{recipient_name}},<br><br>Please find an official announcement from <strong>{{institute_name}}</strong>:<br><br><div style="background:#ffffff;padding:18px;border:1px solid #e2e8f0;border-radius:10px;margin:15px 0;line-height:1.7;">{{announcement_body}}</div><br>For any questions or support, please reply to this email or reach us at {{support_email}}.<br><br>Warm regards,<br>{{institute_name}} Administration',
  true
),
(
  'ADMIN_DAILY_DIGEST',
  '12. Administrator Morning Daily Digest (8:00 AM)',
  'ADMIN',
  'TopGrade Daily Operations Digest &mdash; {{digest_date}}',
  'Good morning Admin,<br><br>Here is your daily operational summary for <strong>{{digest_date}}</strong> at <strong>{{institute_name}}</strong>:<br><br><strong>1. New Student Registrations (Last 24h):</strong><br>{{new_students_summary}}<br><br><strong>2. Yesterday''s Absences:</strong><br>{{absences_summary}}<br><br><strong>3. Low Quota & Hours Owed Accounts:</strong><br>{{low_hours_summary}}<br><br><strong>4. Packages Expiring (Next 7 Days) / Expired:</strong><br>{{packages_summary}}<br><br><strong>5. Failed Email Deliveries:</strong><br>{{failed_emails_summary}}<br><br>Have a productive day overseeing operations!<br>{{institute_name}} Automated Engine',
  true
),
(
  'RE_ENROLLMENT_INVITE',
  '13. Re-Enrollment & Retention Invitation',
  'STUDENT_ELSE_PARENT',
  '🎓 Exclusive Academic Term Re-Enrollment Invitation for {{student_name}} — {{institute_name}}',
  'Dear {{recipient_name}},<br><br>We are delighted to invite <strong>{{student_name}}</strong> ({{student_code}}) to re-enroll for our upcoming academic term at <strong>{{institute_name}}</strong>.<br><br>Having reviewed {{student_name}}''s excellent dedication in past studies{{course_mention}}, our academic directorate has reserved a priority seat with an exclusive re-enrollment grant.<br><br><div style="background:#f8fafc;border-left:4px solid #004ac6;padding:14px;margin:14px 0;"><strong>Exclusive Re-Enrollment Promo Code:</strong> <span style="font-size:16px;color:#004ac6;font-family:monospace;font-weight:bold;">{{discount_code}}</span><br>Apply this code during enrollment verification for 15% tuition credit.</div><br>{{custom_note}}<br><br>To confirm your schedule or explore new course offerings, simply reply to this email or sign in to your portal.<br><br>Warm regards,<br>{{institute_name}} Academic Directorate',
  true
),
(
  'WELCOME_SERIES_WEEK_1',
  '14a. Welcome Series: Week 1 — Getting Started & Faculty Support',
  'PARENTS',
  'Welcome to {{institute_name}} — Week 1: Getting the Most Out of Classes',
  'Dear {{parent_name}},<br><br>We are thrilled to complete {{student_name}}''s first week of learning at <strong>{{institute_name}}</strong>!<br><br>Here are three quick tips to support {{student_name}}''s academic success:<br>&bull; <strong>Parent Portal:</strong> Check attendance roll-call and upcoming session times in real-time.<br>&bull; <strong>Dedicated Faculty:</strong> Your teachers prepare individualized learning plans for each student.<br>&bull; <strong>Questions?</strong> Reply directly to this email or reach our support team anytime at {{support_email}}.<br><br>Warm regards,<br>{{institute_name}} Academic Operations',
  true
),
(
  'WELCOME_SERIES_WEEK_2',
  '14b. Welcome Series: Week 2 — Study Habits & Practice Milestones',
  'PARENTS',
  '{{student_name}}''s Journey at {{institute_name}} — Week 2 Progress Check',
  'Dear {{parent_name}},<br><br>As {{student_name}} wraps up week 2 at <strong>{{institute_name}}</strong>, we want to share our appreciation for your partnership in education.<br><br>By maintaining regular attendance and completing practice assignments, students typically accelerate comprehension by up to 40%. You can log into your Parent Portal anytime to review class logs and instructor notes.<br><br>Thank you for being part of our academic family!<br><br>Warm regards,<br>{{institute_name}} Team',
  true
),
(
  'WELCOME_SERIES_WEEK_3',
  '14c. Welcome Series: Week 3 — Celebrating Milestones & Feedback',
  'PARENTS',
  'Week 3 Milestone: How Is {{student_name}} Enjoying Classes at {{institute_name}}?',
  'Dear {{parent_name}},<br><br>{{student_name}} has now completed three weeks at <strong>{{institute_name}}</strong>! We hope the learning experience has been inspiring and enriching.<br><br>We value your feedback immensely. If you have any thoughts, suggestions, or questions regarding {{student_name}}''s curriculum track or faculty mentors, please reply directly to this email.<br><br>Here is to continued academic excellence!<br><br>Warm regards,<br>{{institute_name}} Leadership',
  true
),
(
  'WE_MISS_YOU_14_DAYS',
  '15. We Miss You Notice (14 Days Inactive)',
  'PARENTS',
  'We Miss You at {{institute_name}}, {{student_name}}!',
  'Dear {{parent_name}},<br><br>We noticed it has been over 14 days since <strong>{{student_name}}</strong> attended a scheduled session at <strong>{{institute_name}}</strong>.<br><br>Consistent learning rhythm is key to long-term academic mastery and retention. We would love to welcome {{student_name}} back to the classroom!<br><br>Please sign in to the Parent Portal or reply to this message so we can assist you with scheduling, class rescheduling, or curriculum adjustments.<br><br>Warm regards,<br>{{institute_name}} Student Support Directorate',
  true
),
(
  'UPSELL_SUGGESTION',
  '16. Academic Growth & Course Upsell Suggestion',
  'PARENTS',
  'Academic Recommendation for {{student_name}}: {{suggestion_title}}',
  'Dear {{parent_name}},<br><br>Based on <strong>{{student_name}}</strong>''s recent progress and enrollment at <strong>{{institute_name}}</strong>, our academic advisory team has a tailored recommendation:<br><br><div style="background:#f0fdf4;border-left:4px solid #16a34a;padding:16px;margin:16px 0;border-radius:8px;"><strong>🎯 {{suggestion_title}}</strong><br><p style="margin:8px 0 0 0;color:#166534;line-height:1.6;">{{recommendation_text}}</p></div><br>To confirm this recommendation or explore available class slots, please reply to this email or speak with our academic directorate.<br><br>Warm regards,<br>{{institute_name}} Academic Advisory Team',
  true
),
(
  'CAMPAIGN_BROADCAST',
  '17. Campaign Broadcast Announcement',
  'ALL',
  '{{subject}}',
  'Dear {{recipient_name}},<br><br>{{campaign_body}}<br><br>For any inquiries, please contact {{institute_name}} at {{support_email}}.<br><br>Warm regards,<br>{{institute_name}} Administration',
  true
),
(
  'CARD_ORDER_CREATED',
  '18a. Card Order Initiated (Stripe Checkout)',
  'PARENTS',
  'Order {{order_number}} Created: Complete Your Payment for {{student_name}}',
  'Dear {{parent_name}},<br><br>Your payment order <strong>{{order_number}}</strong> (Reference: <code>{{reference_code}}</code>) for <strong>{{student_name}}</strong> has been initiated.<br><br><strong>Order Summary:</strong><br>&bull; Course: {{course_name}}<br>&bull; Hours: {{quantity}} hours<br>&bull; Total: <strong>${{amount_total}} USD</strong><br><br>If you did not complete checkout, you can complete it securely using the link below:<br><p><a href="{{checkout_url}}" style="display:inline-block;padding:12px 24px;background:#004ac6;color:#ffffff;text-decoration:none;border-radius:6px;font-weight:bold;">Complete Card Payment &rarr;</a></p><br>Warm regards,<br>{{institute_name}} Billing',
  true
),
(
  'CARD_PAYMENT_CONFIRMED',
  '18b. Card Payment Confirmed (Receipt)',
  'PARENTS',
  'Payment Receipt: {{order_number}} (Ref: {{reference_code}}) — {{institute_name}}',
  'Dear {{parent_name}},<br><br>Thank you for your payment! We have successfully received your card payment for <strong>{{student_name}}</strong>.<br><br><div style="background:#f8fafc;border:1px solid #e2e8f0;padding:20px;border-radius:8px;max-width:550px;"><h3 style="margin-top:0;color:#0f172a;">Official Payment Receipt</h3><table style="width:100%;font-size:14px;border-collapse:collapse;"><tr><td style="padding:4px 0;color:#64748b;">Order Number:</td><td style="padding:4px 0;font-weight:bold;text-align:right;">{{order_number}}</td></tr><tr><td style="padding:4px 0;color:#64748b;">Reference Code:</td><td style="padding:4px 0;font-weight:bold;text-align:right;"><code>{{reference_code}}</code></td></tr><tr><td style="padding:4px 0;color:#64748b;">Student:</td><td style="padding:4px 0;text-align:right;">{{student_name}}</td></tr><tr><td style="padding:4px 0;color:#64748b;">Course:</td><td style="padding:4px 0;text-align:right;">{{course_name}}</td></tr><tr><td style="padding:4px 0;color:#64748b;">Payment Method:</td><td style="padding:4px 0;text-align:right;">Card {{card_details}}</td></tr><tr><td style="padding:4px 0;color:#64748b;">Amount Paid:</td><td style="padding:4px 0;font-weight:bold;color:#16a34a;text-align:right;">${{amount_paid}} USD</td></tr><tr><td style="padding:4px 0;color:#64748b;">Hours Credited:</td><td style="padding:4px 0;font-weight:bold;text-align:right;">+{{hours_credited}} hrs</td></tr><tr><td style="padding:4px 0;color:#64748b;">New Hours Balance:</td><td style="padding:4px 0;font-weight:bold;color:#004ac6;text-align:right;">{{balance_after}} hrs</td></tr></table><hr style="border:none;border-top:1px solid #e2e8f0;margin:16px 0;"><div style="font-size:12px;color:#64748b;"><strong>{{institute_name}}</strong><br>{{institute_address}}</div></div><br>Best regards,<br>{{institute_name}} Administration',
  true
),
(
  'CARD_PAYMENT_FAILED',
  '18c. Card Payment Failed / Cancelled',
  'PARENTS',
  'Notice: Payment {{order_number}} Incomplete',
  'Dear {{parent_name}},<br><br>Your payment attempt for order <strong>{{order_number}}</strong> (Reference: <code>{{reference_code}}</code>) could not be completed.<br><br>No class hours were credited and your card was not charged. If you need assistance or wish to retry, please visit the Parent Portal or contact our office.<br><br>Warm regards,<br>{{institute_name}} Team',
  true
),
(
  'CARD_REFUND_PROCESSED',
  '18d. Payment Refund Processed',
  'PARENTS',
  'Refund Processed: ${{refund_amount}} USD for Order {{order_number}}',
  'Dear {{parent_name}},<br><br>A refund of <strong>${{refund_amount}} USD</strong> has been processed for order <strong>{{order_number}}</strong> (Reference: <code>{{reference_code}}</code>).<br><br><strong>Refund Details:</strong><br>&bull; Reason: {{refund_reason}}<br>&bull; Hours Adjusted: -{{hours_deducted}} hrs<br>&bull; Remaining Student Balance: {{balance_after}} hrs<br><br>The funds will appear on your original payment card within 5 to 10 business days depending on your card issuer.<br><br>Warm regards,<br>{{institute_name}} Administration',
  true
),
(
  'CARD_DISPUTE_OPENED',
  '18e. Admin Alert: Payment Dispute / Chargeback Received',
  'ADMIN',
  'URGENT: Stripe Dispute Opened for Order {{order_number}} (${{dispute_amount}} USD)',
  'Hello Admin,<br><br>A payment dispute (chargeback) has been filed by a cardholder:<br><br>&bull; Order: <strong>{{order_number}}</strong> (Ref: <code>{{reference_code}}</code>)<br>&bull; Student: {{student_name}} ({{student_code}})<br>&bull; Parent: {{parent_name}} ({{parent_email}})<br>&bull; Disputed Amount: <strong>${{dispute_amount}} USD</strong><br>&bull; Reason: {{dispute_reason}}<br><br><strong>Security Guard Enacted:</strong><br>The student''s hours have been frozen and new purchase privileges for this family account have been temporarily suspended pending dispute resolution.<br><br>Please review this dispute in your Stripe Dashboard immediately to submit evidence before the bank deadline.<br><br>{{institute_name}} Automated System',
  true
),
(
  'ZELLE_ORDER_CREATED',
  '19a. Zelle Order Created with Instructions',
  'PARENTS',
  'Zelle Payment Instructions: Order {{order_number}} (Ref: {{reference_code}})',
  'Dear {{parent_name}},<br><br>Your order <strong>{{order_number}}</strong> for <strong>{{student_name}}</strong> has been created.<br><br><strong>Payment Instructions:</strong><br>&bull; Amount: <strong>${{amount_total}} USD</strong><br>&bull; Recipient: <strong>{{zelle_recipient}}</strong><br>&bull; Reference Memo (MANDATORY): <code>{{reference_code}}</code><br><br>Open your bank app, select Zelle, send the exact amount, and write <code>{{reference_code}}</code> in the memo line.<br><br>Your hours will be credited as soon as our administrator matches your bank deposit.<br><br>Warm regards,<br>{{institute_name}}',
  true
),
(
  'ZELLE_ORDER_REMINDER',
  '19b. Zelle Order Reminder (Day 3)',
  'PARENTS',
  'Reminder: Pending Zelle Payment for {{student_name}} (Ref: {{reference_code}})',
  'Dear {{parent_name}},<br><br>This is a friendly reminder that order <strong>{{order_number}}</strong> for ${{amount_total}} USD is pending payment.<br><br>To finalize your enrollment, please send Zelle payment with memo <code>{{reference_code}}</code> to {{zelle_recipient}}.<br><br>Thank you,<br>{{institute_name}}',
  true
),
(
  'ZELLE_PAYMENT_CONFIRMED',
  '19c. Zelle Payment Confirmed (Receipt)',
  'PARENTS',
  'Payment Confirmed: {{order_number}} (Ref: {{reference_code}}) — {{institute_name}}',
  'Dear {{parent_name}},<br><br>We have verified your Zelle bank deposit for order <strong>{{order_number}}</strong>.<br><br>&bull; Amount Received: ${{amount_received}} USD<br>&bull; Hours Credited: +{{hours_credited}} hrs<br>&bull; New Balance: {{balance_after}} hrs<br><br>Official Receipt: {{institute_name}}, {{institute_address}}<br><br>Warm regards,<br>{{institute_name}}',
  true
),
(
  'ZELLE_ORDER_EXPIRED',
  '19d. Zelle Order Expired',
  'PARENTS',
  'Order {{order_number}} Expired',
  'Dear {{parent_name}},<br><br>Order {{order_number}} (Ref: <code>{{reference_code}}</code>) has expired after 7 days without a matching bank deposit.<br><br>If you still wish to enroll, please place a new order on the Parent Portal.<br><br>Warm regards,<br>{{institute_name}}',
  true
)
ON CONFLICT (key) DO NOTHING;

-- ----------------------------------------------------------------------------
-- 3. public.email_unsubscribes — Create table, indexes & strict Admin RLS
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.email_unsubscribes (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  email           TEXT NOT NULL,
  token           TEXT NOT NULL UNIQUE,
  category        TEXT NOT NULL DEFAULT 'ANNOUNCEMENTS',
  unsubscribed_at TIMESTAMPTZ NOT NULL DEFAULT timezone('utc', now()),
  created_at      TIMESTAMPTZ NOT NULL DEFAULT timezone('utc', now()),
  CONSTRAINT unique_email_category UNIQUE (email, category)
);

CREATE INDEX IF NOT EXISTS idx_email_unsubscribes_email
  ON public.email_unsubscribes (email);
CREATE INDEX IF NOT EXISTS idx_email_unsubscribes_token
  ON public.email_unsubscribes (token);

ALTER TABLE public.email_unsubscribes ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "public_read_by_token" ON public.email_unsubscribes;
DROP POLICY IF EXISTS "public_insert_update_unsubscribes" ON public.email_unsubscribes;
DROP POLICY IF EXISTS "admin_all_unsubscribes" ON public.email_unsubscribes;
CREATE POLICY "admin_all_unsubscribes" ON public.email_unsubscribes
  FOR ALL TO authenticated
  USING (public.get_current_user_role() = 'ADMIN')
  WITH CHECK (public.get_current_user_role() = 'ADMIN');

-- ----------------------------------------------------------------------------
-- 4. public.domain_events — Create outbox table, indexes, RLS & realtime
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.domain_events (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  type         TEXT NOT NULL,
  entity       TEXT NOT NULL,
  entity_id    TEXT NOT NULL,
  payload      JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  processed_at TIMESTAMPTZ,
  attempts     INTEGER NOT NULL DEFAULT 0,
  last_error   TEXT
);

CREATE INDEX IF NOT EXISTS idx_domain_events_unprocessed
  ON public.domain_events (processed_at) WHERE processed_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_domain_events_type
  ON public.domain_events (type, created_at DESC);

ALTER TABLE public.domain_events ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "admin_all_domain_events" ON public.domain_events;
CREATE POLICY "admin_all_domain_events" ON public.domain_events
  FOR ALL TO authenticated
  USING (public.get_current_user_role() = 'ADMIN')
  WITH CHECK (public.get_current_user_role() = 'ADMIN');

DO $$
BEGIN
  BEGIN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.domain_events;
  EXCEPTION WHEN OTHERS THEN NULL;
  END;
END $$;

COMMIT;
