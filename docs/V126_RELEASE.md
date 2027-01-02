# V126 — Garment-wise material issue and costing

## Deployment
Back up Neon first. Apply 030_garment_materials.sql once as the migration owner after migration 029. Verify the migration in tailo.schema_migrations. Extract the V126 patch into the repository root, preserving file paths. Commit and push main; wait for Cloudflare. GET /api/health returns {"status":"ok","release":"V126-garment-materials"}. A healthy deployment does not prove the migration or production acceptance.

## Confirmed decisions
- Deduct actual stock **when issued for cutting**, not at order creation or confirmation.
- Boutique owner and staff with the existing Products and stock (products.manage) permission may record and read operational material movements in assigned branches. Only owners can see purchase-cost snapshot amounts in the material UI and approve corrections of previously recorded return/waste events. No other role gains permission.
- Use weighted average purchase cost. The defined basis is the branch/SKU's historical net supplier receipts (receipts less supplier credit quantity and amount), captured on the issue date/time. The cost snapshot is round(actual qty × net purchase amount / net purchase quantity), without rounding the intermediate unit rate. This is a historical purchase-cost estimate, **not** a perpetual weighted-average inventory valuation, COGS ledger or statutory accounting entry.
- Boutique-configurable individual roll/batch tracking is approved but is **not** implemented in V126. V127 will address roll identities, opening stock reconciliation, purchase/transfer/sale/adjustment/return consistency and configuration before enforcing individual-roll selection.

## Workflow
1. In Inventory, select the branch, open Garment materials → Garment material issue & history, search by order number, service or wearer. Owners and staff with both orders.manage and products.manage can also open Garment materials on individual order cards. Cancelled garments have separate material history.
2. Choose a confirmed, unheld, non-delivered garment at stage 0 (before work) or stage 1 (first configured work stage, normally Cutting). Enter actual quantity physically issued from an active stock SKU; enter a reason and confirm it is boutique-owned. A customer-supplied main fabric can have boutique-supplied lining/accessories issued separately. Booking, confirmation, closing the cutting stage and delivery never automatically change material stock.
3. Stock uses the existing unit rules (metre/kg up to three decimals, pieces/sets/rolls whole). Available stock excludes reserved shop stock. All material mutations and existing movement/receipt transactions serialize by boutique lock. Each successful request writes a unique issue/adjustment ID and stock movement in one transaction; replay with the same ID is rejected. Refresh after unclear request outcomes to avoid recording a second physical event using a new ID.
4. Owner sees original issue cost, weighted receipt basis and net issued cost for each garment. If no net supplier receipt evidence exists for the SKU/branch (e.g. only opening/manual stock or transfer), the cost stays unavailable, not zero or a guessed master price. A fully returned uncosted issue has no remaining uncosted quantity. The known total is marked partial if any retained issue is uncosted. A branch with supplier evidence uses that historical average even if some stock arrived through other movements; this is an estimate, not a valuation of individual units. Future supplier receipts/credits never rewrite existing issue cost snapshots.
5. Return unused material only when physically reusable and restored to boutique stock. Return is limited to original issue quantity less prior net returns and waste. Cost credit is calculated by cumulative proportional rounding against the issue's original cost. Full return credits the exact original rounded cost. Waste is recorded against already issued quantity; it does not deduct stock a second time or remove the issued cost. Owner may reverse a previously recorded return or waste once, with reason and confirmation. Reversing return deducts stock only if unreserved stock is available; reversing waste adjusts the waste history only. A mistaken issue can be corrected by an actual unused return.
6. Return/waste/correction remains available after cancellation or delivery, in an active assigned branch. Whole/individual garment cancellation never assumes issued fabric has returned. V124 archived item IDs keep material history accessible; a cancelled whole order with any actual issue history cannot reopen into a mutable draft. Create a new order if needed. Inactive branch history is owner-readable, not writable.
7. No new customer price, bill, payment, supplier balance or finance ledger entry is created by a material movement. Existing stock balance, low stock, movement report and order audit data consume the same stock ledger; order-level/garment material cost is an operational expense estimate, not a complete profit measure. The material workspace shows paginated issues and latest 100 adjustments per issue; full event history is retained. Broader material analytics and Kannada translations remain pending.

## Example
Receive one 25 m roll for ₹1,250 (₹50/m).
- Issue 0.80 m for first garment: ₹40.
- Issue 0.90 m for second garment: ₹45.
- Issue 0.75 m for third garment: ₹37.50.
Remaining branch stock = 22.55 m, total issued material cost = ₹122.50.
If 0.15 m of the first issue is physically returned, stock increases to 22.70 m, net first issue cost decreases to ₹32.50. Marking 0.10 m of a previously issued quantity as waste does not further deduct stock.

## Validation scenarios
- Pending/held/delivered or later-stage issue rejected; no automatic deduction; active branches, permissions, tenant isolation, unavailable/reserved stock, invalid quantity/unit/customer ownership, repeat ID protection.
- Roll conversion and exact 22.55 m example; weighted costs across different invoice lengths/prices, credits affecting only future issue basis, no supplier basis remains uncosted, staff cost redaction and exact rounded partial/full unused returns.
- Waste no duplicate stock deduction, owner-only correction, original and corrected records visible, stock reservation blocks return reversal; archived and whole-order cancellation preserve material records, no implicit stock reversal, no draft reopen. Check order history, product ledger and low stock reporting.
- Production desktop/mobile UI, real database and business workflow UAT remain necessary.

## Automated validation result
All 79 automated tests passed, including the complete migration stack, expanded V126 database scenarios and authenticated material API tests. TypeScript, Vite production build and Wrangler deployment dry run passed. No live Neon migration, authenticated production changes or interactive desktop/mobile acceptance testing were performed by the assistant.
