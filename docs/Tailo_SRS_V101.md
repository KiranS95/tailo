# Tailo Software Requirements Specification
Version V101 — Development foundation and module requirements

**Status:** Review draft. Baseline BRD V102 and confirmed follow-up decisions, 29 December 2026. Owner: Kiran S. Foundation initiated; module implementation approval pending.

## 1. Purpose and scope

This SRS translates the 41 confirmed business requirements into initial functional specifications, proposed data and interfaces, and testable acceptance checks. It enables the owner to establish a private GitHub repository, development database and Cloudflare Worker in parallel with detailed module design. It is not a final field dictionary, API contract, security design or evidence of full implementation.

### 1.1 Confirmed changes to the BRD

- No payment gateway at all: manually record and verify cash/UPI and other approved methods. Exclude PhonePe/API/webhook integration, including from the stated future scope unless separately requested.
- Google/WhatsApp number and password for customers; recovery by verified email or securely verified Google, otherwise assisted recovery; no SMS OTP.
- Owners/staff/Super Admin: Google or verified email/password. Super Admin MFA mandatory; staff MFA configurable.
- Cloudflare Workers and R2 as needed, Neon PostgreSQL; owner approval required before paid services. These decisions supersede prior media-storage and payment options.

## 2. Solution structure and release boundaries

The V101 bootstrap uses React, TypeScript and Vite on Cloudflare Workers static assets with a same-origin Worker API. The @neondatabase/serverless driver reads Neon PostgreSQL. This is a proposed technical stack validated locally, not approval of a final production architecture. R2 is a future media integration; no paid services or public private-file bucket are provisioned.

**Branding:** Supplied KiMis Digital original mark. The Tailo wordmark and preview layout are provisional; detailed UI designs need approval.

### 2.1 Foundation interfaces

**Foundation interfaces:** GET /api/health, GET /api/about?lang=en|kn; / and /about-kimis-digital. Private routes and writes are not implemented.

### 2.2 Roles and authorization

Platform owner (Super Admin) manages platform settings, subscriptions and boutique onboarding. Boutique owners/staff act only within assigned tenant and branch permissions. Customers/students share platform identity but their module records and tenant permissions remain distinct. Guests may view published content only. Super Admin business-record access must be restricted and audited.

## 3. Data and API conventions

- UUID primary identifiers; tenant-owned entities carry boutique_id; branch-owned entities carry boutique_id + branch_id. Composite foreign keys prevent cross-tenant relationships.
- Use timestamp with time zone for events; interpret promised dates/local business schedules in branch time zone (India initial, configurable). Monetary and quantity fields use decimal, not floating point. Currency initial INR, configurable only after review.
- API derives authenticated principal from verified session. Check tenant, role, branch, subscription, object ownership and workflow state before each action; reject unauthorized requests without private data leak. Validate input and perform critical writes atomically.
- For financial, booking and stock mutations, use idempotency keys, row locks or equivalent transaction-safe strategy; never treat client receipt, request retry or redirect as verified success. Preserve originals, versioned snapshots and authorized reversals.
- Keep credentials outside repository and frontend. Separate environment access and database roles. Migration owner is never passed to Worker. No private data used in dev. Use versioned SQL migrations and restore/rollback plans.

### 3.1 Foundation schema and security boundary

The first SQL migration creates 16 base tables: schema_migrations, platform_users, platform_super_admins, boutiques, branches, boutique_memberships, permissions, boutique_roles, role_permissions, membership_roles, membership_branches, boutique_customers, boutique_students, about_versions, about_translations and audit_events, plus public_about view. No account or tenant is seeded; only a minimal About publication in English and draft-quality Kannada translation. RLS enabled, no private read policies granted. The restricted runtime role can query only the published view. Later application roles and RLS policies are subject to authentication/authorization design and isolation tests.

### 3.2 Public and protected content

All portal layouts retain accessible KiMis Digital branding. Public metadata is explicitly projected; no private documents, contact data, measurement details or course materials are exposed by default. R2 design must distinguish public brand/catalogue assets from private customer/course files. Authorized, time-limited access and upload safety checks are required before enabling private media.

## 4.1 Identity, tenant onboarding and permissions

Each FR number maps to the corresponding BRD number. Screen names and detailed data conditions are proposed; confirm the field dictionary and designs before implementing each module. Acceptance checks are planned, not completed tests.

### FR-001  Identity & customer/student separation (BRD-001)

Platform identity and tenant-local customer/student relationship IDs; account display name, language and state. A user may be linked independently to both modules. Staff-created profiles may initially have no linked account; verified claim is a separate operation.

**Interfaces:** Users/Customers; Students; My account.

**Acceptance:** Common user joins two modules without duplicate identity; records remain separate.

### FR-002  Tenant isolation (BRD-002)

Every tenant-owned row includes boutique_id. Branch-owned rows also require branch_id; composite foreign keys reject cross-tenant references. API derives actor and tenant from authorized session, not user-supplied claims. A customer may access own linked records across boutiques only.

**Interfaces:** Boutique selector; My purchases; tenant-scoped API.

**Acceptance:** Two boutiques cannot view each other's records even via direct IDs, reports or exports.

### FR-003  Registration and approvals (BRD-003)

Boutique application fields: business name, slug, contact, requested services, location and owner identity. State machine pending → active/rejected; active → suspended/inactive with authorized reason. Manual creation uses same audit and initial branch setup. Unique slugs are reserved transactionally.

**Interfaces:** Super Admin boutiques; onboarding; pending approval.

**Acceptance:** Pending/suspended boutiques cannot create new transactions; approval and history recorded.

### FR-004  Staff authorization (BRD-004)

Individual account, tenant membership, owner/staff status, role grants, branch assignments and action permissions. Deny by default, intersect role permissions and subscription entitlements. Never infer permissions from menu visibility. Record permission changes and session revocation.

**Interfaces:** Staff list; role editor; branch assignment.

**Acceptance:** Tailor cannot view payments or access another branch without grant.

## 4.2 Authentication, guest access and profiles

### FR-005  Authentication and account recovery (BRD-005)

Customer: Google or WhatsApp number + password, without SMS OTP. Normalize phone format; number alone is not proof of identity. Link Google only through verified challenge while authenticated or a reviewed claim. Recovery via verified email or securely verified Google; otherwise assisted recovery with audit and no disclosure prior to verification. Staff/owners/admin: Google or verified email/password; Super Admin MFA mandatory; staff MFA configurable. Secure password hashing and session cookies, throttling, anti-CSRF protection, revocation and reset tokens required. Auth provider and exact number verification procedure require security design approval.

**Interfaces:** Login; account linking; password reset; MFA; sessions.

**Acceptance:** Unverified phone cannot claim records; both supported login methods work after authorized linking; Super Admin cannot bypass MFA.

### FR-006  Guest journey and consent (BRD-006)

Public pages return only published content. Preserve non-sensitive pending selection through sign-in, then revalidate current price/capacity/stock on server; authenticated checkout obtains consent and records accepted policy version. No personal history for guests.

**Interfaces:** Directory; storefront; guest checkout; consent.

**Acceptance:** Guest returns to selected items after login; stale selections are revalidated.

### FR-007  Family profiles (BRD-007)

Owner user, member ID, display name, relationship, optional demographics only if needed, active state; member does not require login or number. Authorized tenant-specific links to family members, consent and guardian rules. Archive rather than erase linked transactions.

**Interfaces:** My family; boutique family profile.

**Acceptance:** Three family members have distinct order/measurement history.

### FR-008  Measurements and versions (BRD-008)

Measurement set includes tenant/customer or family link, garment/template version, captured date, staff, unit, value by stable field code and notes. Validate numeric ranges and required fields; corrections create new versions. Garment order item retains immutable version reference.

**Interfaces:** Measurement list; capture; history; order item details.

**Acceptance:** New measurements do not change old order values.

## 4.3 Measurement template, orders and capacity

### FR-009  Measurement template masters (BRD-009)

System → business template → tenant variant. Fields: garment category, stable field code, localized label, unit, decimal precision, display order, required flag, bounds and instructions. Publish versions and deactivate instead of deleting used definitions.

**Interfaces:** Template editor; template history.

**Acceptance:** New required field applies only to new records.

### FR-010  Order and garment items (BRD-010)

Header: tenant, branch, customer/contact, order number, dates, total, discount, status; item: family member, design and price snapshot, fabric ownership, measurement version, assigned tailor, promised date, readiness and item status. Multi-item order supports partial delivery; header derived from items. Walk-in rapid capture permitted.

**Interfaces:** Orders; create/edit order; item details; pickup.

**Acceptance:** Different garments, wearers, dates and partial delivery reconcile with one payment ledger.

### FR-011  Workflow and status (BRD-011)

Tenant workflow version contains ordered allowed transitions, stages and required actions; fixed milestones confirmation/ready/delivered, explicit cancellation/on-hold/reopen. History records actor, from/to, timestamp, reason. Reject invalid moves, including fulfillment before readiness.

**Interfaces:** Stitching board; assignment; stage settings; history.

**Acceptance:** Invalid transition rejected; partial delivery reflected at header.

### FR-012  Capacity and date selection (BRD-012)

Branch calendar, working days, blocks, lead days, capacity mode (count/category/points), limits and reservation expiry. Capacity consumption and release occur transactionally against relevant branch/date bucket. Authorize and audit overrides; keep commitment snapshots.

**Interfaces:** Capacity settings; booking calendar; availability.

**Acceptance:** Two concurrent requests cannot both take last slot.

## 4.4 Confirmation, pricing and payments

### FR-013  Confirmation vs readiness (BRD-013)

Confirmation mode manual/automatic; request hold expiry. Readiness requirements configurable: fabric, design, measurements, payment. Confirmation can coexist with not ready; state changes transactional and audited. Cancel/release expired pending holds.

**Interfaces:** Pending orders; order confirmation; readiness checklist.

**Acceptance:** Confirmed order awaiting fabric cannot start stitching if fabric required.

### FR-014  Designs and pricing (BRD-014)

Catalogue garment/category, design type, part definitions, selected option images, base/component/fixed prices, quote versions, fabric/material charges. Require one option for each applicable required part (including plain); accepted price immutable unless explicit authorized revision.

**Interfaces:** Gallery; design editor; customizer; quote.

**Acceptance:** Price changes do not alter accepted orders; missing required parts block submit.

### FR-015  Payment policies (BRD-015)

Manual cash/UPI and approved payment methods recorded and verified by authorized staff; no payment gateway, automatic gateway collection, PhonePe API or webhook integration. Policy: no advance/fixed/percentage/full; gates confirmation or start. Ledger holds amount, currency, source, date, method, reference, verification, discount, refund/reversal; decimal amounts, idempotent commands.

**Interfaces:** Payment settings; record payment; balance; receipts.

**Acceptance:** Partial payments/refunds reconcile; client assertions never mark paid.

## 4.5 Course delivery, enrollment and fees

### FR-016  Course authoring (BRD-016)

Course, module, lesson, title/description locale, thumbnail, type, order, preview flag, unlisted YouTube link and protected materials. Draft/published/archived versions; optional assignments and assessments. Verify access before app serves lesson metadata; do not promise YouTube URL secrecy.

**Interfaces:** Course builder; lesson editor; preview; learning player.

**Acceptance:** Preview accessible, enrolled-only material withheld from guests.

### FR-017  Course modes (BRD-017)

Recorded/classroom/live/hybrid. Batch fields: start/end, trainer, capacity, schedule, location or authorized external meeting link. Attendance by session; validate enrollment eligibility and no overlapping duplicate attendance.

**Interfaces:** Batches; schedule; attendance; student classroom.

**Acceptance:** Eligible live learner sees meeting link; offline course records attendance online.

### FR-018  Enrollment and access (BRD-018)

Course, tenant, student, batch if applicable, start/end, policy, access state and source. Lifetime or limited/batch window; extension/complimentary/manual enrollment audited. Evaluate payment and course policy on every protected access; preserve progress.

**Interfaces:** Enroll; student roster; extend access; my courses.

**Acceptance:** Expired learner denied new protected content, extension restores access without loss.

### FR-019  Fee schedules (BRD-019)

Free, one-time, installments; fee plan snapshots, scholarship/discount, installments due date and amount, receipt allocations and overdue state. Recurring charges are obligations, never automatic debits. Manual verification per FR-015; auditable rescheduling.

**Interfaces:** Fee plan; student ledger; installment due list.

**Acceptance:** Payment allocated once; overdue and outstanding reconcile.

## 4.6 Certificates, catalogue, inventory and ordering

### FR-020  Certificates (BRD-020)

Criteria version: lessons, attendance, score, practical assignment, fee clearance, trainer approval. Certificate ID, issue date, status, template, learner/course snapshots and public minimal QR verification; revoke/reissue without deleting history.

**Interfaces:** Criteria editor; completion; certificate issue/verify.

**Acceptance:** Ineligible certificate blocked; revocation displayed without exposing private records.

### FR-021  Products (BRD-021)

Tenant category/attributes/variants, localized label/description, images, SKU, barcode optional, unit, selling/purchase price, active status. Variant SKU unique within agreed tenant scope; quantities support discrete/decimal unit rules.

**Interfaces:** Catalogue; variant editor; storefront.

**Acceptance:** Metres and pieces validated and tracked independently.

### FR-022  Inventory (BRD-022)

Branch variant balance derived from movements and held quantities: opening, receipt, sale pickup, return, consumption, damage, adjustment, transfer/reserve/release. Require movement reason and source; use transactional lock/check against available balance; avoid negative stock.

**Interfaces:** Stock ledger; purchase/supplier; adjustment; low stock.

**Acceptance:** Concurrent reservation cannot oversell; movement history reconciles.

### FR-023  Product ordering (BRD-023)

Shop POS/walk-in, reservation/expiry, online purchase request with manual payment confirmation, cart line snapshot and quantity, branch pickup, status, return policy. No home delivery. Hold availability on reservation/confirmed purchase, decrement physical on pickup, release/cancel exactly once.

**Interfaces:** POS; cart; reservations; pickup; returns.

**Acceptance:** Expired reservation frees stock; paid pickup posts physical movement once.

## 4.7 Finance, billing, notifications and reports

### FR-024  Finance (BRD-024)

Shared tenant/branch transaction ledger linked to tailoring, course or sales source; verified collections, refunds, income, expenses, payment method/account, supplier dues, daily close. Not statutory double-entry accounting; no payment gateway. Report source allocations consistently.

**Interfaces:** Finance overview; transaction register; cash close.

**Acceptance:** One collection appears exactly once in reports; refund reverses balance correctly.

### FR-025  Receipts and invoices (BRD-025)

Billing types simple receipt, standard invoice and applicable GST invoice. Number series by tenant/branch/year configured; snapshot party, line amount, discounts, tax, credits and payment allocations; prevent duplicates under concurrency. PDF/print and manual sharing. GST configuration requires validated rules before activation.

**Interfaces:** Billing setup; invoices; receipts; credit notes.

**Acceptance:** Multiple receipts link to invoice and totals reconcile.

### FR-026  Notifications (BRD-026)

Template code, language, triggering event, channel, tenant, recipient and state. In-app notification list and read state; manual prefilled WhatsApp link only, no delivery/read claim. Future automated messaging subject to separate approval; no SMS.

**Interfaces:** Notification centre; templates; WhatsApp action.

**Acceptance:** Correct manual message opens; no false sent status.

### FR-027  Reporting (BRD-027)

Authorized data sources, fields and filters, date range, sorting/grouping, saved report settings and dashboard widgets; use server allowlist no arbitrary SQL. Export authorized dataset in Excel/CSV/PDF; reconcile source totals. Deadline, fee, stock, finance and repeat customer reports.

**Interfaces:** Dashboards; report builder; exports.

**Acceptance:** Other tenant's rows/restricted fields absent; totals reconcile.

## 4.8 Subscriptions, branding and branches

### FR-028  Subscriptions (BRD-028)

Plan, cycle, trial/price, feature entitlement, usage limits, effective dates, boutique plan assignment, extension history and manual payment recording. Owner/customer income separate from Tailo subscription receipt. Server enforces plan at mutation/read boundaries.

**Interfaces:** Super Admin plans; subscription assignment; billing.

**Acceptance:** Limit excess rejected; subscription collections not counted as boutique income.

### FR-029  Expiry and continuity (BRD-029)

Status and subscription state independent. Configurable grace/restricted/read-only; preserve existing commitments/purchased learning as contract allows; renewal restores entitlement without deleting data. Define rules per action and state; record effective expiry and changes.

**Interfaces:** Renewal notice; grace settings; restricted UI.

**Acceptance:** Expired tenant cannot accept disallowed new transaction but approved commitments remain accessible.

### FR-030  Branding and services (BRD-030)

Tenant theme, name/logo, cover, tagline, services, contact/location/time, slug and QR. Plan entitlement controls customization, never mandatory KiMis mark. Stable path-based URL; future custom domains/white-label require feasibility review. Hide disabled service and block API access.

**Interfaces:** Brand editor; QR/download; public storefront.

**Acceptance:** Tailoring-only storefront has no product/course actions, including direct URL.

### FR-031  Branches (BRD-031)

Default branch on onboarding; branch code/name, address, hours, active state; role assignments, capacity, stock, pricing and reports scoped by branch. Branch limits checked on creation. Transfers explicitly record both endpoints within tenant.

**Interfaces:** Branches; branch selector; consolidated reports.

**Acceptance:** Branch manager cannot access another branch; authorized owner consolidates.

## 4.9 Directory, security, language and online access

### FR-032  Public boutique directory (BRD-032)

Approved, active and opted-in public profiles only, filters/search and path URL. Expose only published fields. No central marketplace checkout, comparison or commission. Stable QR remains valid on approved slug policy.

**Interfaces:** Directory; boutique detail.

**Acceptance:** Unapproved/hidden boutique excluded from directory.

### FR-033  Security and operations (BRD-033)

HTTPS, session protection, CSRF, validation, least privileges, tenant isolation, branch scope, audit/event history, consent and retention. Separate environments, restricted database roles; restore tests database and media. Define recovery and retention targets before pilot. Never log credentials/PII unnecessarily.

**Interfaces:** Security settings; consent; audit; operational logs.

**Acceptance:** Cross-tenant tests fail safely; restore validated before real customer data.

### FR-034  Localization (BRD-034)

Locale registry initially en/kn, translation keys, default fallback, validation/messages, permissioned publishing, content localization. Persist language selection; untranslated fields fall back to English while original entered content preserved. Receipts/certificates render Kannada fonts.

**Interfaces:** Language manager; language switch; translation import.

**Acceptance:** Switch without logout; fallback and translated PDF display correctly.

### FR-035  Online-only (BRD-035)

No offline mutation queue, sync or browser database for transactions. Connection warning, disable affected submission, preserve form transiently when safe. Idempotency keys for retry; success only after confirmed commit. PWA installability later; cached public/static assets only.

**Interfaces:** Offline/error/retry states.

**Acceptance:** Network loss or repeated request does not duplicate order/payment.

## 4.10 Masters, imports, support and portals

### FR-036  Master templates (BRD-036)

Stable codes with system default, business template and tenant override; locale, ordering, activation, version and audit. Copy/inherit explicit versions, never overwrite tenant modifications or delete referenced codes.

**Interfaces:** System masters; template manager; tenant settings.

**Acceptance:** Global update doesn't rewrite existing historical values.

### FR-037  Import (BRD-037)

Import job, tenant/branch, template version, source columns, mapping, staged rows, validation errors, duplicate strategy, approvals and committed identifiers. Preview before commit; atomic safe chunks, retries idempotent; rollback only independent records, financial reversal where needed.

**Interfaces:** Import wizard; jobs; error export.

**Acceptance:** Invalid rows rejected with reasons; dependent records cannot silently roll back.

### FR-038  Support (BRD-038)

Ticket ID, requester, tenant if applicable, type, priority, assignment, history, attachments, responses/status, reopening, SLA and feedback/feature-request category. Route boutique service vs platform technical issue; isolate ticket access.

**Interfaces:** Help centre; ticket list/detail; admin support.

**Acceptance:** Requester and authorized agents only see relevant ticket.

### FR-039  Portal UX (BRD-039)

Common authentication and backend, Super Admin/business/customer experiences with role-aware menus and service eligibility; Users/Customers and Students separate module navigation. Responsive mobile-first EN/KN and online-only. Common app shell includes mandatory brand; PWA install support later.

**Interfaces:** Public, customer/student and business/admin shells.

**Acceptance:** Each role lands in authorized portal; direct unauthorized route blocked.

## 4.11 Delivery and corporate branding

### FR-040  Phased delivery (BRD-040)

One repository, migrations and traceability. Development bootstrap may run in parallel with SRS/design; no live data or business transactions until scope, screen design, architecture and module tests approved. Review gates include API/data model, security and release rollback.

**Interfaces:** Project docs; issue tracker; QA checklist.

**Acceptance:** Approvals and test evidence precede pilot deployment.

### FR-041  Corporate branding and About (BRD-041)

Use supplied official KiMis Digital logo on every screen incl. login, directory, student learning and all settings. Responsive footer/corner/sidebar, contrast and official proportions; click opens public About page. Super Admin only manages locale values, name/tagline, rich content, optional services, vision/mission, links/images, preview/publish and revisions; safely sanitize rich content and transactional single published version. Boutique cannot hide branding even in white-label.

**Interfaces:** Common layout; About; Super Admin platform branding.

**Acceptance:** Published edit appears without redeploy; draft not public, guests can view and boutiques cannot edit.

## 5. Non-functional requirements and operating targets

Targets below are proposed for owner approval and measurement on actual representative data; do not interpret them as measured service levels.

**Proposed quality gates:** security isolation, administrator MFA, p95 ≤ 2 s for lightweight reads under agreed pilot load, accessible bilingual screens, idempotency, tested recoverability, privacy and no offline transactions. Recovery targets and load are not yet approved.

## 6. Parallel delivery and approval gates

**Delivery sequence:** Foundation → identity/tenancy → tailoring → learning → shop and finance → commercial readiness.

### 6.1 Open design decisions and review

- Secure proof of number ownership and staff-created profile claim flow; exact auth provider, verified email delivery, MFA method and recovery support process.
- Confirm domain/URL, actual Cloudflare account and limits, Neon connection/backup limits, R2 upload/retrieval policy and storage cost.
- Approve each module screen layout, field list / defaults, workflow transitions, role matrix and subscription limits. Review tax/privacy/retention/recovery policies before production.

### 6.2 Acceptance and traceability

Every FR-001–041 maps to BRD-001–041. Record tested scenario, fixture, expected/actual outcomes, reviewer, migration, code version and approval. Owner reviews SRS and authorizes each module. Foundational changes are already underway; no real data or production launch is authorized by this draft.

### Sources

Tailo_BRD_V102.docx; owner-confirmed follow-up choices (29 December 2026); supplied KiMi Logos.zip.

Technical references: Cloudflare Workers static-assets/binding and Wrangler configuration; Neon serverless driver. Direct links in repository architecture notes.

Technical references: https://developers.cloudflare.com/workers/static-assets/binding/ ; https://developers.cloudflare.com/workers/wrangler/configuration/ ; https://neon.com/docs/serverless/serverless-driver

