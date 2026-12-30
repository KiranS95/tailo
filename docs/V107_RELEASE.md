# Tailo V107 — Products, Inventory and Shop Orders
Incremental patch for V106.2.1 (email watermark). Existing Google sign-in, R2 media and stitching/course APIs are retained. Production has not been modified by this package.
## Deploy
1. Backup/check Neon tailo-dev before changes. As the database owner, run only db/migrations/010_products_inventory.sql in the existing database. It is transactional and requires migration 009. Do not rerun earlier migrations. Verify:
   SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;
2. Extract the ZIP; merge its folders into the root of KiranS95/tailo main, preserving all other files. Commit. The patch intentionally omits wrangler.jsonc and secrets. Do not replace the existing TRAINING_MEDIA R2 binding or DATABASE_URL / ADMIN_DATABASE_URL / BOUTIQUE_DATABASE_URL.
3. Wait for Cloudflare Workers Builds. GET /api/health should return {"status":"ok","release":"V107-products-inventory"}.
4. Sign in to Boutique workspace, Vani Creations. Products, Inventory and Shop orders appear for owners and products.manage roles.
## Main workflow
- Create category "Fabric"; product "Cotton lining"; variant "Red", SKU COT-RED, unit metre, selling ₹100, cost ₹60, low threshold 2. Use optional JSON attributes e.g. {"Color":"Red"}. Categories/products/variants can be deactivated; existing history retained. Unit and parent cannot change once created.
- Inventory, Main branch: record opening 10 metres (reason "Test opening"). Physical 10, reserved 0, available 10. Transfer or record receipts/adjustments with a reason; availability excludes active holds and paid orders.
- Shop orders: create reservation of 3 metres, hold 24 hours, total ₹300. Inventory shows physical 10, reserved 3, available 7. Attempt reservation of 8 metres: rejected.
- Record actual ₹300 cash/verified UPI receipt, then Confirm collection. Stock becomes physical 7, reserved 0, available 7. Payment marked manually; no gateway.
- Cancel unpaid order to release stock. Paid cancellation and full intact return use explicit refund acknowledgment/reference, owner-only. Returns restore saleable stock; damaged returned goods require a separate damage movement. Partial returns/refunds and supplier PO are not in this increment.
- A paid order holds stock until collection/cancellation. Unpaid holds expire automatically for availability purposes (derived status).
- Branch-assigned shop staff can view catalogue, receive stock, transfer only between authorized active branches, make reservations, receive payments and collect authorized orders. Only owner sees purchase cost, edits masters, adjusts stock and issues refunds. No direct database table permissions for runtime roles.
## Still planned
Public customer storefront, online purchase-request submission, photos/media, partial payments/returns, supplier procurement, cross-module finance/GST, complete Kannada field translation and comprehensive live UAT. This core release includes staff-operated purchase requests, not public checkout. Latest 100 ledger records shown. No changes to private course video access.
## Verification
TypeScript, production Vite build, local PGlite migration/stock transaction test and same-origin authenticated API tests. Live Neon/Cloudflare test to be completed after deployment.
