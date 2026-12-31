# Tailo completion goal (working release roadmap)

Baseline: BRD V102 and SRS V101, including later no-payment-gateway decision and mandatory KiMis Digital branding. Work incrementally in the established GitHub, Neon and Cloudflare environment. No new redundant platforms. Decisions requiring a paid service, personal data or changed scope must be approved by Kiran.

| Release | Deliverable and acceptance |
| --- | --- |
| V101 | Live technical foundation; verified frontend, health, public database-backed About, bilingual switching, restricted public role. Complete. |
| V102 | Super Admin secure Google + TOTP, dashboard, boutique approval/default branch, public About draft and publication. Live Super Admin sign-in, dashboard, boutique registration/activation verified by Kiran; About edit acceptance not separately confirmed. |
| V103 | V103 (owner portal live, role creation confirmed; staff live sign-in/revocation pending): verified Google owner/staff invitations, configurable roles and assigned branches, manual branch entitlement, contact settings, staff MFA configuration, shared shell, tenant-negative tests. Email/password and recovery, broader subscription entitlements, master templates and self-registration follow; customer identity later. |
| V104 | Customer/Users, manual registration, consent, family profiles, versioned measurements and editable owner templates. Customer Google/WhatsApp-number password, self-registration approval and secure linking remain planned; no SMS OTP. |
| V105 | Core multi-garment order increment: service pricing, workflow/readiness, date capacity and manual payment ledger. See V105_RELEASE for pilot acceptance and explicitly outstanding advanced tailoring features. Complete remaining FR-010–015 features before final pilot sign-off. |
| V106 | Course administration: independent or linked student profiles, versioned course and lesson authoring, batches, attendance, manual enrollment/access eligibility, fee schedules and ledger. See V106_RELEASE for combined acceptance tests. |
| V106.1 | Invitation-only common verified Google learner identity, separate learning portal, optional private R2 upload/playback with separate previews, watched-range progress, text completion. See V106_1_RELEASE; R2 and live acceptance pending. |
| V106 follow-on | Assessments/submissions/grades, materials, certificates, media replacement/cleanup and reporting; confirmed scope still outstanding. |
| V107 | Core product categories/variants, branch stock movements, reservations, manual shop sales and pickup; local verification complete, live acceptance pending. Public storefront and other follow-ons remain (see V107_RELEASE). |
| V108 | Shared cash-flow register, manual income/expenses, non-tax bills/receipts and branch finance reports. Local tests passed; live acceptance pending. GST, cash close, supplier dues and advanced reports remain. |
| V108.1 | Super Admin plan management, dated subscription periods, manual platform subscription payments, new-work limits and expiry continuity, in-app notices/read flags and manual WhatsApp sharing. Local tests passed; live acceptance pending. See V108_1_RELEASE. |
| V108 follow-on | Remaining billing/finance, finer-grained metering and customer/student event notifications remain (see V108_RELEASE and V108_1_RELEASE). |
| V109 | Opt-in storefront and directory; customer Google registration and verified owner linking; privacy-controlled measurement history; stitching and shop requests and tracking. See V109_RELEASE. |
| V109 follow-on | Languages/translations, configurable masters, branding, advanced service filters, imports, support/help. |
| V110 | Assignment/assessment submissions, trainer grading and feedback, attendance/score/fee/completion criteria, certificate issue/revoke, private print and minimal QR verification. See V110_RELEASE. |
| V111 | Boutique storefront branding and QR, explicit subscription customization entitlement, versioned garment service master copies, validated customer/student CSV batch imports and in-app support. See V111_RELEASE for deployment and limitations. |
| V112 | Structured versioned design components and thumbnails, deterministic pricing, booking calendar with category limits and holiday/working-day rules, tailor assignment, hold/reschedule, pending custom quote revision, audited cancellation/reopening, unpaid booking expiry and storefront design review. See V112_RELEASE for limits and acceptance. |
| Remaining tailoring refinements | General draft editing, individual garment cancellation/credit adjustment, photo lifecycle, customer-facing design gallery and any further SRS fulfilment refinements remain. |
| V113 | Private R2 PDF/image materials, practical evidence uploads, server-graded MCQs and returned attempts, time-windowed external live meeting links, course report/page CSV and certificate template snapshots. See V113_RELEASE for limits and acceptance. |
| Remaining learning refinements | Video/R2 replacement and retention/reconciliation, richer quizzes and media, course-content localization, additional branding and live print testing. |
| V114 (planned) – Remaining commerce and finance | Supplier dues, cash close, invoice configuration, stock/return workflows and advanced reports; confirm GST requirements before implementation. |
| V115 (planned) – Remaining access and platform | Account recovery/auth decisions, full localization, additional masters/import/support, event notifications, operational security/retention. |
| Final pilot | Complete remaining confirmed features, comprehensive integration, tenant security, recovery, backups, documentation, user acceptance and pilot launch. |

The release numbers are planning identifiers, not promises about date or effort. Review each module's field and UI decisions before implementing. All 41 FRs remain in scope; cross-cutting security/data rules apply to every increment, and feature order may be adjusted without deleting confirmed requirements. Finish means functional pilot validated by Kiran, documents reconciled, source and migration versions preserved, and recovery/security/financial acceptance recorded.
