# Tailo V103 — Boutique Access development release

Existing Cloudflare Worker: https://tailo.kskiranswamy.workers.dev/
Existing GitHub repository: KiranS95/tailo, main.
Existing Neon project: tailo-dev, production branch (pilot data only).

V103 adds owner authorization, boutique sign-in, selectable tenant workspaces, branch entitlements and management, configurable staff roles and branch access, and contact/MFA settings. It keeps existing V102 admin authentication, data and published About content.

## Upgrade
Follow [V103 upgrade and acceptance](docs/V103_RELEASE.md). Do NOT recreate the database or rerun 001 or 002. Run migration 003 and create the restricted boutique runtime role, then upload the new repository files and configure BOUTIQUE_DATABASE_URL. Existing secrets and OAuth redirect URI remain unchanged.

- Super Admin: /admin
- Boutique owner and staff: /boutique
- Health: /api/health

## Development
Node 24. npm ci; npm run verify; npm run deploy:dry-run. Use an isolated development database for local testing, not the existing live database. Never upload passwords, secrets or database owner credentials.

## Scope and limitations
Google login for the invited pilot users (verified Gmail or Workspace identity); owner MFA required and staff MFA configurable, with existing authenticator enrollment retained. Email/password, verified recovery, self-registration and the customer/student login remain future work. No automated email invites: authorize the address and manually share the workspace URL. Permissions for future business modules are defined but those modules are not implemented yet. Subscription billing and automated entitlement changes are not implemented: Super Admin manually sets the branch allowance in this release.

See [roadmap](docs/ROADMAP.md), [latest decisions](docs/DECISIONS.md), and [SRS baseline](docs/Tailo_SRS_V101.md).
