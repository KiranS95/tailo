# Foundation validation — 29 December 2026

Executed in the authoring workspace:
- TypeScript compiler: pass.
- Node automated tests: 7 passed, 0 failed (6 API tests and one embedded PostgreSQL schema/role/constraint integration test).
- React production build: pass.
- Cloudflare Wrangler deployment dry run: pass (bundle validated; not deployed).
- Local Wrangler emulator attempt: blocked by execution environment system error `uv_interface_addresses returned Unknown system error 1`; HTTP browser and live Worker smoke tests remain pending.
- Live Neon PostgreSQL: not accessed. The schema was executed using embedded PostgreSQL (PGlite); run the migration and privilege checks in your new Neon development database.
- No GitHub push, Cloudflare deployment, R2 provisioning or paid resource creation performed.
- No authenticated business features are available yet. No real customer data, credentials or private admin records created.

The initial logo and plain-text About read page are development UI; the Super Admin editor, rich content, approved translations, auth and full screen design are later increments. Verify your hosted development environment before moving to auth.

## V102 validation
- TypeScript compilation, production React build, Wrangler deployment dry run passed.
- 16 Node tests passed: original V101 API/schema tests plus V102 state/CSRF/MFA/crypto validation and embedded PostgreSQL migration, role isolation, MFA replay/rate limiting, boutique approval and About versioning.
- The local headless browser executable could not launch because Chromium's binary is missing. Browser-flow checks and responsive UI verification must be performed against the deployed app. No live Google OAuth, live Neon V102 migration, Cloudflare deployment or credential configuration was attempted. No claim of production readiness.

## V103 validation (30 December 2026)
- TypeScript typecheck passed.
- All 20 automated Node tests passed (V101/V102 regression and V103 API/schema tests).
- PostgreSQL-compatible PGlite applied 001, 002 and 003 in sequence to an isolated test database with existing admin and two boutique records. Checked data preservation, shared Google identity, owner invitations, MFA, role assignments, branch limits, cross-tenant negative tests, staff permissions, optional staff MFA and policy change, access revocation and suspension.
- Vite production build passed. Wrangler deployment dry-run passed (no live deployment performed).
- Browser smoke test could not launch: Chromium system wrapper points to a missing executable. Live browser verification, Google OAuth sign-in and Neon deployment are pending pilot acceptance.
- Test identities and data are synthetic and created only in isolated test databases. Do not run test fixtures against Neon.

## V104 validation
- TypeScript typecheck and 23 automated tests passed, inclusive of V101/V102/V103 regression tests.
- Isolated PGlite database applied 001 through 004 while retaining existing admin/owner/staff sessions and tenant records. Validated role/branch access, no direct table reads, tenant isolation, shared contact numbers, consent, independent family histories, template presets and version conflicts, required measurements/ranges/precision, future date, archiving, and unchanged older measurements after template revisions.
- Production build and Wrangler deployment dry-run passed; no real cloud deployment was performed.
- Browser visual/live interaction testing not available locally (Chromium executable missing). Live Neon and Cloudflare acceptance is required. Kannada labels and preset tailoring fields are initial translations and defaults for pilot review.
- Synthetic fixtures only. Customer self-service, login/claim and student module remain unimplemented.

## V105 validation
- TypeScript typecheck, 25 automated tests (all passed), Vite build and Wrangler dry-run succeeded.
- Embedded PostgreSQL applied 001–005 with prior identities, role and customer records. Verified old measurements and accepted item prices survive template/service edits, tenant and branch restrictions, separate order/finance authorization, no direct table reads, mismatched family/measurement rejection, stale price rejection, capacity count/category/points, transactional booking, idempotency, automatic/manual confirmation, readiness and advance gating, valid stages and partial delivery, refunds and pre-start cancellation. Capacity tests use sequential operations; independent simultaneous Neon connections still require concurrency UAT.
- No live Neon migration, GitHub upload, Cloudflare deployment or browser UAT performed. Browser binary was missing in the prior release. Initial V105 UI uses primarily English field labels and bilingual navigation. Explicit remaining order scope is listed in V105_RELEASE.md.

## V105.1 UI correction
- User identified three alignment defects on order list, new order and cancellation screens. Corrected with responsive grid rows, uniform-height fields and buttons, accessible labels and narrower branch selection. Search Enter key now searches customers instead of attempting order submission. Existing database/API/permissions are unchanged; no migration required.
- Local typecheck and frontend build verified. Chromium executable unavailable, so live visual confirmation remains with Kiran after upload.

## V106 course administration validation
- TypeScript, all 27 automated tests, Vite production build and Wrangler dry-run passed. Includes prior V101–V105 tests plus V106 API same-origin/cookie/phone/private-error tests and embedded PostgreSQL migration and business tests.
- PGlite applied migrations 001–006 with existing identities, test customers and assigned branches. Tested local/linked student profiles, consent, duplicate link prevention, branch/tenant permissions, no direct table reads, immutable published course versions, unpublished private-video safeguard, batch capacity, installment rounding/allocation, idempotent payments and enrollments, overpayment refusal, attendance correction, existing fee snapshots after revision, suspension/reactivation, refunds, cancellation, free course expiry/extension and student deactivation.
- Sequential capacity tests are not independent concurrent Neon tests; production concurrency UAT remains. No live Neon migration, GitHub commit or Cloudflare deployment performed. Chromium executable missing in this workspace; UI rendering and live acceptance not independently tested. The existing V105.1 alignment is included.
- Private R2, actual student account sign-in, content playback/access enforcement on media requests, assignment submissions/assessments, certificates, and full localization are explicitly not implemented in this increment. Combined test plan: V106_RELEASE.md.

## V106.1 learning validation
- Full existing suite plus new SQL and media tests: 30 passing in the complete regression run; separate final API suite (3 passing, including the added wrong-cookie/internal-action test). TypeScript, Vite production build and Wrangler dry-run passed.
- PGlite migration 007 applied on top of 001–006 with prior sessions. Verified exact invite, rejection of incorrect Google subject, shared identity, separation of session types, private-by-default catalogue, separate preview, blocking publication without media, payment-pending full access denial, successful access after receipt, range coverage merge and text completion, suspension and revocation, inaccessible raw media table. R2 range/suffix/HEAD/bad ranges and no-store checked with a mock bucket; not a live R2 test.
- Live deploy, new OAuth callback, real MP4 playback and real private R2 testing still pending. No new paid service provisioned. Browser acceptance remains pending.
