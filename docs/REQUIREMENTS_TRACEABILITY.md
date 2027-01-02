# Tailo requirements traceability — V127
Baseline BRD V102 and SRS V101, supplemented by Kiran's later decisions (manual payments/no gateway; private R2 videos with separate short preview and viewer email watermark). This is a code/release gap review, not user acceptance evidence. All rows need integrated UAT. "Partial" includes a working core plus identified requirements still remaining; "core" means major specified operation exists, not final production acceptance.

| FR | Subject | Current evidence | Remaining / proposed next step |
|---|---|---|---|
| 001 | Identity and module separation | V103/V104/V106/V109, shared Google identity and distinct profile links | Validate one account in all three roles and multiple boutiques |
| 002 | Tenant isolation | All releases, branch/tenant authorization negative tests | Final independent penetration and multi-tenant UAT |
| 003 | Onboarding | V102/V103 manual registration/status, default branch | Public boutique application flow and consent to be reconciled |
| 004 | Staff | V103 roles, branch assignments, MFA; V115 session/audit | Recovery, access review and staff UAT |
| 005 | Authentication/recovery | Google and MFA, V115 session control | Partial: password login and proof-of-phone ownership/recovery protocol need approval; no SMS OTP |
| 006 | Guest consent | V109 published directory and verified customer requests | Preserve guest selection safely through OAuth; policy-version consent and guardian flow |
| 007 | Family | V104 family members and V109 authorized profile | Customer-facing family management/guardian scope to confirm |
| 008 | Measurements | V104 versioned measurement history and order snapshots | Mobile, audit and historical UAT |
| 009 | Measurement masters | V104 presets and versioned tenant templates, V111 garment templates | Universal reusable/versioned localized measurement master management |
| 010 | Garment orders | V105 multi-item, V112 assignment/reschedule, V117 pending draft editing, V124 configurable pre-bill garment cancellation with retained charges; V126 garment-linked actual stock issue, returns and waste; V127 physical roll/batch allocations and return correction history; V128 post-bill individual garment cancellation; V129 whole/final-garment financial cancellation | Production closure and capacity UAT |
| 011 | Workflow | V105 transitions, V112 hold/cancel/reopen, V117 pending line removal, V124 confirmed item cancellation with immutable archive; V128 post-bill credit notes; V129 complete cancellation with delivered-garment protection and permanent closure | Verify cancellation and delivery completion in live UAT |
| 012 | Capacity | V105 count, V112 category/points calendar/overrides | Concurrent live booking, scheduled reservation cleanup |
| 013 | Readiness/confirmation | V105 readiness, V112 expiry | Verify configured combinations and automatic/manual confirmation |
| 014 | Design pricing | V112 structured versioned designs, private thumbnails and review; V117 draft replacement; V118 opt-in customer gallery and exact selection approval; V119 unused photo cleanup | Full gallery UAT |
| 015 | Payments | V105/V106/V107/V108/V114 verified manual ledgers/returns; V124 actual refund prerequisite before reducing unbilled total; V128 billed cancellation creates a separate outstanding refund reconciled by actual verified cash/UPI refunds; V129 cancelled order settlement of actual refunds or retained charges | No gateway; verify reversal, payment policies and partial-sale scope |
| 016 | Courses | V106/V106.1 private R2 playback, V110/V113 materials/assessment, watermark V106.2; V119 staged video replacement/retirement; V123.1 shared playback-only controls for full and preview videos | Content translations, comprehensive storage retention/reconciliation |
| 017 | Modes | V106 batches/attendance, V113 time-window meeting | Live real-world class and attendance UAT |
| 018 | Enrollment | V106/V110 access/eligibility, V108.1 continuity | Test expiry, suspended tenant and extension across paid media |
| 019 | Fees | V106 fees/installments, V116 dues report | Review installment rescheduling and concession policy; ledger UAT |
| 020 | Certificates | V110/V113 criteria, issuing, revoking, QR/template | Print/mobile Kannada and real-world verification UAT |
| 021 | Products | V107 category/variant/unit/price; V125 purchase unit independent of stock unit at receipt; V120 private/approved product cover photo and bilingual public product content/search | Multiple/variant-level photos or richer product content if required; catalogue UAT |
| 022 | Inventory | V107 movements/reservations, V114 actual supplier purchases, V116 low stock, V125 purchase-to-stock conversion using actual receipt quantity and exact invoice price; V126 garment-linked fractional consumption, returns, waste and audit; V127 optional measured tags with reconciled ledger | Supplier PO workflow, physical stocktake workflow, concurrent reservation and roll movement UAT |
| 023 | Shop ordering | V107/V109 pickup and requests, V114 partial item returns | Partial payments/exchange scope, optional cart preservation and expiry automation |
| 024 | Finance | V108/V114 cash-flow, supplier dues, daily close; V126 weighted historical purchase-cost snapshots for issued materials (not financial postings); V128 gross/credit/net billing and actual receipts/refunds/net collections and pending refund; V129 outstanding cancelled-order charge balances | No formal accrual accounting or inventory valuation; further financial scenarios and bank reconciliation if approved |
| 025 | Billing | V108/V114 receipt and immutable non-tax bills; V124 retained charges in subsequent unissued bill lines; V128 separately numbered non-tax stitching credit notes with original bill retained; V129 aggregate closure credit and later fee-only bill for unbilled cancellation | Statutory GST and additional fiscal series require exact approved rules |
| 026 | Notifications | V108.1 manual WhatsApp, V115 customer/student inbox | Templates/localization and any external sending separately approved |
| 027 | Reporting | V108 cash flow, V113 course, V114 supplier/cash, V115 audit, V116 operational, V121 private saved layouts and column order with filter reuse, V122 bounded complete operational CSV/XLSX/browser PDF, V123 global bounded sort/group and private configurable report dashboard; V128 cancellation and billing/refund summary/CSV; V129 complete cancellation and closed-order balances | Other report exports and data sources, unbounded large-data sorting/grouping, representative-data load tests and live browser acceptance |
| 028 | Subscriptions | V108.1 plan/limits/payment and dated periods | More granular agreed metering, validate renewal/grace |
| 029 | Expiry | V108.1 restricted new work with existing commitments | Live grace/expiry/renewal matrix |
| 030 | Branding | V109/V111 opt-in services/theme/QR; V118 opt-in design gallery | Richer branding as agreed; mandatory KiMis unchanged |
| 031 | Branches | V103/V105/V107 branch assignment/capacity/stock/transfer | Confirm branch-level service pricing scope and branch operations UAT |
| 032 | Directory | V109 approved opted-in boutiques | Additional service/location filters if confirmed |
| 033 | Security/operations | V102–V116 auth, CSRF, privileges, audit and branch scope | Backup/restore of DB and R2, verified security review, retention and incident process |
| 034 | Localization | V101 shell, V104, V115/V116 localized additions | Full older-module labels, errors, content, languages manager, Kannada print review |
| 035 | Online-only | V101 shell online warning, per-action server verification, V116 lazy load | Test network-loss/idempotency for every mutation, better transient error recovery |
| 036 | Masters | V104 measurement presets, V111 versioned garment templates | Additional configurable versioned masters and translations |
| 037 | Import | V111 customer/student CSV preview/commit/idempotency | Additional import types/mapping and explicit correction policy |
| 038 | Support | V111 boutique/platform support | Search/pagination, customer/student route and agent assignment/SLA with policy approval |
| 039 | Portal UX | Role-specific portals and shared brand, V116 load split | Mobile and keyboard/a11y, full localization, UI consistency acceptance |
| 040 | Delivery | Incremental migrations/release docs/automated tests | Integrated QA, acceptance evidence, rollback/recovery and go/no-go |
| 041 | Branding and About | V101/V102 editable published bilingual About, common brand | Live logo and About acceptance on all screen sizes |

V119 refinement: design-photo cleanup protects saved versions and order/amendment snapshots; draft videos can be replaced or retired with exact-key cleanup, while published and archived course videos stay immutable. Complete retention policy, scheduled reconciliation and live R2 acceptance remain outstanding.
