# Confirmed decisions after BRD V102
Date: 29 December 2026 (IST). Treat these as owner-approved changes to the BRD baseline; reconcile in the next BRD revision.

- No payment gateway at all. Manual cash/UPI/other authorized payment recording and verification only. This supersedes earlier PhonePe/API/webhook aspirations.
- Customer Google or WhatsApp number/password; verified email or securely verified Google recovery, otherwise assisted recovery; no SMS OTP.
- Super Admin, boutique owner and staff: Google or verified email/password. Super Admin MFA required; staff MFA configurable.
- Cloudflare Workers, R2 as needed, Neon PostgreSQL, start low-cost. Paid services require separate authorization. This supersedes the earlier Neon object storage preference.
- A provisional technical foundation can be developed while SRS and UI designs are prepared; scope, architecture and UI decisions remain gates for business-module implementation.
- Proposed engineering stack for starter: TypeScript, React, Vite, native Worker HTTP API, @neondatabase/serverless, SQL migration files. Not a final auth/provider, ORM, or production architecture selection.
- Stage open: secure phone enrollment and account claims, exact auth provider/hosting configuration, domain, plan-specific limits, data retention/recovery targets, GST and privacy policies, video sharing limitations, signed/private R2 delivery, and per-module field/workflow approval.
