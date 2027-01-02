# Tailo V123.1 — Playback-only course videos

Increment on V123, requested by Kiran. The shared custom player is used for eligible full videos, enrolled payment-pending previews and public catalogue previews. No SQL migration, database schema changes, new secrets, R2 binding changes, payments or paid services.

## Behaviour
- The player exposes Play/Pause, seek, time, Mute/Unmute and Full screen only. Native controls are disabled, the standard download/cast/native-fullscreen flags are set as additional browser hints, context menu is suppressed within the player, and dragging the video is disabled. Picture-in-picture and remote playback are disabled where supported.
- The full-video login email watermark and app-managed fullscreen/expanded mode are retained. If the authenticated login email is missing, full video fails closed.
- Full lessons alone retain the existing resume/watched-range progress callback. Unpaid and catalogue previews only use their separate, approved short media objects and do not record completion or display personal email.
- The existing server-side entitlement and range request checks, private R2 objects and inline/no-store media headers are unchanged. Intended PDF/image course-material downloads, receipts and reports remain available as before.
- This discourages casual downloading; browsers must receive allowed video bytes, so developer tools, extensions, OS/context actions and recording devices may still copy content. It is not DRM, cannot promise prevention of copying, and the watermark is not proof of responsibility.

## Deploy
1. Confirm V123 health and that migration 027 was applied previously. No additional SQL is needed.
2. Retain the current Git revision. Extract the patch into the existing Tailo repository with its paths preserved. Commit and push main, then wait for the existing Cloudflare deployment.
3. GET /api/health should return {"status":"ok","release":"V123.1-playback-only-videos"}. A deployment health response does not establish acceptance.

## Manual acceptance
- Signed in with eligible enrollment: play, pause, seek, mute, fullscreen and resume. Verify the full-lesson watermark remains within the display and progress/completion still persists.
- Payment pending: play the approved short trial, verify the full lesson cannot be accessed; preview has no watermark or completion progress.
- Signed out: open catalogue preview; play only its approved short clip.
- Check all three on desktop and Android/iOS; no native download button or download link in the application player; normal right-click inside player should not show the default context menu. Check no native fullscreen/PiP controls are offered, while Tailo fullscreen/fallback still works.
- Verify unauthorized full-media access remains denied; confirm PDF/image learning materials and reports are still downloadable.

## Validation
Wrangler deployment dry run, TypeScript, production build and all 76 automated tests passed, including static rendered player markup, absence of native controls, no personal watermark for previews, correct progress wiring and all existing authorization/storage/schema regressions. Local Chromium executable is unavailable, so actual desktop/mobile playback, context-menu and fullscreen interactions remain manual acceptance. No production deployment or data changes were performed by the assistant.
