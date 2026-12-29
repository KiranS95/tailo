# Tailo V102 — Super Admin development release

**Existing deployment:** https://tailo.kskiranswamy.workers.dev/  
**Repository:** KiranS95/tailo, existing main branch.  
**Database:** Neon project tailo-dev, existing production branch (development data only).

V102 extends the working V101 public foundation. The admin module now has Google sign-in with a verified owner-email restriction and mandatory Tailo TOTP authenticator MFA; dashboard; manual boutique registration with a default branch and controlled approval/rejection/suspension; audit events; and KiMis Digital About editor with English/Kannada draft, preview and publication. Registration and business transactions for customers/staff remain disabled.

## Upgrade
Do not create another repository, Cloudflare Worker, or Neon project. Do not rerun 001. Follow [V102 upgrade and verification](docs/V102_RELEASE.md) in order. Run 002 in the existing DB, create the restricted admin runtime role, upload V102 files into the existing repo root, and configure only the necessary authentication secrets. The public V101 role and DATABASE_URL remain unchanged.

The admin URL is /admin. It deliberately fails closed until its secrets and database migration are configured.

## Development
Node.js 24. `npm ci` then `npm run verify`. `npm run deploy:dry-run` validates the bundle. Use `npm run dev` only with an isolated database and appropriate local configuration. Never upload credentials or use an owner connection in a Worker.

## Scope
V102 is a pilot-development increment, not production-ready authentication. Only the explicitly authorized Google identity can bootstrap the first Super Admin. Email/password and WhatsApp number/password for other roles, verified email recovery, staff authorization, subscription configuration, customer data, tailoring, courses, products and finance are later approved increments. The company editor supports text, not arbitrary HTML, so user-supplied content is never interpreted as executable markup. Logo variants and rich-text/image publishing are later increments.

See [roadmap](docs/ROADMAP.md), [architecture](docs/ARCHITECTURE.md), [decisions](docs/DECISIONS.md) and [SRS](docs/Tailo_SRS_V101.md). The original V101 installation guide is retained for reference only in docs/README_V101.md.

Release: Tailo V102
