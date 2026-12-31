# Tailo V115 — Platform enhancements

Increment on V114. Existing Google OAuth, administrator and staff authenticator requirements, R2 course playback/email watermark, business permissions and payment flows are unchanged. No additional connection string, secret, bucket, paid service or external notification provider is required.

## Deploy
1. Back up Neon and record the currently deployed revision. Run only migration 019_platform_enhancements.sql after 018, using the migration owner, not a runtime role. It is transactional.
2. Verify `SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;` includes 019_platform_enhancements.
3. Extract the patch at the existing repository root, preserving folders; commit and push to main. Do not overwrite secrets/configuration.
4. GET /api/health should return {"status":"ok","release":"V115-platform-enhancements"}. Health does not establish DB migration or browser acceptance.
5. Review the navigation and confirm the scenarios below.

## Notification inbox
- Signed-in customers and students can open Notifications, see unread count, view newest-first 50-event pages, mark one or all visible notifications as read. Use Refresh to update; no polling, OS/browser push, email or WhatsApp sending.
- A boutique owner can turn off future customer/student notices separately in Security & notifications. Both are on by default. Settings use an optimistic revision. Existing notices remain until an approved retention procedure is implemented; past business events are not backfilled.
- Customer notices cover own registration decisions, request decisions, linked stitching order stage/status/due changes, payments/refunds and linked shop reservation/collection/payment/return events; student notices cover enrollments, status, fee, assessment and certificate events. Messages intentionally contain only generic event labels and boutique/time, not fees, personal measurements, evidence, raw notes, media links or exact order references. See existing authorized history for details.
- Business notices are generated only for currently linked approved customer or active accepted student. Reading/marking checks current account/profile/tenant association. Registration notices are restricted to the account whose registration was processed. Revoke access and recheck existing notifications. Another account must never see or mark them.
- Notification insertions share the source transaction. No separate delivery queue; business transaction failure rolls back the event. Multiple notices from distinct changes are intentional.

## Security, audit and help
- Super Admin → Security & audit; Boutique workspace → Security & notifications; signed-in customer/student → Security controls. Show current expiry and count of other active sessions for that account and portal. Confirm Sign out other sessions to revoke them, including incomplete sign-in sessions where present, without terminating current session. Scope is this portal/account, not all applications, people, staff or tenants; a new legitimate login remains possible. Staff must not access owner audit/settings.
- Audit viewer: super admin with verified MFA can view platform-wide metadata; boutique owner can view only own boutique audit metadata. Filter IST date (up to 366 days) and event/entity text, page 100 records and export the visible page. No raw audit payloads, reasons, credentials, cookies or encrypted values. Export guards formula cells. Existing audit events are retained.
- New screens and help use English/Kannada, based on the existing language selector, including notification labels. This release does not translate all older screens, data entry, course content or raw audit event codes. Help points to Google account recovery; no replacement password/OTP login or MFA reset mechanism is introduced.

## Acceptance and operational safety
- Confirm owner and staff navigation; owner setting toggle while creating a new event; check both existing and future notices, unread/mark all, separate account and boutique isolation, ownership/learning access revocation.
- In two browsers, sign in as the same user to the same portal, revoke other sessions and re-open the protected page in the second browser. The active browser must remain signed in. Admin MFA must remain required. Other portals must not be revoked by the action.
- Check audit date, filter, CSV (visible page only), owner tenant isolation and staff access denial. Check Kannada and mobile layout; verify earlier order, commerce, learning and storefront workflows.
- No automatic deletion or recovery bypass. Before launch agree data retention per record type, backup schedule/RPO/RTO, independent restore drill, admin and staff MFA recovery verification and incident handling. Keep database owner separate from runtime and never publish connection credentials. Confirm GST rules and remaining business scope separately.
- Local database and Worker tests are not live Neon or Cloudflare/browser acceptance.
