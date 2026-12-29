# Tailo completion goal (working release roadmap)

Baseline: BRD V102 and SRS V101, including later no-payment-gateway decision and mandatory KiMis Digital branding. Work incrementally in the established GitHub, Neon and Cloudflare environment. No new redundant platforms. Decisions requiring a paid service, personal data or changed scope must be approved by Kiran.

| Release | Deliverable and acceptance |
| --- | --- |
| V101 | Live technical foundation; verified frontend, health, public database-backed About, bilingual switching, restricted public role. Complete. |
| V102 | Super Admin secure Google + TOTP, dashboard, boutique approval/default branch, public About draft and publication. Code + local tests delivered; live setup/acceptance pending. |
| V103 | Verified owner/staff identity and permissions, bootstrap/assignment, branch settings, subscription entitlements, masters and shared app shell. Extend approved Google/email/password and secure recovery, with customer identity later; tenant-negative tests. |
| V104 | Customer/Users module, family profiles, versioned measurements and templates. Customer Google/WhatsApp-number password and secure linking; no SMS OTP. |
| V105 | Design/garment, orders, configurable stitching workflow/readiness, booking capacity, estimates, manual payments and receipts, deadline dashboard. |
| V106 | Courses, classes, students, materials, assignments/assessments, fees, access and optional certificates. |
| V107 | Product categories/variants, stock movements, reservations, sales and pickup; inventory and shop operations. |
| V108 | Shared finance, billing incl. GST where validated, reports, configurable notifications, subscription management and expiry continuity. |
| V109 | Languages/translations, configurable masters, branding, branch limits, public directory and service filters, imports, support/help. |
| V110 | Comprehensive integration, tenant security, recovery, backups, documentation, user acceptance and pilot launch. |

The release numbers are planning identifiers, not promises about date or effort. Review each module's field and UI decisions before implementing. All 41 FRs remain in scope; cross-cutting security/data rules apply to every increment, and feature order may be adjusted without deleting confirmed requirements. Finish means functional pilot validated by Kiran, documents reconciled, source and migration versions preserved, and recovery/security/financial acceptance recorded.
