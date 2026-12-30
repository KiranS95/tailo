# Tailo V106.1 — Student learning development release

Existing Worker: https://tailo.kskiranswamy.workers.dev/
Existing repo: KiranS95/tailo main. Existing Neon project: tailo-dev.

V106 adds the first training admin increment: student records, linked existing customer contacts, versioned courses/lessons, batches, enrollment policy, manual fee schedules/payments, and class attendance. It preserves V105.1 styling. V106.1 adds invited Google student sign-in, a learner portal, optional private R2 video and separate previews, text completion and watched-range progress. Certificate generation and assessment submissions remain follow-on.

Follow [V106.1 upgrade and combined pilot tests](docs/V106_1_RELEASE.md). Apply migration 007 only. No new roles, secrets or payment gateway. Optional private R2 requires explicit provisioning and a binding. Node 24: npm ci, npm run verify, npm run deploy:dry-run.

Development release—not production-ready. See [roadmap](docs/ROADMAP.md), [decisions](docs/DECISIONS.md), [SRS baseline](docs/Tailo_SRS_V101.md) and [validation](docs/VALIDATION.md).
