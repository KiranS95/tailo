# Tailo V117 — Stitching draft amendments
Increment on V116. No new secrets, external services, R2 changes or Cloudflare bindings. Existing manual financial recording remains unchanged.

## Deploy
1. Back up the current Neon database and retain the V116 repository commit. Run only migration `021_stitching_draft_amendments.sql` as the migration owner after migration 020.
2. Verify `SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;` includes 021_stitching_draft_amendments.
3. Extract the patch into the repository root, preserving folders, commit and push to main.
4. GET /api/health must return {"status":"ok","release":"V117-stitching-draft-amendments"}. Health confirms the Worker version, not production database migration or full UAT.

## What changes
- Owners open a pending stitching order and select Edit pending order. Add one new garment, replace one existing garment, remove one existing garment (at least one must remain) or edit notes and discount. Explicit customer agreement and a reason are required for every amendment; this is the owner's recorded confirmation, not an electronic customer signature.
- Existing order ID, number, customer, branch, original workflow/payment policy and reservation expiry remain unchanged. The new total is computed atomically from item prices less discount, and the existing advance policy then applies to that total. An amendment does not itself confirm the order or record payment.
- New/replacement garments use current active service, current design version and price, validated family/measurement and current scheduling rules. A replacement excludes the previous line from capacity, retains its item ID and increments its revision, but clears the old tailor assignment/hold; the owner reselects readiness. A removal releases capacity immediately. The old line remains in the protected amendment audit snapshot. Server checks discount, item count, price, dates and capacity; owner override requires reason and audit.
- Only active, consented, unconfirmed, unstarted, uncancelled, unexpired orders with no payment history or bill can be edited. Even a fully refunded payment blocks this editing path. The owner can use the previous cancellation/reopening workflows subject to their rules. Staff cannot amend. Add/replace requires current stitching entitlement; remove/header lets owners resolve existing pending commitments.
- Every amendment stores complete before/after order and affected item snapshots privately, order history/audit event and a generic in-app customer notice for approved linked accounts who have not opted out. Replacing a garment can also trigger an existing reschedule/hold notice if relevant. Owner detail shows the most recent 100 amendment summaries; historical records are retained. No raw table access for runtime roles.
- Version digest prevents stale changes; operation UUID + exact payload fingerprint makes an identical retry idempotent. A changed payload needs a new amendment reference and fresh version. If a response is uncertain, refresh/reopen to check actual history.
- This release does NOT allow confirmed/started/paid/billed garment edits, post-confirmation individual garment cancellation or credit-note adjustments. These need agreed financial rules. Editor follows the existing English stitching-module controls; full Kannada localization and responsive live UAT remain outstanding.

## Acceptance scenarios
1. Owner, manual confirmation: create pending order for Ananya Rao with blouse, add a second garment, replace first with current structured design pricing, remove second, edit notes and discount. Check the amount, order number, original hold and amendment history after each step.
2. On a fully reserved day, adding another garment fails unless a valid owner override is recorded. Same-day replacement does not double-count the old reservation. Removing a line releases its capacity.
3. Open the same order in two browser tabs: save from one, stale attempt from the other must fail. Try an old design price. Retry an identical amendment request without creating a duplicate.
4. Check one remaining line cannot be removed. Confirm an order, record a payment (including a full refund), and verify editor unavailable. Test cancelled, expired and billed orders, staff and separate tenant rejection. Confirm existing order workflow and reports remain functional.
5. For a linked customer, verify the generic amended notice and updated order totals. Test the owner editor and histories at desktop/mobile widths. Production acceptance and backup/restore remain separate from local automated tests.
