-- Run after 003 as migration owner. Reset the temporary password in Neon before enabling LOGIN.
BEGIN;
CREATE ROLE tailo_boutique_runtime NOLOGIN NOINHERIT NOCREATEDB NOCREATEROLE PASSWORD 'REPLACE_WITH_UNIQUE_TEMPORARY_PASSWORD';
GRANT USAGE ON SCHEMA tailo TO tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v103_oauth_start(text,text,text,text),tailo.v103_oauth_consume(text,text),
 tailo.v103_begin_session(text,text,text,text),tailo.v103_session(text),tailo.v103_mfa_prepare(text,text),
 tailo.v103_mfa_attempt(text),tailo.v103_mfa_complete(text,text,bigint,text),tailo.v103_logout(text),
 tailo.v103_workspace(text,uuid,text,jsonb) TO tailo_boutique_runtime;
COMMIT;
-- After password reset: ALTER ROLE tailo_boutique_runtime LOGIN;
