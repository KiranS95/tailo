# Tailo V104 — Customer and measurement development release

Existing Worker: https://tailo.kskiranswamy.workers.dev/
Existing repo: KiranS95/tailo main. Existing Neon project: tailo-dev.

V104 adds boutique-based Users/Customers, family profiles, configurable default and custom measurement templates, immutable measurement versions/history, consent recording, and branch-scoped customer management. V101–V103 capabilities are preserved.

Follow [V104 upgrade and acceptance](docs/V104_RELEASE.md) in order. Apply migration 004 only; reuse all existing roles and credentials. No additional service setup. Node 24: npm ci, npm run verify, npm run deploy:dry-run.

This is a development release: customer self-registration, account claiming, email/password recovery, and downstream business modules remain planned. Real data should only be entered following pilot acceptance and approved privacy/security processes.

See [roadmap](docs/ROADMAP.md), [decisions](docs/DECISIONS.md), and [SRS baseline](docs/Tailo_SRS_V101.md).
