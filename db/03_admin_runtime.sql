-- Run in Neon SQL Editor as migration owner after 002. Replace the temporary password.
-- NOLOGIN until password RESET in Neon Roles; never use temporary password in the app.
BEGIN;
CREATE ROLE tailo_admin_runtime NOLOGIN NOINHERIT NOCREATEDB NOCREATEROLE
 PASSWORD 'REPLACE_WITH_UNIQUE_TEMPORARY_PASSWORD';
GRANT USAGE ON SCHEMA tailo TO tailo_admin_runtime;
GRANT EXECUTE ON FUNCTION tailo.v102_oauth_start(text,text,text,text),tailo.v102_oauth_consume(text,text),
 tailo.v102_begin_admin_session(text,text,text,text),tailo.v102_session(text),
 tailo.v102_mfa_prepare(text,text),tailo.v102_mfa_attempt(text),tailo.v102_mfa_complete(text,text,bigint,text),
 tailo.v102_logout(text),tailo.v102_dashboard(text),tailo.v102_boutiques(text),
 tailo.v102_create_boutique(text,text,text,text),tailo.v102_set_boutique_status(text,uuid,text,text),
 tailo.v102_about_snapshot(text),tailo.v102_save_about(text,jsonb,uuid),tailo.v102_publish_about(text,uuid)
 TO tailo_admin_runtime;
COMMIT;
-- After successfully resetting the password in Neon Roles, execute separately:
-- ALTER ROLE tailo_admin_runtime LOGIN;
