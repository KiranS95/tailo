# V105 — Stitching orders (development increment)
 
## Upgrade
1. In Neon SQL Editor, on tailo-dev / production / neondb, use the migration-owner role used for 001–004. Confirm database/branch and take a recovery checkpoint through the existing backup procedure. Apply **only** db/migrations/005_stitching_orders.sql once. It is transactional; it adds tables, a measurement composite unique constraint, restricted functions, and the migration record. It does not modify/delete customer measurements or existing business records.
2. Verify:
   ```sql
   SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;
   SELECT has_function_privilege('tailo_boutique_runtime','tailo.v105_orders(text,uuid,text,jsonb)','EXECUTE') AS orders_access,
          has_table_privilege('tailo_boutique_runtime','tailo.stitching_orders','SELECT') AS direct_orders_read,
          has_function_privilege('tailo_admin_runtime','tailo.v105_orders(text,uuid,text,jsonb)','EXECUTE') AS admin_orders_access;
   ```
   Expect five versions ending 005_stitching_orders, true/false/false.
3. Extract repository ZIP locally, upload contents (not ZIP or an enclosing folder) to GitHub KiranS95/tailo, main. Preserve dotfiles and existing worker secrets. Wait for automatic Cloudflare build and deployment. No additional secrets/roles required; keep the existing BOUTIQUE_DATABASE_URL and APP_ORIGIN.
4. Check /api/health returns release V105-stitching-orders. Open /boutique and sign in as Vani Creations owner.

## Acceptance walkthrough (synthetic data)
- Stitching settings → Add service: Blouse stitching, category blouse, measurement template Blouse, fixed INR 500, capacity points 1, active. Add another service for a named design or quotation if desired.
- Configure branch default workflow, manual confirmation, count capacity 20, all readiness requirements, percentage advance 50%, gate before start. Settings are per branch and snapshotted onto each new order.
- Stitching orders → New order: Main Branch, Ananya Rao. Choose Blouse stitching for Ananya (measurement version 2) and a second garment for Isha (select measurement later), future promised dates, customer fabric, notes. Mark fabric pending, design finalized; save. Total INR 1,000. 
- Confirm the order; try starting the first garment, expect readiness rejection. Mark fabric received and attach measurement version 2. Record cash INR 500 in manual ledger. Start first garment; advance through every configured stage, mark ready then delivered. Header should show partially delivered. Other garment remains independent.
- Save a new customer measurement via V104, then reopen order: its selected V2 values remain unchanged. Change service price in settings; existing order price stays INR 500 per item.
- For an unstarted order with zero net receipts, owner can cancel using a reason; capacity should become available. If receipts exist, record an actual refund first. Once work begins, cancellation is not supported in this increment.
- Verify a staff role with orders.manage can access assigned branch orders but cannot configure settings, apply discount, quote custom price, or record financial transactions. A customer-only role cannot access orders. Test with synthetic users only.
 
## Implemented in this increment
- Tenant/branch-scoped garment service catalog with fixed prices, named design prices and owner-entered custom quotes; price snapshots and stale-price checks.
- Multi-garment order with independent family member, versioned measurement, price, fabric ownership, design notes, due date, stage, partial delivery and order history.
- Separate manual/automatic confirmation; configurable fabric/design/measurement readiness and fixed, percentage, full or no required advance, with confirmation or start gate.
- Daily count, per-category count (same configured limit per category), or workload points capacity; minimum lead days, atomic reservation including pending orders, owner cancellation before work starts releases capacity.
- Owner-recorded and independently verified cash/UPI ledger, signed refunds with reason, INR paise integer precision, idempotent payment IDs and order IDs. No gateway. Staff orders role sees aggregate balance only.
- New fields are initially English with Kannada navigation and selected labels. All screens use existing Tailo shell and KiMis Digital footer.

## Explicitly remaining for stitching
- Full component-level design options and gallery/images, required parts, quote revision/acceptance, tax and invoice/receipt generation, initial draft editing, after-start cancellation/reopen/on-hold, item rescheduling, actual tailor assignment, branch calendar/holidays/blocks, reservation expiry, per-category individual limits, authorized capacity overrides and dedicated calendar/board reporting. The current order list exposes next due date and delivery counts, not a full booking calendar. Pending orders reserve capacity until cancelled; no automatic expiry yet. Existing commitments remain immutable. Full Kannada copy and visual UAT pending. Customer account linking and self-service remain separate milestones.
- These requirements remain in the roadmap; do not use real customer/financial records until pilot UAT, security and recovery checks are complete.

## Rollback
If UI issues occur, use Cloudflare to roll back to V104 code; the additive database schema may remain. Do not delete tables or reverse migration on a database containing orders. Restore only with a tested backup and explicit approval.
