# Tailo V108 — Finance, Billing and Reports
Incremental patch for deployed V107. No external payment gateway or new infrastructure.
## Deploy
1. Back up the existing Neon database. As owner run ONLY db/migrations/011_finance_billing_reports.sql (requires migration 010). Verify SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;
2. Extract patch ZIP into the root of the existing GitHub main branch. Merge changed folders, do not replace the whole repository. Commit all changes. Keep existing wrangler.jsonc, R2 binding TRAINING_MEDIA, database and OAuth secrets unchanged.
3. Wait for Cloudflare deployment. GET /api/health returns {"status":"ok","release":"V108-finance-billing-reports"}.
4. Boutique workspace: Finance & billing and Reports. Owners have both. Staff with finance.view can read transactions/bills only within assigned branches; reports.view allows aggregate summaries only. Finance entry/reversal/bill issuance is owner-only.
## Features and acceptance
- Finance register includes stitching, course and shop receipt/refund rows from the actual source tables (not copied). No additional manual entry for the same receipt.
- Filter by authorized branch, source, method, and date (IST date). Reports aggregate the exact same signed ledger. Export current transaction/billing page as CSV and aggregate summary as CSV. Export text is formula-escaped.
- Additional manual income and expense entries with transaction date, category, description, method and reference. Correction is a new opposite entry on the current date; original retained. Duplicate identical idempotent entry request and reversal are protected.
- Current confirmed stitching and active/suspended course receivables, plus separate pending stitching and unexpired shop reservation totals. These current balances do not use the receipt date or payment method filters. Cancelled/returned/expired commitments excluded.
- Permanent non-tax bill snapshot per eligible source document, tenant-wide calendar-year serial INV-YYYY-NNNNNN, issuing transaction uses tenant lock and unique constraint. Totals and line snapshots are immutable, current status/paid/balance shown separately. Open existing bill rather than issuing again. Print/Save PDF uses browser print. Receipt uses source transaction ID, date and amount; current party name/linked bill displayed from source. Negative payments produce refund acknowledgment. Receipts can be viewed by permitted staff; manual income/expense uses voucher.
- Example: ₹500 stitching order with ₹250 paid; ₹1,000 course with ₹400 paid; ₹350 collected shop sale refunded ₹350; ₹120 rent; ₹20 additional income. Cash inflow ₹1,020; cash outflow ₹470; net cash flow ₹550; confirmed receivables ₹850. One can verify each register row and compare by branch/method.
- Source receipt and refund changes still use the original module. Shop returned bill retains original immutable total with returned status, not an active receivable.
## Scope and limits
This is cash-flow tracking, not statutory double-entry or accounting profit: historical cost-of-goods sold and accruals are not yet snapshotted. Commercial bills are non-tax, not GST invoices. Statutory GST, formal credit notes, custom fiscal/branch series, independent receipt snapshots, supplier payable accounting, cash drawer opening/closing, full accounting P&L, automated notifications, subscription plans/renewal/expiry enforcement, saved/custom report builder and other operational reports are outstanding. No online payment gateway. UI English with Kannada nav; full translation later. No unapproved tax rates inferred.
## Verification
Local PostgreSQL-compatible migration integration and API security tests, TypeScript and production Vite build. Live migration and UI acceptance pending.
