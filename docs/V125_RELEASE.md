# V125 — Purchase unit conversion

## Deployment
Back up Neon production before applying 029_purchase_unit_conversion.sql once on the existing V124 database using the migration owner, not the restricted runtime role. The migration is transactional and retains existing movement quantities, invoices and credits. Confirm schema_migrations contains 029_purchase_unit_conversion. Extract the V125 patch at repository root preserving paths, commit and push main. Wait for Cloudflare deployment. GET /api/health should return {"status":"ok","release":"V125-purchase-unit-conversion"}. Health does not by itself verify migration or workflow.

## Workflow
1. Owner → Products / inventory: create lining fabric with stock unit **metre** (not roll), price and reorder threshold in metres. Existing variants keep their stock unit; do not change historical roll-based stock to metre without a separate reconciliation.
2. Commerce & cash close → Purchases & dues → Receive purchase. Select branch, supplier and invoice reference. Add the item. Select purchase unit Roll; enter the number of rolls (whole count), the combined actual stock received in metres and the price per roll. Actual total may differ between receipts. If two rolls have different lengths, enter their combined measured length. The UI shows average metres per roll; no fixed global conversion or per-roll batch tracking is imposed. Each receipt allows one line per SKU at one billed price; individually priced rolls of the same SKU are not separately tracked in one receipt.
3. Example: 1 roll, actual 25.000 metres, ₹1,250 per roll. Purchase total and supplier dues increase ₹1,250; physical stock increases 25 metres. A subsequent 1-roll receipt of 24.500 metres at ₹1,250 increases stock by 24.5 metres, not 25.
4. Other purchase units Box, Pack, Carton are supported against available stock units; all package counts are whole. Direct stock-unit receipts still work (fractional metres and kg up to 3 decimals; piece, set and roll stock counts are whole). Purchase lines retain original billed unit/count, stock unit/actual total received and exact price per billed unit in paise. The effective per-stock-unit rate is not rounded or posted as inventory valuation. No product price or reorder level is automatically changed.
5. Supplier return continues to use actual stock units, not packages. Credit is proportionate to the original invoice line amount and returned against that receipt; cumulative paise rounding preserves the full original amount on complete return. Unreserved available stock and original receipt quantities limit returns. Confirm actual refunds separately under existing rules.

## Controls
Owner-only, active branch, tenant and subscription checks continue through the existing atomic authenticated receipt transaction; duplicate receipt IDs, supplier references and SKU lines are rejected. Invalid unit/count/quantity and changed stock unit are rejected server-side. Direct legacy API requests remain compatible. The new action is unavailable on older database versions, preventing silent accounting in the wrong units. All receipt rows are migrated with purchase unit and count equal to their original stock unit and quantity. Purchase-unit cost now denotes the price of the invoiced purchase unit; the detail UI labels it explicitly. Existing supplier credit and financial balance formulas are unchanged.

## UAT
- Receive 1 roll of 25 m, then 1 roll of 24.5 m; check stock, exact total, detail and supplier dues.
- Receive boxes of pieces (whole stock counts), mixed lines and direct fractional metre/ kg receipts.
- Verify invalid fractional package counts, fractional pieces, zero quantity, duplicate submissions, cross-tenant/branch attempts, and partial/full proportional credits.
- Check desktop and mobile receipt fields, purchase detail and previous records.

## Boundaries
This release implements receipt conversion only. Garment-linked material issue, actual consumption, unused returns/waste, role rules and stock valuation require the queued policy decisions; there are no automatic garment deductions, roll/batch identities, new costing postings or finance changes. Existing manual stock consumption remains available.

## Validation
TypeScript, production build, all 78 automated tests, and Wrangler deployment dry run passed. The commerce fixture migrates a populated V124 database, verifies original receipt history, then exercises package purchase and direct stock-unit receipts, exact invoice costs, proportional partial/full returns, invalid input, duplicate rejection and access boundaries. The remaining full-schema fixtures also apply migration 029. Live database deployment and interactive desktop/mobile UAT have not been performed by the assistant.
