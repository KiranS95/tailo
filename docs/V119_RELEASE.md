# Tailo V119 — Safe media lifecycle
Increment on V118. No new secret, bucket, binding, paid service or OAuth configuration. Migration 023 must be applied after 022.

## Deploy
1. Take a Neon backup and retain the V118 Git commit. Run `023_safe_media_lifecycle.sql` as the migration owner. All changes are transactional.
2. Verify `SELECT version, applied_at FROM tailo.schema_migrations ORDER BY version;` includes `023_safe_media_lifecycle`.
3. Extract the patch into the existing repository root, keeping the folder structure. Commit/push main and wait for Cloudflare.
4. GET /api/health: `{"status":"ok","release":"V119-safe-media-lifecycle"}`. This verifies the Worker release, not application acceptance or the migration.

## Courses → open draft → Learning media & public catalogue
- Owners can upload, replace, remove and check the stored file size of full and preview MP4s. A separate opening clip is still required if preview is enabled. Maximum 25 MiB per MP4; the existing boutique shared quota remains in force.
- Replacement uses a new unique private R2 key. The current ready video remains attached until the new object is uploaded and its byte size verified, and the database activates it. Replacing the full video also retires the old opening preview to prevent preview/content mismatch. Upload a new opening clip if required before publishing.
- Published and archived videos cannot be replaced or removed; use a new draft revision. Storage checks are read-only, and compare recorded size to R2 HEAD, not playback integrity or actual codec quality.
- Explicit draft removal detaches the file and, for a full video, its preview. Any retired or failed object remains in the durable cleanup queue until the Worker deletes its exact authorized key and confirms absence. The shared quota includes ready, staged and queued objects (and existing course files). A replacement temporarily needs enough quota for both copies.
- Storage failures are recoverable via Refresh and Pending storage cleanup → Retry cleanup. If interrupted before activation, the staged upload can be cleaned after 15 minutes, including old pending uploads from the previous application. A fresh upload is protected from cleanup. Recent cleared jobs can be checked again. Do not manually delete active R2 files.
- If an activation response is lost, refresh: the new file may already be active. The abort path cannot delete an active file. No distributed transaction exists between PostgreSQL and R2; the queue and exact-key checks support manual recovery. There is no bucket-wide anonymous/orphan scan, scheduled cleanup, archival deletion, quota expansion, video transcoding, or change to the existing paid student playback/preview/watermark policy.
- Queue and recent history are scoped to a course version (up to 100 pending and 20 recent cleared rows). No arbitrary object key is accepted from the UI; no raw private keys returned to the browser. Existing course assets other than video retain their existing workflow.

## Stitching settings → Unused design photos
- Owner explicitly clicks Find unused photos, optionally views the reference and confirms individual permanent removal. Search lists at most 100 photos older than 24 hours; refresh after saving edits or removing a photo.
- A photo must not be referenced by ANY saved design version, current garment order snapshot or historical amendment snapshot. Publication status does not make saved historical photos eligible. Server rechecks under boutique lock before deletion and writes audit event. Existing public gallery and accepted orders are not changed. Unsaved form edits are not persistent references; save them before cleanup.
- This removes eligible small database JPEG thumbnails only. It is not unrestricted deletion of photos or historic data.

## Pilot acceptance (use dummy course/photo only)
1. Create a draft with a full 30-second MP4 and 5-second opening clip. Check storage, replace full; verify previous preview disappears only after success, new full plays after publication, preview must be reuploaded before publication. Verify original published course and watermark still work.
2. Interrupt a draft upload in a test course. Refresh, check prior ready video remains; wait 15 minutes if a staged job remains and retry cleanup. Check quota and history. Test remove preview only, then full plus preview; verify a video lesson can be deleted after removal.
3. Verify published and archived version cannot be edited, unauthorized role or tenant cannot invoke cleanup, missing file/size mismatch is reported without exposing the R2 key. Do not delete a production asset to test this.
4. Upload a throwaway unused design photo, leave 24 hours, verify eligibility and remove. Saved design/current gallery/old accepted order photos must remain. Check clean desktop/mobile form layout. Local regression tests use isolated database and mock R2; real Neon, R2, concurrency and browser acceptance remain necessary.

## Local validation
- Complete regression: 64 tests passed, TypeScript and production build passed. Additional order API test appended and independently verified (all 5 order API tests passed, including this new test).
- Wrangler deployment dry run passed, without contacting or changing the live deployment. Production secrets/bindings are not embedded in the patch.
- New SQL tests exercise initial upload, quota overlap, failed/ambiguous replacement, stale legacy uploads, owner and tenant isolation, published immutability, queued retirement, and old photo references; mocked R2 tests verify operation ordering and retry behavior.
