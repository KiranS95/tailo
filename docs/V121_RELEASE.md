# Tailo V121 — Custom operational report layouts

Increment on V120. Partial implementation of FR-027. Existing reports and source calculations are unchanged. No new secrets, bindings, R2 buckets or paid service.

## Deploy
1. Back up Neon and keep the current V120 commit.
2. Verify migration `024_product_catalogue_media` exists in `tailo.schema_migrations`. Execute `db/migrations/025_custom_report_layouts.sql` once as the migration owner. It is transactional and requires 024. Do not rerun if 025 is already recorded. Do not drop existing tables.
3. Verify `SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;` contains `025_custom_report_layouts`.
4. Extract the ZIP into the existing Tailo repository (preserve directories), commit/push main, and wait for Cloudflare. GET /api/health should return `{"status":"ok","release":"V121-custom-report-layouts"}`. The endpoint does not confirm migration or business-flow success.

## Workflow
- In the boutique workspace, Reports → Operational reports → Delivery deadlines, Student fee dues, Stock alerts or Repeat customers → Customize report & saved layouts.
- Set the existing branch/date/search/low-stock filters. Choose displayed columns, move a column up/down, remove or add a column back, or reset columns to the report default. At least one column must remain. Run report, then Export current page (CSV). The table and CSV share the displayed column selection and order; result page size remains 100.
- Give the layout a unique name and select Save layout. Select a saved layout to restore the exact filters and dates and column order, then Run report. Dates are absolute, not rolling. Change filters or columns and Update layout; change its name and Save as new to create a copy. Deletion removes only the saved preference, not any business data. Reload layouts after a stale update/conflict. Choosing a layout clears prior report results.
- Layouts are private to the login and boutique, names are case-insensitively unique across report types, maximum 20 per user per boutique and 80 characters per name. Users with reports.view permission or owner access continue using existing report rights. The saved layout cannot grant report, branch, or cross-tenant access. Layouts for a branch no longer permitted are hidden; reauthorization is needed to modify/delete that branch's layout. Report runs recheck permissions every time. No SQL/query entry, joins, raw PII, report result storage, or expanded finance/report entitlements. Updates and inserts respect expired subscription restrictions; deleting accessible saved preferences remains available.

## Pilot acceptance
- Owner: choose stock alerts, select allowed branch and filter, remove a column, reorder two, run report, export current page and compare columns and values. Save layout, sign out and back in, load it and run again. Rename/update, copy and delete; compare with standard reports.
- Staff: create a layout for assigned branch; verify owner and another staff account cannot see that layout. Check wrong tenant/branch permissions and revocation. No unrestricted columns or arbitrary queries. Test stale revisions across two tabs, duplicate names and maximum count.
- Check English/Kannada and narrow-screen keyboard usability. Check date validation for deadlines and repeat customers. Validate totals against stitching, training and stock data.
- Not included: full-result export or Excel/PDF, custom grouping/sorting across all rows, dashboard widgets, added data sources, shared layouts, relative-date filters or custom formulas. Finance reports are unchanged.

## Automated validation
Local tests cover migrations, existing report calculations, metadata allowlists, persistence, private scope, branch revocation, unauthorized access, unique names, stale revisions, layout limit and HTTP errors. No production changes or live UAT performed.

Validation result: 68 passing tests, TypeScript check, Vite production build and Wrangler deployment dry run passed. No local Chromium executable was available for a browser interaction test; desktop/mobile visual and live database acceptance remain outstanding.
