# Tailo V102 — upgrade & acceptance checklist
Date: 29 December 2026 | Development only | Existing Worker: tailo

## 1. Database migration (first)
Use the existing Neon project tailo-dev → production branch → neondb as the migration owner. Take a restore point/backup if supported (no destructive rollback necessary for this additive migration). Do not run 001 again.
Run db/migrations/002_super_admin.sql **once** as the same role that created the foundation. This adds 3 tables, extends About, creates private guarded functions, and retains existing published content.
Verify:
```sql
SELECT version FROM tailo.schema_migrations ORDER BY version;
SELECT count(*) AS total_tables FROM information_schema.tables
 WHERE table_schema='tailo' AND table_type='BASE TABLE';
SELECT language,heading,body FROM tailo.public_about ORDER BY language;
```
Expected versions 001_foundation, 002_super_admin; 19 base tables; V101 published content unchanged. If any failure, stop and capture error (no secrets).

## 2. Restricted admin role
Run db/03_admin_runtime.sql once as migration owner after replacing the temporary password with a unique randomly generated temporary password. It creates a role with NOLOGIN and exact function grants; no private table privileges are assigned.
In Neon Postgres database → Roles → tailo_admin_runtime → Reset password, generate its final password. Wait until reset succeeds. Then execute separately using creator role:
```sql
ALTER ROLE tailo_admin_runtime LOGIN;
SELECT
 has_table_privilege('tailo_admin_runtime','tailo.admin_identity','SELECT') AS identity_read,
 has_table_privilege('tailo_admin_runtime','tailo.platform_users','SELECT') AS private_read,
 has_function_privilege('tailo_admin_runtime','tailo.v102_dashboard(text)','EXECUTE') AS admin_function,
 has_function_privilege('tailo_public_runtime','tailo.v102_dashboard(text)','EXECUTE') AS public_admin,
 has_table_privilege('tailo_public_runtime','tailo.public_about','SELECT') AS public_about;
```
Expected false, false, true, false, true. The functions check an authenticated, MFA-verified, active Super Admin session for operations. The trusted admin runtime role is intentionally separate from the public read-only role. Do not grant it table-owner access.

## 3. GitHub and Cloudflare
Upload the extracted V102 repository contents to your same repo root (not a nested tailo directory); use a single commit "Tailo V102 - Super Admin". Keep hidden .github/.gitignore/.node-version files. Do not upload the zip itself or credentials. The Git-connected Worker builds automatically; build command npm run verify and deploy command npx wrangler deploy. V102 uses the existing live Worker name `tailo` inferred from the deployed URL, and APP_ORIGIN exactly `https://tailo.kskiranswamy.workers.dev`. Check your dashboard and GitHub wrangler config; if the existing Worker is actually named differently, align name to that Worker before deployment rather than creating a second app.

A redeploy does not require recreating the database. Keep existing DATABASE_URL secret for V101 public view. If build fails, do not change the Neon migration or delete data; inspect logs and restore the previous known-good Git revision/Worker version. The migration is backward-compatible with V101.

## 4. Activate actual Super Admin login
This release uses Google OAuth for the first verified owner because Google was an agreed login option, and app-specific TOTP MFA. OAuth does NOT request Google Search indexing, Drive or Gmail permissions. No paid service, no SMS OTP, and no payment gateway.

Create a Google Cloud project/application for Tailo Dev, configure Google Auth platform audience as External/Testing, use only your own Google account as a test user, and create a Web application client. Use only OpenID/email/profile; do not enable unrelated APIs.
Authorized JavaScript origin (if required by console): https://tailo.kskiranswamy.workers.dev
Authorized redirect URI EXACTLY: https://tailo.kskiranswamy.workers.dev/api/auth/callback/google
If Google requires verified domain ownership or rejects workers.dev, stop and report the precise message; don't publicize the app or purchase a domain to bypass it. Acceptance stays pending until an authorized identity provider works.
Cloudflare Workers & Pages → tailo → Settings → Variables and Secrets (runtime, not build), add the following as Secret:
- ADMIN_DATABASE_URL — Neon Connect modal: tailo-dev/production/neondb, tailo_admin_runtime, SSL enabled; copy PostgreSQL connection URI.
- GOOGLE_CLIENT_ID — Google OAuth web client ID.
- GOOGLE_CLIENT_SECRET — Google OAuth web client secret.
- TAILO_ADMIN_EMAIL — the one exact verified Google email allowed to bootstrap the owner account. Use an account protected by Google's own security.
- AUTH_ENCRYPTION_KEY — private, randomly generated 32-byte base64url string without padding (43 characters). Example generation in local Windows PowerShell:
```powershell
$bytes = New-Object byte[] 32
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$rng.GetBytes($bytes)
[Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+','-').Replace('/','_')
$rng.Dispose()
```
Paste directly into the Secret field. Store the key securely; do not change it without a migration/re-enrollment plan. Do not share any actual secrets via chat/GitHub/screenshots. Save/deploy. APP_ORIGIN is already fixed in wrangler.jsonc; do not set it to a build environment variable.

## 5. Live checks (after deploy & configuration)
Open / and /about-kimis-digital; verify existing content still loads; EN/KN switch. Open /api/health; release V102-super-admin. Open /admin and sign in using authorized Google account. First session remains MFA-pending. Scan the generated QR with locally installed authenticator (no external QR service); enter current six-digit code. Sign in must not enter dashboard before successful MFA. Never share QR, secret, or OTP.
Create a disposable test boutique (any non-real business name, unique slug); verify pending with default branch. Approve with a reason; dashboard counts update. Try same slug again (conflict). Suspend with reason, then activate if needed. Use dummy test data only.
Edit company description in both EN and KN, save draft, verify public page unchanged; preview; publish saved draft, verify public page changes. Confirm logo stays on screens. Restore content through a new draft if using test text. Check sign out and revisit protected routes; must require login and MFA again. A wrong account is rejected; invalid/expired OTP denied; at most five attempts per ten-minute window. Do not test by attacking a live system; use own controlled account and avoid locking yourself out.
Verify private API GET /api/admin/dashboard in logged-out session returns 401 (or 503 before config). Any authenticated change requires the correct same-origin POST. Tests do not authenticate to live Google or Neon in the authoring environment.

## 6. Security and recovery
- Auth start state is one use, browser-bound, expires in ten minutes; PKCE and nonce are validated. Sign-in verifies Google's signature, issuer, audience, time and email. First owner is restricted to the configured email and pinned to Google's stable subject, not automatically linked by number or username. Pending sessions expire after ten minutes, authenticated sessions after eight hours, opaque hashes stored in DB, Secure/HttpOnly cookies, same-origin checks for mutations; rotate token after MFA.
- MFA secrets encrypted at rest with a Worker-specific key; no arbitrary HTML About input. RLS private table policies remain absent (deny by default). SECURITY DEFINER functions use scoped privileges and admin guards. This is a development security baseline, not a penetration-test certification.
- If the first Super Admin loses access, use the independently authenticated migration owner and documented support review; no public recovery bypass. Before real usage implement and test secure recovery codes and verified recovery with owner approval. Do not delete or alter the sole admin/Google identity blindly. To revoke existing sessions on owner-compromise incident, migration owner can deliberately delete only tailo.admin_sessions after verifying the incident; preserve audit/identity records. Changing TAILO_ADMIN_EMAIL alone does not transfer pinned ownership. Lost MFA/encryption key requires a reviewed recovery operation; contact the developer.
- No real customer or financial data yet. No broad paid/integrated services. Noindex remains, which is not an access-control mechanism.

## 7. Release limits
Initial one-owner Google + TOTP only; email/password authentication intentionally not implemented yet. Staff/customer/student sign-in and account claiming not implemented. Boutique status changes are platform administration only; the owner portal and owner assignment are later steps. Dashboard is based on actual DB results. Company fields currently plain text in EN/KN; logo selection/media/rich editor and translation manager are future increments. Directory is not launched. No payment gateway will be added. 
