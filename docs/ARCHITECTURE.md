# Tailo — Foundation architecture (draft)

Browser (React + Vite) → Cloudflare Worker static assets / same-origin API → Neon PostgreSQL (restricted runtime role).
R2 will be introduced with private objects and authorized access; no R2 bucket or paid service is created in this release.

## Foundation release
The preview and public About read path are implemented. The Worker API exposes only GET /api/health and GET /api/about?lang=en|kn.
The latter reads the published projection from Postgres; missing DB/row yields 503. English fallback is used. Admin About editor, actual user registration, auth, identities/credentials and any tenant-private APIs are not implemented. No initial administrator, staff, customer or order is seeded. The initial company information is limited to the provided name/tagline, with a draft Kannada translation. Admin-authenticated rich-text publication is a later feature.

## Data model
- platform_users → platform_super_admins
- boutiques → branches; boutique_memberships references platform_users and boutiques.
- boutique_roles → role_permissions → permissions; membership_roles links the same boutique membership and role.
- membership_branches links the same boutique membership/branch through composite FKs.
- boutique_customers and boutique_students independently reference a boutique and optional verified platform user.
- about_versions → about_translations → public_about view (only a published version).
- audit_events stores actor/action/entity context when authorized mutation paths are added.
- schema_migrations tracks applied migration IDs.

RLS enabled with deny-by-default policies absent; owner can administer migrations. Foundation role may read only public_about. No authenticated tenant data access exists yet. Before private APIs: add verified session resolution, membership and branch permission checks, narrowly granted runtime capabilities plus explicit RLS policies, re-test cross-tenant adversarial cases; do not use the owner connection string. Final RLS/connection transaction strategy is not approved by this bootstrap. The schema is intentionally limited to foundational entities; do not infer completeness.

## Planned module migrations
002 identity/providers, sessions, MFA, verified recovery/claim; 003 boutique settings/subscriptions, branch, permissions, translation; 004 customers/family/measurement versions; 005 tailoring catalogue/capacity/orders; 006 common finance/billing; later courses/students, inventory/product sales, reports, import, support, files/media. Numbers provisional; design review before applying.

## Source documentation
- Cloudflare: https://developers.cloudflare.com/workers/static-assets/binding/
- Cloudflare: https://developers.cloudflare.com/workers/wrangler/configuration/
- Neon: https://neon.com/docs/serverless/serverless-driver

## V102 Super Admin extension (supersedes foundation-only notes above)
The original public DATABASE_URL persists. ADMIN_DATABASE_URL is a separate least-privilege role with explicit EXECUTE grants on reviewed V102 security-definer functions; no direct private-table grants. Functions gate all operations by a live opaque-token hash, active user, confirmed TOTP and MFA-verified session. OAuth requests are short-lived and consumed once. The Worker verifies Google signed OIDC claims via jose; only configured owner email can bootstrap, then the stable subject is pinned. Authenticator seeds encrypted using AES-GCM and environment key; @otplib/totp with Web Crypto; replay and attempt counters enforced transactionally. No Google token persistence. Authenticated operations use same-origin JSON and HttpOnly Secure cookies. Frontend contains actual API-backed Super Admin overview, boutiques and About editor; plain text rendered safely with React. Live OAuth/Neon verification is pending. Future staff/customer authentication and policies require independent module design.

References: Google OpenID Connect https://developers.google.com/identity/openid-connect/openid-connect ; OWASP MFA https://cheatsheetseries.owasp.org/cheatsheets/Multifactor_Authentication_Cheat_Sheet.html ; Cloudflare Web Crypto https://developers.cloudflare.com/workers/runtime-apis/web-crypto/ ; Neon role documentation https://neon.com/docs/manage/roles .
