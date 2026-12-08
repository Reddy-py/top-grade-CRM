# TOPGRADE CRM: DATA FLOW & ARCHITECTURE INVENTORY
**Document Version:** 1.0.0 (TASK 19 - Part A)  
**Date:** 2026-11-14  
**Target Environment:** Local Stack / Synthetic Data Only (`America/Chicago` CT)  

---

## 1. Table Inventory & Source-of-Truth Consolidation

### 1.1 Table Usage Counts Across Codebase

A complete static scan of the codebase (`topgrade-backend/src` and `topgrade/src`) was executed to identify all database table references:

| Conceptual Domain | Table Name | Backend References | Backend Files | Frontend References | Frontend Files | Canonical Status |
|---|---|---|---|---|---|---|
| **Schedule Slots** | `schedules` | Primary | Active | Active | Active | **PRIMARY (Canonical)** |
| | `schedule_slots` | Deprecated / Dropped | — | — | — | *DROPPED (Consolidated into `schedules`)* |
| **Enrollments / Bookings** | `student_enrollments` | Active | Active | Active | Active | **PRIMARY (Keep)** |
| | `schedule_students` | Dropped in cleanup | — | — | — | *DROPPED (Merged into `student_enrollments` / `schedules`)* |
| | `bookings` | Dropped in migration | — | — | — | *DROPPED (Merged into `student_enrollments`)* |
| **Hours / Wallets** | `token_wallets` | 27 | 15 | 0 | 0 | **PRIMARY (Keep)** |
| | `hour_wallets` | 2 | 1 | 1 | 1 | *DEPRECATED (Phantom/Unused)* |
| **Hours / Ledger** | `token_ledger` | 36 | 11 | 0 | 0 | **PRIMARY (Keep)** |
| | `hour_ledger` | 1 | 1 | 0 | 0 | *DEPRECATED (Phantom/Unused)* |
| **Attendance** | `attendance` | 267 | 42 | 124 | 26 | **PRIMARY (Keep)** |
| **Announcements** | `announcements` | 18 | 9 | 6 | 4 | **PRIMARY (Keep)** |
| | `announcement_deliveries` | 4 | 2 | 0 | 0 | **PRIMARY (Keep - audit child)** |
| **Emails & Notifications** | `email_log` | 49 | 14 | 3 | 1 | **PRIMARY (Keep)** |
| | `email_logs` | 2 | 2 | 0 | 0 | *DEPRECATED (Typo alias)* |

---

### 1.2 Conceptual Duplicates & Selection of Single Source of Truth

#### 1. Schedule Slots: `schedules` (Canonical) vs `schedule_slots` (Dropped)
- **Issue:** Task 18 briefly introduced a separate `schedule_slots` table alongside `schedules`.
- **Decision (Implemented in `20261114_task19_single_source_of_truth.sql`, `scheduleSlotService.ts`, and `scheduleDataService.ts`):** Standardize on **`public.schedules`** as the single canonical source of truth for weekly and dated class slots (with `start_at`, `end_at`, `duration_hours`, `max_capacity`/`max_students`, teacher/room collision guarantees, and sequential `TGSC###` IDs). The deprecated `schedule_slots` table is dropped.

#### 2. Student Enrollments: `student_enrollments` vs `schedule_students` vs `bookings`
- **Issue:** Legacy schemas split student enrollment across `student_enrollments`, `schedule_students`, and `bookings`.
- **Decision:** Consolidate on **`student_enrollments`** (and JSON/normalized links inside `schedules` / `attendance`). `schedule_students` and `bookings` are dropped (`20261114_task19_single_source_of_truth.sql` and `20261126_sequential_ids_and_cleanup.sql`).

#### 3. Student Hours: `token_wallets` & `token_ledger` vs `hour_wallets` & `hour_ledger`
- **Issue:** `hour_wallets` and `hour_ledger` were referenced only in student deletion scripts and never had SQL migration definitions. In contrast, `token_wallets` and `token_ledger` are fully implemented in migrations, backed by transactional RPC functions (`token_apply`, `get_available_tokens`), and enforce strict append-only double-entry accounting (1 token = 1 hour).
- **Decision:** Standardize on **`token_wallets`** and **`token_ledger`**. Remove all dangling references to `hour_wallets` and `hour_ledger`.

#### 4. Attendance: `attendance`
- **Single Source:** `attendance` is already the universal table across backend and frontend, written strictly via `markAttendance` / `mark_attendance`.

---

## 2. Module Data Flow Matrix (Read/Write, Endpoints, and 4-Role UI)

| Module | Reads From | Writes To | Backend Endpoints | Admin Screen | Teacher Screen | Parent Screen | Student Screen |
|---|---|---|---|---|---|---|---|
| **Courses** | `courses`, `course_packages` | `courses`, `course_packages` | `GET /api/courses`, `POST /api/courses/create`, `PUT /api/courses/edit/:id`, `POST /api/courses/:id/archive` | Full catalog, Add/Edit/Archive modal, Fee structure, read-only slot/capacity view | Read-only catalog of active & assigned courses | Catalog view (pricing display only unless `PAYMENTS_ENABLED=true`) | Enrolled and available courses catalog |
| **Schedule** | `schedules`, `courses`, `teachers`, `locations` | `schedules`, `teacher_slot_claims` | `GET /api/schedules/list`, `POST /api/schedules/create`, `PUT /api/schedules/edit/:id`, `DELETE /api/schedules/:id`, `POST /api/schedules/:id/claim` | Grid & Calendar view, Add/Edit Slot modal (whole hours 1–4, collision check), Claim review | Timetable of assigned classes, Open slots claim list | Schedule timetable for enrolled children | Personal weekly timetable |
| **Enrollment** | `student_enrollments`, `schedules`, `token_wallets` | `student_enrollments`, `schedules` | `POST /api/schedules/book`, `POST /api/schedules/:id/enroll-students`, `POST /api/schedules/cancel-booking` | Slot student roster, Enroll drawer (grade check, hour balance check), Needs hours list | Live session roll (ACTIVE students only) | Children enrollments list, Request enrollment | Self enrolled classes and status |
| **Attendance** | `attendance`, `schedules`, `students` | `attendance`, `token_ledger` | `POST /api/attendance/mark`, `GET /api/attendance/session/:slotId/:date`, `GET /api/attendance/student/:id` | Attendance dashboard, audit corrections, history reports | Daily attendance roll (Present/Absent/Late/Excused) | Real-time children attendance timeline | Personal attendance record |
| **Hours** | `token_wallets`, `token_ledger` | `token_wallets`, `token_ledger` | `GET /api/tokens/student/:id/balance`, `GET /api/tokens/student/:id/ledger`, `POST /api/tokens/grant`, `POST /api/tokens/purchase` | Wallets overview, Manual credit modal, Ledger reconciliation check | Session roster remaining hours badge | Children wallet balance per course & ledger | Self balance per course & recent transactions |
| **Students** | `students`, `student_dossiers`, `profiles` | `students`, `student_dossiers`, `profiles` | `GET /api/students/list`, `GET /api/students/:id`, `POST /api/students/create`, `PUT /api/students/edit/:id`, `DELETE /api/students/:id` | Students directory, Dossier modal, Add/Edit/Archive (type-to-confirm) | Students directory in assigned classes | My Children dossiers | My Profile (read-only) |
| **Teachers** | `teachers`, `teacher_availability`, `profiles` | `teachers`, `teacher_availability`, `profiles` | `GET /api/teachers/list`, `POST /api/teachers/create`, `PUT /api/teachers/edit/:id`, `DELETE /api/teachers/:id` | Teachers directory, Add/Edit/Archive, Availability manager | Teacher profile, availability editor | Read-only teacher names & subjects | Teacher contact info for courses |
| **Dashboards** | Aggregates from `schedules`, `attendance`, `token_wallets`, `students` | None (Read-only) | `GET /api/reports/dashboard-metrics`, `GET /api/performance/my-teacher`, `GET /api/performance/my-student` | Honest zero metrics, total students/teachers, low balance alerts | Today's schedule, quick-mark roll, open slots | Enrolled kids, next session, wallet balances | Next class card, hours remaining |
| **Reports** | `attendance`, `token_ledger`, `schedules`, `courses` | None (Read-only) | `GET /api/reports/admissions`, `GET /api/reports/attendance`, `GET /api/reports/teacher-performance`, `GET /api/reports/teacher-utilization`, `GET /api/reports/student-growth`, `GET /api/reports/:reportType/export` *(Finance reports disabled via `disabledFinanceHandler`)* | Multi-filter operational/academic reports & Excel/CSV export | Class attendance history | Child attendance history | Self attendance record |
| **Announcements**| `announcements`, `announcement_deliveries`, `settings` | `announcements`, `announcement_deliveries`, `email_log` | `GET /api/announcements`, `POST /api/announcements/create`, `POST /api/announcements/send-test` | Composer with address banner check, audience filter, delivery log | Notification bell & announcements banner | Notification bell & announcements banner | Notification bell & announcements banner |
| **Emails** | `email_log`, `settings` | `email_log` | `GET /api/email-logs`, `POST /api/email-logs/retry/:id`, `GET /api/email-logs/diagnostics` | Delivery audit log (sent, failed, queued), email diagnostics panel | None | None | None |
| **History** | `student_history`, `audit_logs`, `token_ledger` | `student_history`, `audit_logs` | `GET /api/history/student/:id`, `GET /api/history/system` | Full student activity audit log, system audit log | Class activity log | Child event timeline | Self activity timeline |

---

## 3. Server-Side Caches and Frontend Mount-Only Data Loads

### 3.1 Backend In-Memory Fallbacks (Current State)

1. **`studentService.ts`**: Retains `inMemoryStudentStore` and auxiliary filter maps synced from Supabase `students`.
2. **`scheduleDataService.ts`**: Queries canonical `public.schedules` in Supabase, retaining `inMemorySchedules` as an offline/test fallback.
3. **`feeDueService.ts` & `paymentRequestService.ts`**: Retain in-memory arrays (`inMemoryFeeDues`, `inMemoryPaymentRequests`) as offline/test fallbacks alongside Supabase.
4. **`monthlyNotes.ts`**: Retains `inMemoryNotes` alongside DB persistence.
5. **`instituteSettingsService.ts`**: Uses a 60-second TTL settings cache (`cachedSettings`) refreshed via background polling and invalidated on settings updates.

---

### 3.2 Frontend Mount-Only Single Loads (To Be Replaced with `useLiveQuery` in Part D)

1. `topgrade/src/pages/Dashboard/Dashboard.tsx` (`useEffect(() => { loadDashboardData(); }, [])`)
2. `topgrade/src/pages/Dashboard/TeacherDashboard.tsx` (`useEffect(() => { loadTeacherData(); }, [])`)
3. `topgrade/src/pages/Dashboard/ParentDashboard.tsx` (`useEffect(() => { loadParentData(); }, [])`)
4. `topgrade/src/pages/Dashboard/StudentDashboard.tsx` (`useEffect(() => { loadStudentData(); }, [])`)
5. `topgrade/src/pages/Courses/Courses.tsx` (`useEffect(() => { loadAllData(); }, [])`)
6. `topgrade/src/pages/Schedule/Schedule.tsx` (`useEffect(() => { loadSlots(); }, [])`)
7. `topgrade/src/pages/Attendance/Attendance.tsx` & `DailyClassAttendanceView.tsx` (`useEffect(() => { loadRoll(); }, [])`)
8. `topgrade/src/pages/Fees/Fees.tsx` & `TokenPaymentsPanel.tsx` (`useEffect(() => { loadWallets(); }, [])`)
9. `topgrade/src/pages/Alerts/Alerts.tsx` (`useEffect(() => { loadAnnouncements(); }, [])`)
10. `topgrade/src/pages/History/History.tsx` (`useEffect(() => { loadTimeline(); }, [])`)

---

## 4. Comprehensive Email Pipeline Catalog

Every email dispatched in the application passes through `dispatchMultiChannelNotification` and is claimed idempotently in `email_log`:

| Event Kind | Trigger Condition | Intended Recipients | Email Subject & Template Summary | Unsubscribe / Address Required |
|---|---|---|---|---|
| `ACCOUNT_INVITATION` | Admin creates user or triggers invite | Student / Parent / Teacher | "Welcome to TopGrade Learning" - login link and credentials | No (Transactional) |
| `PASSWORD_RESET` | User requests reset or admin triggers reset | User email | "Reset Your TopGrade Password" - secure reset link | No (Transactional) |
| `CLASS_SCHEDULE` | Student enrolled in a schedule slot | Student & Parent | "Class Schedule Confirmed: {Course}" - weekday, time CT, room, teacher | Yes |
| `SLOT_UPDATED` | Admin modifies slot weekday, time, or duration | Enrolled Students & Parents | "Important Schedule Update: {Course}" - old vs new time | Yes |
| `SLOT_CANCELLED` | Admin cancels slot or individual session | Enrolled Students & Parents | "Class Cancelled: {Course}" - date, 0 hours deducted | Yes |
| `ATTENDANCE_ALERT` | Teacher marks student attendance | Parent | "Attendance Update: {Student} marked {Status}" - session date, time | Yes |
| `HOURS_EXHAUSTED` | Student balance falls below class duration (`PAUSED_NO_HOURS`) | Parent & Student | "Notice: Course Hours Used Up for {Course}" - instructions to add hours | Yes |
| `HOURS_CREDITED` | Admin credits hours to course wallet | Parent & Student | "Hours Credited: {Course}" - credited amount, new balance | Yes |
| `LOW_BALANCE_WARNING` | Balance is low (<= threshold) | Parent & Student | "Low Hours Balance: {Course}" - remaining class sessions | Yes |
| `ANNOUNCEMENT_BROADCAST` | Admin publishes announcement | Targeted audience (Roles / Courses) | "{Title}" - Body text, physical postal address in footer, unsubscribe link | **MANDATORY** |
| `TEACHER_CLAIM_NOTIFY`| Teacher claims open slot | Admin | "Teacher Claim: {Teacher} claimed slot {Course}" | No (Internal) |
| `BIRTHDAY_WISHES` | Scheduled daily scan (`BIRTHDAY_SEND_HOUR`, default `08:00` CT) | Student & Parent | "Happy Birthday from TopGrade Learning!" | Yes |
| `PAYMENT_RECEIPT` | Payment recorded (Zelle/Stripe/Cash) | Payer email | "Payment Receipt #{OrderNumber}" - attached PDF receipt | No (Transactional) |
