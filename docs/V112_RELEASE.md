# V112 – Advanced stitching and design operations

**Prerequisite**: deployed V111 and database migrations 001–015. This patch preserves existing boutique, branch, customer, order, measurement, course, payment and stock records. Existing orders keep their saved price, promised date, stages, measurement version and payment policy. No new secrets, roles, R2 bindings, build commands or external services.

## Deployment

1. Take a verified Neon database backup or snapshot and preserve the currently deployed Git commit. Verify migration 015 is present in `tailo.schema_migrations`.
2. Run `016_advanced_stitching.sql` once using the same privileged migration role as 015. The migration is transactional. Do not run it using a runtime connection or expose the database URL.
3. Verify `select version, applied_at from tailo.schema_migrations order by version;` includes `016_advanced_stitching`.
4. Merge the patch's files into the existing Tailo GitHub repository, preserving directories, and commit/push to main. Do not delete unchanged files or replace existing runtime variables/bindings.
5. Verify the Cloudflare deployment and `/api/health` returns `{"status":"ok","release":"V112-advanced-stitching"}`.
6. Confirm owner and authorized staff can access existing stitching orders. The health route verifies the release is live, not every database feature.

## Included workflows

- **Design catalogue** (Stitching settings): select or create a garment service with a base price. Enable structured design options and configure up to eight parts, eight choices per part. For example, Neckline → Plain (₹0) or Boat (₹120); optional Sleeve → Short (₹0) or Bell (₹80). Give each required part a plain/standard choice if appropriate. Upload optional owned JPEG/PNG/WebP reference pictures; the browser compresses them into small JPEG thumbnails. Images and configurations are tenant-private. Every saved configuration becomes a new version. Old snapshots and their image references are retained. Disable structured options before switching a service to custom quote pricing.
- **New stitching order**: choose the registered customer/member, service, measurement, design choices, date, fabric/design readiness and material charge (owner only). The UI calculates the expected base + design + material charge; the database recalculates it and rejects stale or manipulated prices. Discount rules remain unchanged. No modification of accepted historical design prices.
- **Stitching board**: select branch, date range and category when category-based capacity is in use. See day commitments, working/blocked days and garment status with tailor name. Calendar configuration (owner) sets working weekdays, category-specific daily limits and expiry hours for unpaid pending reservations (0 = disabled). Booking uses the existing policy's count, category or points method. Delivered commitments count toward their promised-day capacity; cancelled orders do not. Closing a day does not cancel existing commitments. Owner can override a full or closed date only with a logged reason, not the minimum lead-day or maximum booking horizon. Staff cannot override. Calendar and server validation share the same capacity calculation.
- **Order detail**: assign an eligible active owner or authorized branch staff member; hold or resume a garment (stage advancement is blocked while held); reschedule with capacity checks and a reason. Each change is revision-checked and audited. Tailor assignment is a tracking field, not a separate login or per-tailor access restriction. Existing order payments remain owner-controlled.
- **Pending custom quote**: owner may revise the price only if the order is unconfirmed, unstarted, has no payment history or bill, and the customer explicitly agreed. New total and advance are recalculated; prior and revised values are recorded. Fixed and design-priced accepted items are not repriced.
- **Cancellation/reopening**: owner may cancel the whole order only if no garment was delivered, net payments are zero, and no bill exists. Reopening is limited to unstarted, cancelled, zero-net-payment, unbilled orders and revalidates active customer/consent, dates and capacity. It returns to pending confirmation. Existing payments/refunds remain in the ledger. Started cancellations are not reopenable.
- **Expiry**: new unconfirmed, unpaid, unbilled, unstarted reservations expire at the configured hold deadline. Expiry runs during successful authorized order/calendar calls, or use Release expired holds in the board. Not a scheduled task. First payment or confirmation clears the hold. Previously existing orders have no deadline.
- **Storefront**: structured-design services show the base price as a starting amount. Requests do not promise a final amount. Authorized staff/owner select the design in request review and verify customer agreement before converting. Server checks design version, price, capacity, permissions and active customer, just as ordinary creation. No public image references or private design configurations.

## Local acceptance

Tests cover migration 016 over all preceding migrations, V105 regression, required design parts, stale and manipulated prices/versions, preserved snapshots, permissions, blocked dates/capacity overrides, board filters, tailor assignment, hold and reschedule revision protection, payment-protected expiry, reopen and audit, custom quote revision rules, and V109 storefront registration/approval/conversion including structured design. API tests cover same-origin authenticated access and error redaction. Live browser and real production database deployment are not verified in this environment.

## Pilot checks (perform with test data during integrated acceptance)

1. Add a garment service and structured component choices; order with plain and priced choices, verify the two totals. Save a new design version and inspect the old order.
2. Configure a branch calendar, category limit and holiday. Check capacity in the new-order form, reject full or closed date as staff, override as owner with reason.
3. Assign and hold a garment; attempt stage advancement; resume and reschedule. Confirm that the order history and booking board agree.
4. Check unpaid reservation expiry without changing test-system clock: configure 1 hour, create pending order, verify it remains pending initially; after deadline refresh and verify cancellation. Ensure paid/confirmed and legacy orders do not expire.
5. Revise an unpaid custom quote before confirmation with agreed amount; verify ledger/advance and reject changes after confirmation or payment. Verify cancelled unstarted order reopen only if capacity permits.
6. Submit a customer storefront request for a configured service, confirm actual design with customer, accept, and verify order/customer view.
7. Regression: existing V105 order, payments, measurement snapshot, finance, customer views, identity and other modules remain functional. Check desktop and mobile input sizing, wrapping, loading and errors.

## Boundaries and remaining work

- Private reference thumbnails only (approximately 30 KB decoded, maximum 500 per boutique); no original photo archive, delete/cleanup or customer self-configuring gallery.
- No general draft editing, partial garment cancellation or credit-note/reversal workflow. Manual payment/refund ledger remains.
- No automated expiry cron, per-tailor scheduling/resource capacity or push reminders. Calendar tracks promised delivery dates, not minute-by-minute machine allocation.
- New detailed UI fields remain English; full Kannada localization is part of remaining platform work.
- Next planned development: advanced learning, commerce/finance and platform completion, then integrated testing, security and recovery checks before pilot.
