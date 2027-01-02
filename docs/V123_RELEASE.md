# Tailo V123 — Report analysis and personal dashboard

Increment on V122; FR-027. Reuses the original authorized operational report queries and export limits, without new data sources, secrets, bindings, paid services, or R2 storage. All other reports and module calculations stay unchanged.

## Deploy
1. Back up Neon and retain the V122 Git commit.
2. Confirm migration `026_operational_report_exports` exists in `tailo.schema_migrations`. Run `db/migrations/027_report_analysis_dashboard.sql` once as the migration owner, skip if the version is already recorded. The migration is transactional and requires 026. It replaces the layout function in place and creates a new preferences table without changing old layout rows.
3. Confirm `SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;` contains `027_report_analysis_dashboard`.
4. Extract the V123 patch into the existing Tailo repository, preserving directory structure. Commit and push main. After Cloudflare deploys, GET /api/health should return `{"status":"ok","release":"V123-report-analysis-dashboard"}`. This identifies Worker code only, not database migration or UI acceptance.

## Analyze an operational report
- Reports → Operational reports → Delivery deadlines, Student fee dues, Stock alerts or Repeat customers. Choose usual filters and displayed columns. Select Sort by (any displayed column), Ascending / Descending and optional Group by from the report's supported displayed dimensions.
- Group dimensions: deadlines—branch, due date; fees—branch, course, version; stock—branch, product, unit, low-stock status; repeat—branch. Grouping is presentation of identical displayed values, not a SQL aggregation or identity merge. No duplicate counting, mixed-unit arithmetic or recomputed unique customer totals.
- Run report. If sorting or grouping is selected, fetch a fresh full matching dataset from the authorization-checked V122 export query; maximum 2,000 rows / 4,000,000 JSON bytes. Oversize results fail visibly with no partial sort or silent truncation; narrow filters or use default report. Use stable numeric/text/boolean order over the entire snapshot, ascending group order and selected sort direction within each group; existing report order breaks ties. Text comparison uses a fixed en-IN collation independent of the UI language. The normal unmodified report uses original server-side 100-row pages.
- Advanced pages are slices of the already-authorized snapshot; Run report refreshes data/access. Group headings repeat at page boundaries. The current-page CSV matches visible data rows; all matching CSV/XLSX/print re-run the original report with access checks and apply ordering to fresh rows. Exports remain flat tables in grouped order with the group field visible. Excel details and print metadata identify sort/group choices. Removing the active group/sort column clears its setting and invalidates the affected result; run again. Saved layouts now persist sort and group choices with original filters and selected columns; old layouts without these fields use original ordering. No arbitrary SQL, advanced aggregate or formula builder.
 
## Personal dashboard
- Boutique workspace → Reports → My dashboard. Start with no widgets, expand Customize widgets, add up to 8, choose metric and branch (all permitted branches or a specific permitted branch), and choose period for windowed metrics. Move up/down, remove and Save dashboard. The saved configuration is private to your login within the boutique. A reload or new session restores it. Refresh values fetches live metrics with current authorization; unsaved edits do not affect displayed cards.
- Six allowed metrics:
  - Overdue garments: existing overdue counts for promised dates in the last 7/30/90 calendar days including today; today itself is not overdue.
  - Open garments due: pending confirmation, in-progress and held garments promised during the next 7/30/90 calendar days including today, excluding delivered and cancelled. This is not all historical backlog.
  - Student fees due: sum of unpaid due installments through today for active/suspended enrollments.
  - Student fee balance: sum of unpaid fees for active/suspended enrollments, including future dues; amounts shown in INR.
  - Low-stock branch items: number of active branch/variant combinations at or below reorder level; not a sum of pieces/metres/kg.
  - Qualifying orders: count of existing repeat-report qualifying stitching/shop orders created during the last 7/30/90 calendar days including today; not a platform-wide count of distinct customers.
- Windows derive from database IST date. Each value uses its own fresh bounded report call; cards may have different query times. A large result (>2,000 rows or >4 MB), revoked branch or report permission, or unavailable service displays an explicit error rather than zero. Choose a specific branch or shorter period if limit exceeded. If a saved branch becomes inaccessible, the branch name is not recovered from the preference and its value fails closed; switch/remove that widget to save. All-permitted-branches preference follows current authorization, never grants rights.
- Preferences only (no persisted actual result data): revisioned, private, row-level-security enabled table, no direct runtime table access. Max 8 widgets, each has validated UUID, metric, branch, days; order is array order. Concurrent changes conflict and can be reloaded; expired subscription blocks saving new preferences, existing authorized report reading remains unchanged.

## Pilot acceptance
1. Run grouped stock across >100 rows, sort numerical available stock descending, compare both pages to full export. Verify group remains contiguous, headings repeat, exported flat rows have group column and preserve order; check group by due/course and boolean. Prove 2,000-row boundary and refusal beyond it; default normal page unaffected.
2. Save custom layout; sign out and in, verify sort/group/columns/filter restore; load an older layout. Remove grouped field; rerun. Test two-tab stale revisions and invalid fields.
3. Add dashboard cards with one branch and all permitted branches. Compare each of the six metrics with authorized source report using exact window; verify low-stock is a branch-variant count and fees numeric. Configure, reorder, delete, save empty, reload in another session. Test 8-widget limit, permissions revoked before refresh, role and branch isolation, subscription expiry, two-tab revisions, offline/reconnect and oversized query errors.
4. Check desktop/mobile and English/Kannada, including labels/formatting and print/PDF. No new chart builder, universal report source, mixed-unit subtotal, or unbounded multi-dataset query is included; visual browser UAT remains required.

## Validation
- All 74 automated tests passed, including previous migration/module regressions, complete snapshot ordering/paging, dashboard metrics reconciled to original reports, limit and stale revision errors, expired subscription save refusal, ownership and branch revocation, and old layout compatibility.
- TypeScript check, Vite production build and Wrangler deployment dry run passed. Local Chromium executable unavailable, so interactive desktop/mobile, actual printing and live production Neon/Worker acceptance were not tested. No live deployment or data changes performed by the assistant.
