# Tailo V122 — Operational report exports

Increment on V121; addresses part of FR-027. No new Cloudflare bindings, secrets, dependencies, paid services, or storage requirements. Reports retain approved data sources and branch/tenant restrictions. The migration replaces the existing report function in place and preserves normal page size, filters, output fields and calculations.

## Deploy
1. Back up Neon and retain the preceding V121 Git commit.
2. Verify `025_custom_report_layouts` is recorded in `tailo.schema_migrations`. Run `db/migrations/026_operational_report_exports.sql` as migration owner once; skip if its version is already recorded. The transaction requires 025. Do not drop tables or recreate roles.
3. Check `SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;` for `026_operational_report_exports`.
4. Extract the V122 patch into the existing Tailo repository preserving folders. Commit and push main. The health endpoint should return `{"status":"ok","release":"V122-operational-report-exports"}`. This confirms the Worker version, not the database migration or functional UAT.

## Workflow
- Reports → Operational reports → Delivery deadlines, Student fee dues, Stock alerts or Repeat customers. Choose filters and customize columns (or select a saved layout), then Run report. The Current page CSV action remains available.
- All matching CSV exports all matching rows from a fresh, single server query using the last applied filters and current selected column order, not only the visible page. CSV is UTF-8 with BOM, quoted text, and spreadsheet formula-starter protection. Numeric values are numeric; CSV readers may still infer text types, so use XLSX when leading zeros must be preserved.
- Excel (.xlsx) produces a real OOXML workbook with a Report sheet, numeric amounts in rupees, typed text (not formulas), Kannada/English headers, frozen header and filter controls. Details sheet contains boutique, branch, exact applied dates when applicable, search, low-stock filter where applicable, client generation time in IST, and matching row count. No macros, external links or third-party spreadsheet library/service.
- Prepare print / PDF loads the same fresh dataset, then Print / Save as PDF opens the browser print dialog. The print-only document includes boutique, report scope, header, row count and KiMis Digital logo. Uses A4 landscape print CSS and repeated table header; browser settings, installed fonts and platform print/PDF support determine final pagination and rendering. This is not a direct server-generated PDF download.
- Each full export re-runs the report with session, permission and branch checks. No stored exported files, new R2 objects, private personal fields, purchase costs or arbitrary SQL. Users may retain downloaded report files and should handle them privately. Existing report output is not rewritten after export; changed source data can make the fresh export differ from an earlier page, so refresh the report when reconciling.
- Limits: up to 2,000 matching rows and 4,000,000 bytes of database JSON per export. A larger result fails with a filter-narrowing message, never silently truncates. Current page exports stay at 100 rows. Finance reports and their existing exports are unchanged.

## Pilot acceptance
- Test all four report types with branch/date/search/low-stock filters and a customized saved layout; compare first 100 rows and full export, monetary values, column order and exact dates against source records. Check zero-row export, 101+ matching rows, exactly 2,000, and >2,000 refusal.
- Open Excel in desktop Excel/LibreOffice: confirm SKU leading zeros, numeric balance/fees and Kannada characters. Check dangerous-looking text remains literal (no executable formula), and CSV opens without malformed columns. Check file names and repeated export actions.
- Prepare print/PDF; verify only report content, logo, scope, table, page breaks, long labels, Kannada, margins and readable print on desktop/mobile. Confirm full pages appear through browser Save as PDF where supported; close the prepared report.
- Verify report viewer cannot export unassigned branches or another boutique; revoke permission/branch before a new full export and verify access denied. Test loss of connection. Existing layout CRUD, report pagination and other modules remain unchanged.
- Global custom sorting/grouping, dashboard widgets, unrestricted large exports, direct server PDFs and new finance export formats are not included in V122. Live production UAT remains outstanding.

## Validation
- 71 automated tests passed, including previous migrations and module regressions; specifically verified all report calculations match report/export results, >100 row export, exact 2,000 boundary, overflow rejection, cross-tenant/branch access, branch revocation, formula-safe CSV and OOXML structure.
- Independent Python openpyxl opened the generated test XLSX successfully: Kannada, text SKU with leading zeros, literal formula-like text, numeric currency format, Details and frozen header verified. ZIP CRC check passed.
- TypeScript check, production build and Cloudflare Worker dry run passed. Local Chromium launcher lacks the executable, so real browser interaction/print pagination was not tested. No live deployment, Neon modification or user data extraction by the assistant.
