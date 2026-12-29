# Tailo V101 — development foundation

This is a starter repository, not the pilot-ready Tailo application. It contains a React/TypeScript mobile-first preview, supplied KiMis Digital artwork, a public database-backed About endpoint, a Worker health endpoint, SQL foundation migration, a restricted DB role setup, tests, SRS and architecture notes. It has **no login, admin write UI, customer data or business transactions yet**. Do not use with real customer information.

## 1. GitHub work (Kiran)
1. Create a private repository named `tailo` in your own GitHub account/organization.
2. Extract this ZIP locally, open the repository folder in a terminal. Install Node.js 24 and Git.
3. Run `npm ci` and `npm run verify`. Do not commit `node_modules`, `dist`, any local secret, or credentials.
4. Run `git init -b main`, `git add .`, `git commit -m "Initialize Tailo V101 development foundation"`.
5. Set your repository remote: `git remote add origin https://github.com/YOUR_ACCOUNT/tailo.git`; run `git push -u origin main` (replace YOUR_ACCOUNT; use your normal GitHub authentication).
6. GitHub Actions validates pushes/PRs. Protect main; use feature branches. No automatic deployment action is enabled.

## 2. Neon (development database only)
Create a dedicated Neon **development** project/database or isolated development branch. Save the owner connection string securely in your own environment. Do not share it in chat or commit it.
Run `db/migrations/001_foundation.sql` once as owner in the Neon SQL Editor or using `psql` with the owner connection. The transaction creates schema `tailo`; if a failure occurs, the transaction rolls back. On success, query:
```sql
SELECT * FROM tailo.schema_migrations;
SELECT language, company_name FROM tailo.public_about ORDER BY language;
```
Create restricted login using PostgreSQL's psql client with the owner connection:
```powershell
psql "$env:NEON_OWNER_URL" -f db/02_runtime_role.psql
```
Set NEON_OWNER_URL securely in the current session before running; for Bash use `psql "$NEON_OWNER_URL" -f db/02_runtime_role.psql`. The script prompts for a fresh password; never store it in Git. If the Neon role creation is restricted, ask before changing permissions; do not substitute an owner role. Verify role grants before use:
```sql
SELECT has_table_privilege('tailo_public_runtime','tailo.public_about','SELECT') AS about_read,
       has_table_privilege('tailo_public_runtime','tailo.platform_users','SELECT') AS users_read,
       has_table_privilege('tailo_public_runtime','tailo.about_versions','UPDATE') AS about_write;
```
Expected true/false/false. Connect using the new role's URL and validate read access to public_about and denied private-table access. Use that restricted runtime URL only in the Worker. Reusing an already-applied migration will fail intentionally; do not drop schema to retry.

## 3. Cloudflare Workers
This is a Worker (not Pages). Static React output is bundled as Worker assets, API code runs server-side. Wrangler config defaults to `tailo-dev`. If that name is already in use, change the configuration to a unique dev Worker name.
1. Run `npm ci`, then `npm run verify` and `npm run deploy:dry-run`.
2. Copy `.dev.vars.example` to `.dev.vars` and add the restricted Neon DATABASE_URL for local testing. Run `npm run dev`; visit the localhost URL printed by Wrangler.
3. In your terminal run `npx wrangler login` and authenticate to your Cloudflare account. Confirm the account and dev Worker name before deploying. Keep `workers.dev` initially; custom domain later.
4. Run `npm run deploy` to create/update the **development** Worker. Then `npx wrangler secret put DATABASE_URL` and enter the restricted role connection string at the prompt. Never put it in `wrangler.jsonc`, frontend Vite variables, GitHub source, or chat. Deploy again if needed.
5. Open the emitted development URL; click the footer logo. Test `/api/health` (API only) and `/api/about?lang=en` (database query) / `?lang=kn`. The About route should show current seeded content. If DB is not connected, About returns 503 with no private details. No login or admin editor is available yet.
6. R2, OAuth, MFA and email delivery are deferred. Don't enable paid services without approval. Review plan limits and billing settings before real use.

Optional GitHub-connected Workers Builds: after the manual smoke test, connect this repo in the Cloudflare dashboard, choose main, build command `npm run verify`, deploy command `npx wrangler deploy`, project root, and set the Worker secret separately. Use one deployment route to avoid duplicate deploys. Review account and target before connecting.

## 4. Development release tests
`npm run verify` performs TypeScript typecheck, Node tests (API and embedded PostgreSQL/PGlite schema/permission/constraint tests), then Vite build.
`npm run deploy:dry-run` also verifies bundling without uploading. Tests use fixtures only. The local schema test is not a live Neon connectivity check.
After you deploy, report the public **development** URL and pass/fail results (not passwords, credentials or private connection strings).

## 5. Parallel working method
- Kiran: GitHub repository, Neon development database, restricted login, Cloudflare dev Worker; verify health and About.
- Assistant: versioned SRS, architecture and proposed module designs; next implement secure auth + tenant onboarding after review.
- Every module will have a Git branch/PR, ordered upgrade migration, affected requirement IDs, tests and release notes.
- No production deployment before tenant, auth, permissions, audit, subscription and privacy checks and your sign-off.

See `docs/DECISIONS.md`, `docs/ARCHITECTURE.md`, and `docs/Tailo_SRS_V101.md`.
