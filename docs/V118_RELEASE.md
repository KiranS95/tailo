# Tailo V118 — Public design gallery and customer-selected stitching requests
Increment on V117. No new secret, paid service, database connection, R2 bucket or Cloudflare binding. Existing images remain private by default.

## Deploy
1. Back up Neon and retain the V117 Git commit. Run `022_public_design_gallery.sql` as the migration owner after migration 021. This migration is transactional; if the previous function definitions are not the expected ones it rolls back rather than replacing unrelated code.
2. Verify `SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;` includes 022_public_design_gallery.
3. Extract the patch into the existing repository root preserving folders, commit and push to main. No runtime secret or OAuth changes.
4. GET /api/health must return {"status":"ok","release":"V118-public-design-gallery"}. Health indicates the Worker version, not database migration completeness, actual UI acceptance or production security testing.

## Boutique owner
- Stitching settings → Design catalogue & component prices. Configure a service and save its required/optional parts, option prices and optional owned reference thumbnails as before.
- Click **Publish saved version** and explicitly confirm permission to show the saved design options and pictures publicly. Only active, enabled, non-quote services may be published, and the plan must allow stitching. A saved design version and any existing photos are NOT automatically public on migration.
- Public availability additionally requires active boutique, published storefront, stitching requests enabled and valid stitching entitlement. Directory listing is not required (existing direct storefront links still work).
- Click Unpublish gallery to withdraw. Saving a new design version or deactivating the service revokes publication; reactivation/new version needs explicit consent. Closing the storefront temporarily hides all galleries. Base price changes are reflected by the next gallery fetch; stale submitted prices fail server validation.
- Reference images are small JPEG thumbnails, not original photos; only images actually referenced by a published option are available through its boutique/service/current-version/option URL. No public arbitrary image ID or private historical image access. Responses are not cached; people can still save or screenshot any publicly shared photo. Publish only appropriate images with authorization.
- Owner-only publication state and audit events. Old design versions, photos and accepted order snapshots remain retained and private; unused image storage cleanup and large originals are outside this increment.

## Customer
- Visit boutique storefront → Catalogue → Stitching services → View design options. Visitors can browse a published gallery without signing in. Select one option per required part (including plain if applicable); optional parts allow No option. See base price, additions and estimated total. No booking/collection occurs while browsing.
- Sign in with Google and obtain boutique registration/link approval to submit. Select family member, preferred ready date and notes. Server validates latest published version, required and valid selections, family, customer consent, price, current plan and storefront. Existing private-design consultation and non-design services continue as before.
- Request contains the immutable submitted current-version option names/IDs/prices, base and total. Images remain governed by publication. An identical retry on the same request ID does not create a second request; a conflicting retry fails.
- My requests & orders shows submitted choices and estimated price. No customer payment is collected automatically and submitting a request does not reserve capacity.

## Review and approval
- Storefront workspace → Customer requests → Review request. For a customer-selected gallery request, the reviewer must confirm that the submitted design, price and date match the customer's agreement. The selected fields are locked during review. If edits, newer design versions, changed prices or availability require changes, reject with a reason and ask the customer to submit again. No silent price/selection/date replacement. Legacy design consultation requests retain the prior review and custom quote path.
- Server checks exact customer-submitted fields and current service/design price, capacity/calendar, branch permissions, subscription, customer linkage and readiness using the existing transactional order creation function. Accepted order stores the original versioned full snapshot; future master changes do not recalculate accepted orders. Existing V117 owner pending amendments remain available subject to their separate customer-agreement and financial safeguards.
- Existing English-language owner/review controls are retained, new explanatory gallery labels support English/Kannada; boutique-entered option names and prior module strings remain as entered.

## Pilot acceptance
1. Publish an owned photo for a Vani Creations blouse, with a required neckline (Plain/Boat), optional sleeve (Bell) and known component prices. Verify public gallery before/after publication, thumbnail and totals, anonymous browse and signed-out submit prohibition.
2. Approve customer, select family member and design, try required option omission, then submit. Check review snapshot and final price, confirm matching selection/date, verify new order. Unpublished services continue consultation path.
3. Test old tabs, stale price and changed design version, draft/published toggle, service deactivation/reactivation, closed storefront, suspended/expired plan, staff owner-only publication, wrong tenant/option/version. Verify publication does not retroactively affect previously accepted order snapshots, capacity is only reserved on approval, and V117 changes still work.
4. Check Chrome mobile/desktop, long option names, keyboard selection, image errors and Kannada. Existing photo lifecycle cleanup, full localization and live UAT remain outstanding.
