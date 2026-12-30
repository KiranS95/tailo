# V103 — Boutique workspace and access

## 1. Before deploying
Confirm the V102 working deployment and migrations 001/002. Export or create a Neon recovery point/branch if available within your approved plan. Do not change the existing Worker name, live URL, existing environment secrets, or Google OAuth client.

## 2. Database
Run db/migrations/003_boutique_access.sql once in Neon SQL Editor using the same migration owner (not a runtime role). Existing boutique and admin records stay intact. Confirm:

    SELECT version,applied_at FROM tailo.schema_migrations ORDER BY version;

Expected: 001_foundation, 002_super_admin, 003_boutique_access.

The new functions are inaccessible to PUBLIC. The migration grants the Super Admin runtime only the owner-management function.

Create restricted runtime: open db/04_boutique_runtime.sql, replace the temporary password with a new unique temporary value and run it once as migration owner. The role has NOLOGIN. Reset its password in Neon Roles to invalidate that temporary password, then run:

    ALTER ROLE tailo_boutique_runtime LOGIN;

Verify without printing any credentials:

    SELECT
      has_table_privilege('tailo_boutique_runtime','tailo.platform_users','SELECT') AS users_read,
      has_table_privilege('tailo_boutique_runtime','tailo.boutique_identity','SELECT') AS identities_read,
      has_function_privilege('tailo_boutique_runtime','tailo.v103_workspace(text,uuid,text,jsonb)','EXECUTE') AS workspace_access,
      has_function_privilege('tailo_boutique_runtime','tailo.v103_admin_access(text,uuid,text,jsonb)','EXECUTE') AS admin_access,
      has_function_privilege('tailo_public_runtime','tailo.v103_workspace(text,uuid,text,jsonb)','EXECUTE') AS public_workspace;

Expected false, false, true, false, false.

## 3. Upload code
Extract the V103 repository ZIP. Upload the files at the existing GitHub root, not a nested folder; include .github, .gitignore and .node-version. Keep existing repository and Worker named tailo. Commit to main; wait for Cloudflare build. No new Git integration or project. Check /api/health returns {"status":"ok","release":"V103-boutique-access"}.

## 4. Cloudflare secret
In Neon Connect choose the existing production branch, neondb and the new tailo_boutique_runtime role. Copy the connection string securely.
Cloudflare > tailo > Settings > Variables and secrets > Add > Secret:
BOUTIQUE_DATABASE_URL = restricted boutique runtime connection string.
Deploy. Preserve DATABASE_URL, ADMIN_DATABASE_URL, GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET, TAILO_ADMIN_EMAIL, AUTH_ENCRYPTION_KEY.
Do not paste credentials in chat or GitHub.
No change to authorized Google redirect URI. In Google Auth Platform Testing > Audience add each real pilot owner/staff Google account as a test user before they sign in. The Super Admin account can also be invited as an owner for testing; the same verified stable Google subject shares the existing platform user row, but the admin and boutique sessions and authenticators are separate.

## 5. Test Vani Creations
1. Existing /admin > Boutiques > Vani Creations > Owner access. Authorize the exact Gmail/Workspace email of the pilot owner. Use your own account for a first functional test if desired. Do not invite unauthorized addresses. Set branch limit to 1 initially or a higher approved number for branch testing.
2. /boutique > Continue with Google. Sign into the invited account. Complete the separate 'Tailo Boutique' authenticator enrollment, keep its QR/secret private. Confirm Vani Creations in the workspace switcher.
3. Branches: rename the default branch if needed; do not deactivate it. To test another branch, set branch entitlement >=2 in Super Admin first. The API denies an active branch beyond the limit even if UI checks are bypassed.
4. Staff roles: create a role e.g. Tailor with branches.view, orders.manage. Future module permissions are stored; those modules are not enabled yet.
5. Staff access: authorize a second Google account with the role and assigned active branch(es). Manually share /boutique. Add account in Google test users. Sign in in a separate browser/profile. Staff sees only assigned active branches if allowed, not owner management screens. Test role change and revocation from owner account; use revoke/reinvite for assignment changes.
6. Settings: contact details and configurable staff MFA. Owner MFA cannot be disabled. Previously enrolled staff retain MFA even when requirement is switched off; newly authorized staff without existing MFA may sign in without it only if all their boutique policies allow that. Turning MFA on blocks existing sessions until verification.
7. Test unrelated boutique access using a separate authorized test identity; suspended boutique should deny current workspace actions. Do not suspend the real pilot boutique except in a controlled test.
8. Recheck /admin, published About EN/KN and footer logo. If not yet tested, verify save-draft/preview/publish with approved company content.

## Rollback
If deployment fails, roll back to the known V102 Worker version in Cloudflare; additive migration can remain applied. Do not delete tables/rows or rerun migration. Retry after correcting root files/configuration. V102 does not call new functions.

## Release boundaries
Manual assignment only; self-registration, email/password, account recovery, customer/student access, subscription billing, full public directory, measurement master configuration and business modules are subsequent releases. Staff role permissions are cataloged now; server-side business-module enforcement must be implemented and tested as each endpoint is added. No R2 service, payments or additional paid services are provisioned by this release.
