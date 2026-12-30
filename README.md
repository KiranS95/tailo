# Tailo V106 — Courses and Students development release

Existing Worker: https://tailo.kskiranswamy.workers.dev/
Existing repo: KiranS95/tailo main. Existing Neon project: tailo-dev.

V106 adds the first training admin increment: student records, linked existing customer contacts, versioned courses/lessons, batches, enrollment policy, manual fee schedules/payments, and class attendance. It preserves V105.1 styling. Student authentication, private R2 video delivery, learning progress and certificate generation are follow-on work, not claimed as completed.

Follow [V106 upgrade and combined pilot tests](docs/V106_RELEASE.md). Apply migration 006 only. No new services, roles, secrets or payment gateway. Node 24: npm ci, npm run verify, npm run deploy:dry-run.

Development release—not production-ready. See [roadmap](docs/ROADMAP.md), [decisions](docs/DECISIONS.md), [SRS baseline](docs/Tailo_SRS_V101.md) and [validation](docs/VALIDATION.md).
