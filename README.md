# Tailo V105 — Stitching orders development release

Existing Worker: https://tailo.kskiranswamy.workers.dev/
Existing repo: KiranS95/tailo main. Existing Neon project: tailo-dev.

V105 builds on V104 with stitching service pricing, multi-garment orders linked to family profiles and versioned measurements, branch workflows and capacity, manual confirmation, readiness, order delivery and verified cash/UPI ledger.

Follow [V105 upgrade and acceptance](docs/V105_RELEASE.md). Apply migration 005 only; reuse all existing roles and credentials. No new services. Node 24: npm ci, npm run verify, npm run deploy:dry-run.

Development release—not ready for unrestricted production use. See [roadmap](docs/ROADMAP.md), [decisions](docs/DECISIONS.md), [SRS baseline](docs/Tailo_SRS_V101.md) and [validation](docs/VALIDATION.md).
