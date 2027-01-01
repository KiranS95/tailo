# Tailo V116 — Operational reporting and performance
Increment on V115. No new secret, external service, R2 or Cloudflare binding. Payment remains manually verified. Existing finance and audit reports remain unchanged.

## Deploy
1. Back up Neon and retain the V115 Git commit. Run only `020_operational_reports.sql` using the migration owner after 019. It is transactional.
2. Verify `SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;` includes 020_operational_reports.
3. Extract the patch into the existing repository root, preserving folders, commit and push to main. Do not change runtime secrets, bindings or OAuth.
4. GET /api/health must return {"status":"ok","release":"V116-operational-reports"}. Health confirms the Worker release, not the completeness of a database migration or UI acceptance.

## Boutique workspace — Reports
- Operational reports / Finance reports toggle. The existing finance summary remains available. Select report, branch, applicable dates and search, then Run report. Page through 100 rows at a time; export the visible page as UTF-8 CSV for Excel (formula-like strings are escaped). Date ranges are IST and max 366 days apart. Report data is live per request, not a frozen multi-page snapshot. No arbitrary SQL, personal contact details, customer names, student IDs, media URLs or purchase costs.
- Delivery deadlines: one row per branch and promised date. Current garment statuses: pending confirmation, confirmed unheld undelivered, confirmed held undelivered, delivered, cancelled. Overdue is a subset of noncancelled undelivered with promised date before today. Date filter is promised date rather than order creation. Confirmed/unheld is not a claim that work has started. May include future dates up to 366 days ahead.
- Student fee dues: one row per branch and course version; current active/suspended enrollments, excluding cancelled. Fee is the enrollment fee net of agreed discount, paid net of recorded refunds, balance is unpaid fee, due is due installments through today minus paid, floored at zero per enrollment. Includes expired access if enrollment not cancelled, because outstanding obligations remain. No date range applies to this current snapshot. Does not generate or collect payments.
- Stock alerts: one row per active variant and active branch, physical quantity from movements less paid/valid reserved holds, available at or below reorder level flagged as low. Switch off Low stock only to include all active SKUs. Never sum incompatible units. No historical stock-as-of report.
- Repeat customers: per branch and order creation date window. Counts customers linked to confirmed noncancelled stitching orders and collected shop orders, including partially returned but excluding fully returned sales. Repeat means two or more qualifying orders in the branch during the selected period. Unknown walk-ins excluded; same customer in two branches counted separately. Does not expose identities. Report is current order states, not a historical snapshot.
- All based on current source-of-truth records, no extra business writes. Owner or staff with reports.view; data limited to authorized branches. Owners can see historical inactive branches except the active-only stock report. Server enforces tenancy, branch and permission; no direct reporting table access. This adds report aggregates to existing reports.view, not individual customer/student information or finance transaction controls.
- Operational report controls/headers are English/Kannada; business-entered names and older modules are not fully translated. CSV is visible page only; no full Excel workbook/PDF or user-defined reports in this increment.

## Performance
Portal pages loaded through React lazy route entry points, with loading state and explicit reload on chunk/render failure. Public home no longer eagerly imports every protected portal. Shared modules and admin/boutique dependencies can still share chunks; bundle sizes are measured at build time, not actual network latency. Auth and private video endpoints unchanged. No offline queue, no automatic retries or service worker introduced.

## Pilot acceptance
1. Owner: compare delivery deadlines with board and stitching order; check overdue and cancellation separately. Compare fee dues against enrollment payments and installments. Stock: set two relevant reorder levels, reserve goods, run report, compare physical/held/available with Inventory.
2. Make two registered orders and one unlinked walk-in; check repeat count (same branch, creation date). Return all items in one sale and verify it no longer qualifies. Check date and branch selection.
3. Staff with reports.view assigned only to branch B2 can load branch B2, cannot see the main branch or an unrelated tenant. Staff without permission cannot call report endpoint. Existing read permissions and report roles unchanged.
4. Export a page. Check rupees, decimal quantities, UTF-8 Kannada headings and filters. Test with 101 rows so Next works; live writes can shift page boundaries.
5. Reload each public/admin/boutique/student route, verify public branding and Google authentication, paid private playback, and responsive mobile controls. Test using actual Chrome and mobile network. Live acceptance must precede production use.
