# Tailo V106 — Courses and Students (first training increment)

## Upgrade
1. Use Neon SQL Editor on the existing tailo-dev project, production branch, neondb, as the migration-owner role used for 001–005. Confirm the target and recovery checkpoint. Run **only** db/migrations/006_courses_students.sql once. The migration is transactional and additive; it does not recreate or delete existing users, customers, measurements, stitching services/orders, or receipts.
2. Verify schema:
   ```sql
   SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;
   SELECT has_function_privilege('tailo_boutique_runtime','tailo.v106_training(text,uuid,text,jsonb)','EXECUTE') AS training_access,
          has_table_privilege('tailo_boutique_runtime','tailo.training_students','SELECT') AS student_table_read,
          has_function_privilege('tailo_admin_runtime','tailo.v106_training(text,uuid,text,jsonb)','EXECUTE') AS admin_training_access;
   ```
   Expect six migrations ending 006_courses_students; true, false, false. 
3. Extract the complete V106 repository ZIP. Upload its contents (not the ZIP or an enclosing folder) to KiranS95/tailo main, preserving existing Cloudflare secrets and configuration. It includes the confirmed V105.1 alignment patch. No new credentials, R2 binding, paid service or payment gateway is needed for this increment.
4. Wait for the automatic deployment. /api/health should return V106-courses-students. Sign into /boutique as Vani Creations owner.

## Combined pilot tests
Use fictional records only; do not put personal/real financial data into the development environment.

| Test | Action | Expected |
| --- | --- | --- |
| S1 | Students → Register student. Main branch, Link existing customer, search Ananya Rao, confirm training consent, save. | Student code assigned, shared contact profile displayed; second link to the same customer rejected. No login automatically granted. |
| S2 | Register a new independent student, e.g. Meera Rao, with no contact details, consent checked. | Separate student record and code. Customer list stays unchanged. |
| C1 | Courses → New course, Main branch, Basic Blouse Stitching, create draft. Set mode Offline, total ₹1500, Installments 3, access duration Limited days 90, access when all due installments cleared, preview 5, completion 90. Save settings. | Course remains draft. |
| C2 | Add a text study lesson in Module 1 called Measurement Basics. Add assignment instructions if wanted. Publish. | Published V1. Edits require a new revision. Recorded-video placeholder cannot be published because R2 is not connected. |
| B1 | Add batch “January batch”, trainer name, classroom location, 2026-12-30 to 2027-01-31, capacity 2 (choose valid current dates if testing later). | Batch appears at 0/2. |
| E1 | Enroll Ananya in this batch, start on batch start (or current day within batch), zero discount. | One enrollment, ₹1500 balance, three monthly installments ₹500 each. Access eligibility payment pending on first due day. |
| E2 | Enrollments → open Ananya, record hypothetical test cash ₹500; reference Test installment 1. | Net payment ₹500, balance ₹1000, allocated to installment 1, access eligible if first due date has arrived and subsequent installments are not due. |
| E3 | Try overpayment; record actual test refund ₹100 with reason, then re-record ₹100. | Overpayment rejected; balances and due-fee access adjust. No payment provider. |
| B2 | Add class session dated today within batch. Open attendance and mark Ananya present. | Single attendance record per enrollment/session; correction to absent updates the record and adds history. |
| E4 | Extend limited expiry with reason; suspend enrollment then reactivate. | Eligibility changes correctly, no loss of fee or attendance history. |
| C3 | Create new revision, increase course fee, publish V2. Open old enrollment. | V1 archived for new enrollments, existing fee unchanged. |
| C4 | Create free text course with access duration 1 day, enroll with yesterday as start date. Extend to future date. | Expired → eligible; no fee installments. |
| R1 | V105.1: New stitching order, select customer, use Add garment twice only as needed to make two garments in one order, zero discount. Advance/complete and deliver only first garment; deliver second later. | Single order with two items and snapshot prices. Partial delivery 1/2 then complete 2/2. |
| R2 | Verify V104 customer measurement history, V105 delivered test order and search alignment. | Existing records remain exactly as before migration. |
| A1 | Test a separate authorized courses.manage staff account assigned one branch, and a customer-only or orders-only staff account. | Trainer can work in assigned branches; no owner-only course settings/fee transactions, no cross-tenant access; unrelated role blocked. |

## Implemented
- Students section: new local student profile or optional link to existing boutique customer contact profile, consent, search, edit, deactivate/reactivate. No automatic account creation.
- Courses section: recorded, offline, live or hybrid metadata; course description, free/one-time/monthly installment fee; lifetime, limited days or batch end access; none/full/current-due fee gate; course-level 0/5/10-second preview and completion threshold metadata; modules with ordered text, assignment/assessment instructions and draft-only video placeholders. Draft/publish/archive and cloned course revision, existing versions preserved for historical enrollments. Owner controls publishing, course fees/settings.
- Batches: class name, trainer label, location/schedule notes, dates and atomic capacity; date-based session register and manual attendance/corrections. Staff courses.manage can manage operational training records only within assigned branches.
- Enrollments: manual enrollment with one record per student per course version, validated branch/seat/dates, owner scholarship/discount, fixed fee schedule in integer INR paise, monthly installments generated from start date with exact rounding, access eligibility server-side, audited extension/status changes, cancellation only after verified net receipts zero. Installments use oldest due balance allocation based on net receipt amount. A refund requires a reason. Owner-only financial writes; staff sees totals and schedule.
- All three modules use the existing Tailo shell/mandatory KiMis Digital branding and consistent aligned search inputs. English functional labels with Kannada navigation.

## V106 follow-on (not yet delivered)
- **Student portal and common verified identity**: self-registration/approval, account claim, verified Google/email/password or WhatsApp number/password with recovery; separate authorization for student viewing own assignments, fees, notes and content. Local student records are not login identities. Linked customer can share contact data but current pilot does not automatically confer student login.
- **Private R2 video workflow**: no bucket created or cost incurred. Add storage quotas, authenticated uploads, per-tenant keys, independent 5/10-second beginning clips (not generated from protected videos here), server-side authorization on every full-video request including range requests, preview-only delivery for unauthorized/expired learners, watched coverage/progress/resume and completion reporting. Need R2 bucket configuration and learner auth before enabling playback; YouTube not used for gated paid content. No guarantee against copying by authorized viewers.
- Assignment/assessment submissions, grading, optional materials upload, verified certificate generation/revocation, live meeting links visible only to authorized learners, advanced schedule and attendance reports, individual installment rescheduling, certificate/completion criteria and dynamic Kannada localization remain planned. Text/assignment/assessment entries are authoring only; not student-facing yet. Trainer currently records attendance manually. Course mode is metadata because active live integration is not yet implemented. Course publication means publish internally for enrollment, not a publicly available course page.
- Carry forward all V105 advanced workflow, capacity/calendar, design/gallery, receipt and finance requirements as already documented. Unverified UI and live access must be tested before real use.

## Rollback
Revert Worker code to V105.1 if needed. The new tables can remain; never remove training data or downgrade the Neon schema without approved recovery procedure.
