# Tailo V111 — Boutique branding, service masters, CSV imports & platform support

Incremental patch on V110. Migration 015 is additive, except that the existing subscription plan feature constraint is extended to recognize the new branding entitlement (no plan or period rows are modified). No changes to Worker secrets, OAuth, private R2, media, payment gateway policies or binding configuration.

## Deployment

1. Back up the existing database and confirm migration 014 is present. As Neon migration owner, run only `db/migrations/015_boutique_operations.sql`. The migration is transactional. Do not run runtime-role creation or reset any passwords.
2. Verify `SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;` includes `015_boutique_operations`.
3. Extract the incremental patch into the existing GitHub repository root, commit changed files to main. Preserve all existing project files, `wrangler.jsonc`, bindings, secrets and deployment settings.
4. Confirm Cloudflare production deployment and GET `/api/health` returns `{"status":"ok","release":"V111-boutique-operations"}`.

## 1. Branding and shareable QR

- Owner workspace > Branding & QR. Optional public display name (does not change registered boutique name or slug), four preset colour themes, logo and cover image. Images are converted client-side from JPEG/PNG/WebP to small JPEG, max 30 KB decoded each; no new bucket/binding and no external media URL. Large images may be unsuitable; choose a simpler image. Only upload brand assets intended for public display; do not include private customer information.
- Save the display name/theme first, then add/remove images individually. Each image is saved immediately; refresh or image changes reload the form. Revision checks prevent stale writes overriding another owner’s update.
- Public branding is served only for active, published storefronts with entitlement. The existing publish/list/contact/service settings and approvals remain under Storefront. KiMis Digital stays on the footer. Directory continues to show the registered name, not the optional marketing name.
- Super Admin > Subscriptions > plan details includes Storefront branding. Unassigned pilot boutiques can use it. Assigned plans require branding in the **current period snapshot**; existing plan/period snapshots are unchanged, so editing a plan applies to future assigned periods. Expired periods preserve the existing appearance if entitled but disable edits. If a current paid plan has no entitlement, display defaults and protected saved branding is retained. QR/link is available regardless of branding entitlement, but the target will not open for new requests until the storefront is published. New registration and order permissions remain unchanged.
- QR is generated locally, links to the stable existing /store/{slug} route, and is downloadable as PNG. Scan it in a signed-out mobile browser after publishing. No external QR generator or indexing is needed.

## 2. Reusable garment-service masters

- Super Admin > Service templates: four initial templates (blouse, kurta, salwar, alteration). Create template code, name, category, suggested capacity points, active state. Editing creates a new numbered version; stable code cannot be changed and old versions remain.
- Owner > Service templates: copy an active version, input fixed/design-based price or select quote only. Owner can copy each master once. Existing service of the same name is not overwritten; edit that service in Stitching settings instead. Changes to platform masters never update copied services. Use Stitching settings to tailor the service and attach the desired existing measurement template. Measurement presets/versioning are unchanged. Copying is restricted by current stitching entitlement.
- This is the initial garment-service master only, not a generic master editor for every field/type/language.

## 3. Customer/student CSV import

- Owner > Bulk import; choose active branch and record type. Download header-only CSV template, fill in Excel, save CSV UTF-8. Customers: name,phone,email,address,consent. Students: name,phone,email,consent. Use international phone format, e.g. +91 followed by number (format Excel cells as text). Optional contact details may be blank. Enter yes for consent only after authorization was actually recorded. No new sign-in identity, family member, measurement, enrollment, fee or membership is created by import.
- 1–30 records per file, up to 55 KB CSV and 60 KB JSON. CSV supports quoted fields, escaped quotes, multiline addresses and CRLF. Download errors with record number and reason. The preview is not a database write. Validation is server-side and identifies invalid fields, missing consent and potential duplicates (same phone/email or name with no contact) in the file or existing tenant records, including inactive records; shared household numbers are deliberately flagged for manual review. New students do not auto-link to customer profiles.
- Commit only after explicit review. One transactional commit revalidates every record while holding the tenant lock and invokes the existing authorized customer/student creation functions. Any failure rolls back the entire batch. Retry of same job ID and fingerprint returns original created identifiers without adding duplicate records. Import history shows the last 50 completed jobs, branch and count; row IDs and audit events are retained, not a second copy of the original CSV. If commit response is lost, retry the same loaded file in the same view; a reload will create a new job and duplicate validation will prevent most existing contact duplicates.
- No auto-update, partial acceptance, custom column mapping, file persistence, global rollback/delete or financial import. If the copy is incorrect, use existing authorized profile archive/deactivation/edit procedures as appropriate; dependent data is never silently deleted.

## 4. Support tickets

- Owner/staff > Support: create a technical, billing, training or other ticket with normal/high priority. Staff see their own; owner sees the boutique’s tickets. Platform admin > Support tickets: all boutique tickets, reply and change state. Tenant and requester authorization is server-side. Owner/requester can reply, close resolved tickets or reopen resolved/closed tickets. Reply and state note history retained; status changes check previous state. Closed tickets must be reopened before replying.
- Only in-app ticket management; no email/WhatsApp/SMS automation, assignment, SLA engine, feedback ratings or attachments. Do not put credentials, payment details, private customer records or protected video URLs in tickets. Latest 100 boutique tickets / 200 platform tickets and latest 200 thread messages shown in this first increment; history retained in database. Full search/pagination, per-agent assignment and customer-facing support route remain.
- Scope: platform support from boutique workspace; no new access granted to learners/customers.

## Live acceptance (defer comprehensive testing until all phases deployed)

Use fictional data: first verify the Boutique and Super Admin nav. Publish test branding and check live /store/<slug> including mobile and QR; unpublish and verify no custom public data. Copy a service, edit global master and verify local copy unchanged. Import a CSV with invalid/missing consent and duplicate rows; confirm no writes. Import a clean customer and student file, verify profile lists and job history. Open ticket as staff and owner, respond and resolve as super admin, reopen as requester. Confirm a different tenant cannot see it. Reopen an existing paid video, existing orders, stock, ledger, and certificate.

## Remaining phases (before pilot sign-off)

- Advanced stitching operations: design catalogue and attachments, option-based pricing, readiness UX, branch-specific schedule/holidays/capacity, item rescheduling/partial delivery; confirm details against SRS before implementation.
- Advanced course content: materials and practical submission files, quizzes/assessment variants, live class meeting links, certificate design and learner access refinements; maintain private video and email watermark.
- Advanced shop and financial operations: supplier records & dues, invoice configuration, cash close, return/exchange workflows, advanced reports; tax treatment needs verified user requirements and professional review before implementing GST-specific logic. No online gateway.
- Access, language, master data and notifications: identity/account recovery choices (no SMS OTP), full Kannada translations, other master types, event-level student/customer notifications, expanded imports and support, operational audit and retention.
- Final integrated user acceptance, mobile and accessible UX, tenant/branch leakage tests, deployment/restore verification, backups of Neon and R2, documentation and pilot go/no-go. Security, privacy, financial correctness and user approval are essential; release health alone is not full acceptance.

## Verification

Local PGlite schema tests exercise migrations and runtime privileges; API tests exercise role cookies, origin, bounded action routing and CSV parsing. All 46 automated tests passed; TypeScript typechecking and Vite production build passed. Vite reports a non-blocking bundle-size warning (approximately 511 KB minified, 138 KB gzip). Production OAuth/Neon/Cloudflare and mobile QR scanning are not verified by local tests. Chromium executable was unavailable; browser layout has not been confirmed locally. Rollback code to V110 if needed and retain migration 015 data; do not drop production tables.
