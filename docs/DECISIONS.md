# Confirmed decisions after BRD V102
Date: 29 December 2026 (IST). Treat these as owner-approved changes to the BRD baseline; reconcile in the next BRD revision.

- No payment gateway at all. Manual cash/UPI/other authorized payment recording and verification only. This supersedes earlier PhonePe/API/webhook aspirations.
- Customer Google or WhatsApp number/password; verified email or securely verified Google recovery, otherwise assisted recovery; no SMS OTP.
- Super Admin, boutique owner and staff: Google or verified email/password. Super Admin MFA required; staff MFA configurable.
- Cloudflare Workers, R2 as needed, Neon PostgreSQL, start low-cost. Paid services require separate authorization. This supersedes the earlier Neon object storage preference.
- A provisional technical foundation can be developed while SRS and UI designs are prepared; scope, architecture and UI decisions remain gates for business-module implementation.
- Proposed engineering stack for starter: TypeScript, React, Vite, native Worker HTTP API, @neondatabase/serverless, SQL migration files. Not a final auth/provider, ORM, or production architecture selection.
- Stage open: secure phone enrollment and account claims, exact auth provider/hosting configuration, domain, plan-specific limits, data retention/recovery targets, GST and privacy policies, video sharing limitations, signed/private R2 delivery, and per-module field/workflow approval.

## V102 staged implementation
Use Google OAuth + app-specific TOTP for first platform owner; Google visibility/indexing is not required and remains discouraged via noindex. The agreed email/password and WhatsApp number/password modes remain in scope in later identity increments. One verified Google subject is pinned initially; no public account claiming or automatic role grant by email/number. The actual live Worker URL supplied by the owner is https://tailo.kskiranswamy.workers.dev; V102 aligns Worker name and origin to this deployment. These are staged engineering choices, not removal of any approved feature.

## Confirmed 30 December 2026 — recorded courses
- Private Cloudflare R2 for paid video storage (approved low-cost approach; no paid service is provisioned until approved). Tenant-scoped storage quotas and usage monitoring by Super Admin; no public bucket/download URL for full lessons.
- Non-enrolled or expired students receive a separately clipped beginning-of-video preview only. Default duration at course level with individual lesson override and disable preview option. Never expose the full-file object or use a client-only playback cutoff as authorization. Configurable default 5 or 10 seconds, exact default to be set through UI.
- Active authorized students play inside Tailo; track actual watched coverage, watched duration, resume timestamp, configurable lesson completion threshold, completion status and reports. Tracking is an indicator of engagement, not proof of attention. Private delivery prevents unauthorized access through the app, not screen recording or copying by authorized viewers.
- R2 is object storage, not video transcoding: choose an upload format/preview generation workflow during V106. Public YouTube can be used only for freely accessible promotional/learning content if desired; no gated paid YouTube playback. No payment gateway remains absolute.
