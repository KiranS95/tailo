-- Tailo V102 — incremental migration. Execute ONCE as the same migration owner as 001.
-- No tenant, account, financial record, or existing publication is deleted.
BEGIN;
SET LOCAL search_path = tailo, pg_catalog, pg_temp;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM tailo.schema_migrations WHERE version='001_foundation') THEN
    RAISE EXCEPTION 'Foundation migration 001 required';
  END IF;
END $$;
CREATE TABLE tailo.admin_identity (
  user_id uuid PRIMARY KEY REFERENCES tailo.platform_super_admins(user_id),
  google_sub text NOT NULL UNIQUE CHECK (length(google_sub) BETWEEN 1 AND 255),
  google_email text NOT NULL CHECK (length(google_email) BETWEEN 3 AND 254),
  mfa_cipher text,
  mfa_confirmed boolean NOT NULL DEFAULT false,
  last_totp_step bigint,
  attempt_window_start timestamptz,
  attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (NOT mfa_confirmed OR mfa_cipher IS NOT NULL)
);
CREATE TABLE tailo.admin_oauth_requests (
  state_hash text PRIMARY KEY CHECK (state_hash ~ '^[0-9a-f]{64}$'),
  browser_hash text NOT NULL CHECK (browser_hash ~ '^[0-9a-f]{64}$'),
  verifier text NOT NULL, nonce text NOT NULL,
  expires_at timestamptz NOT NULL
);
CREATE TABLE tailo.admin_sessions (
  token_hash text PRIMARY KEY CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid NOT NULL REFERENCES tailo.admin_identity(user_id),
  mfa_verified boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL
);
CREATE INDEX admin_sessions_user_idx ON tailo.admin_sessions(user_id);
ALTER TABLE tailo.admin_identity ENABLE ROW LEVEL SECURITY;
ALTER TABLE tailo.admin_oauth_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE tailo.admin_sessions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON tailo.admin_identity,tailo.admin_oauth_requests,tailo.admin_sessions FROM PUBLIC;

ALTER TABLE tailo.about_versions ADD COLUMN website text NOT NULL DEFAULT '',
  ADD COLUMN contact_email text NOT NULL DEFAULT '',
  ADD COLUMN contact_phone text NOT NULL DEFAULT '';
ALTER TABLE tailo.about_translations ADD COLUMN vision text NOT NULL DEFAULT '',
  ADD COLUMN mission text NOT NULL DEFAULT '', ADD COLUMN services text NOT NULL DEFAULT '';
-- Keep all V101 view columns and privileges, add optional published fields.
CREATE OR REPLACE VIEW tailo.public_about AS
SELECT v.company_name,v.tagline,t.language,t.heading,t.body,v.published_at,
       v.website,v.contact_email,v.contact_phone,t.vision,t.mission,t.services
FROM tailo.about_versions v JOIN tailo.about_translations t ON t.version_id=v.id
WHERE v.state='published';
CREATE UNIQUE INDEX one_draft_about ON tailo.about_versions((1)) WHERE state='draft';

-- Callable only from the restricted ADMIN_DATABASE_URL role, never anonymous/public.
-- All functions explicitly resolve schema names; no dynamic SQL from input.
CREATE FUNCTION tailo.v102_oauth_start(p_state text,p_browser text,p_verifier text,p_nonce text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
BEGIN
  PERFORM pg_advisory_xact_lock(102003);
  DELETE FROM tailo.admin_oauth_requests WHERE expires_at < clock_timestamp();
  IF (SELECT count(*) FROM tailo.admin_oauth_requests)>=500 THEN
    RAISE EXCEPTION 'Too many pending sign-in requests' USING ERRCODE='53300';
  END IF;
  INSERT INTO tailo.admin_oauth_requests(state_hash,browser_hash,verifier,nonce,expires_at)
  VALUES (p_state,p_browser,p_verifier,p_nonce,clock_timestamp()+interval '10 minutes');
END $$;
CREATE FUNCTION tailo.v102_oauth_consume(p_state text,p_browser text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE result jsonb;
BEGIN
  DELETE FROM tailo.admin_oauth_requests
   WHERE state_hash=p_state AND browser_hash=p_browser AND expires_at>clock_timestamp()
   RETURNING jsonb_build_object('verifier',verifier,'nonce',nonce) INTO result;
  RETURN result;
END $$;
-- Worker must validate signed Google ID token and explicit owner-email configuration first.
-- This migration supports exactly one initial Super Admin, pinned to Google's stable subject.
CREATE FUNCTION tailo.v102_begin_admin_session(p_sub text,p_email text,p_name text,p_token text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v_user uuid;
BEGIN
  PERFORM pg_advisory_xact_lock(102001);
  SELECT user_id INTO v_user FROM tailo.admin_identity WHERE google_sub=p_sub;
  IF v_user IS NULL THEN
    IF EXISTS(SELECT 1 FROM tailo.platform_super_admins) OR EXISTS(SELECT 1 FROM tailo.admin_identity) THEN
      RETURN false;
    END IF;
    INSERT INTO tailo.platform_users(display_name) VALUES (left(p_name,200)) RETURNING id INTO v_user;
    INSERT INTO tailo.platform_super_admins(user_id) VALUES(v_user);
    INSERT INTO tailo.admin_identity(user_id,google_sub,google_email) VALUES(v_user,p_sub,lower(p_email));
    INSERT INTO tailo.audit_events(actor_user_id,event_type,entity_type,entity_id,reason)
      VALUES(v_user,'admin.provisioned','platform_user',v_user,'Initial verified Google identity');
  END IF;
  IF NOT EXISTS(SELECT 1 FROM tailo.admin_identity i JOIN tailo.platform_users u ON u.id=i.user_id
     JOIN tailo.platform_super_admins a ON a.user_id=u.id
     WHERE i.user_id=v_user AND i.google_email=lower(p_email) AND u.status='active') THEN RETURN false; END IF;
  DELETE FROM tailo.admin_sessions WHERE expires_at<=clock_timestamp()
    OR (user_id=v_user AND NOT mfa_verified);
  INSERT INTO tailo.admin_sessions(token_hash,user_id,expires_at)
  VALUES(p_token,v_user,clock_timestamp()+interval '10 minutes');
  RETURN true;
END $$;
CREATE FUNCTION tailo.v102_session(p_token text)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT jsonb_build_object('state',CASE WHEN s.mfa_verified THEN 'authenticated' ELSE 'mfa_pending' END,
  'email',i.google_email,'name',u.display_name,'enrollmentRequired',NOT i.mfa_confirmed)
 FROM tailo.admin_sessions s JOIN tailo.admin_identity i ON i.user_id=s.user_id
 JOIN tailo.platform_users u ON u.id=i.user_id JOIN tailo.platform_super_admins a ON a.user_id=u.id
 WHERE s.token_hash=p_token AND s.expires_at>clock_timestamp() AND u.status='active'
   AND (NOT s.mfa_verified OR i.mfa_confirmed);
$$;
CREATE FUNCTION tailo.v102_mfa_prepare(p_token text,p_cipher text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v_user uuid; v_cipher text;
BEGIN
  SELECT s.user_id INTO v_user FROM tailo.admin_sessions s JOIN tailo.admin_identity i ON i.user_id=s.user_id
  JOIN tailo.platform_users u ON u.id=i.user_id JOIN tailo.platform_super_admins a ON a.user_id=u.id
  WHERE s.token_hash=p_token AND NOT s.mfa_verified AND s.expires_at>clock_timestamp()
  AND u.status='active' AND NOT i.mfa_confirmed;
  IF v_user IS NULL THEN RETURN NULL; END IF;
  UPDATE tailo.admin_identity SET mfa_cipher=coalesce(mfa_cipher,p_cipher)
  WHERE user_id=v_user AND NOT mfa_confirmed RETURNING mfa_cipher INTO v_cipher;
  RETURN v_cipher;
END $$;
-- Persistent per-account rate limit, including across fresh OAuth sessions.
CREATE FUNCTION tailo.v102_mfa_attempt(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v_user uuid; v_cipher text; v_count integer; v_start timestamptz;
BEGIN
  SELECT s.user_id INTO v_user FROM tailo.admin_sessions s JOIN tailo.platform_users u ON u.id=s.user_id
  JOIN tailo.platform_super_admins a ON a.user_id=u.id
  WHERE s.token_hash=p_token AND NOT s.mfa_verified AND s.expires_at>clock_timestamp() AND u.status='active';
  IF v_user IS NULL THEN RETURN jsonb_build_object('state','invalid'); END IF;
  SELECT mfa_cipher,attempt_count,attempt_window_start INTO v_cipher,v_count,v_start
  FROM tailo.admin_identity WHERE user_id=v_user FOR UPDATE;
  IF v_cipher IS NULL THEN RETURN jsonb_build_object('state','enrollment_required'); END IF;
  IF v_start IS NULL OR v_start<=clock_timestamp()-interval '10 minutes' THEN v_count=0; v_start=clock_timestamp(); END IF;
  IF v_count>=5 THEN RETURN jsonb_build_object('state','locked'); END IF;
  UPDATE tailo.admin_identity SET attempt_count=v_count+1,attempt_window_start=v_start WHERE user_id=v_user;
  RETURN jsonb_build_object('state','allowed','cipher',v_cipher);
END $$;
CREATE FUNCTION tailo.v102_mfa_complete(p_old text,p_new text,p_step bigint,p_cipher text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v_user uuid; v_last bigint; v_cipher text; current_step bigint;
BEGIN
  -- Serialize session consumption and OTP counter update.
  SELECT s.user_id INTO v_user FROM tailo.admin_sessions s JOIN tailo.platform_users u ON u.id=s.user_id
  JOIN tailo.platform_super_admins a ON a.user_id=u.id
  WHERE s.token_hash=p_old AND NOT s.mfa_verified AND s.expires_at>clock_timestamp()
  AND u.status='active' FOR UPDATE OF s;
  IF v_user IS NULL THEN RETURN false; END IF;
  SELECT last_totp_step,mfa_cipher INTO v_last,v_cipher FROM tailo.admin_identity WHERE user_id=v_user FOR UPDATE;
  current_step=floor(extract(epoch FROM clock_timestamp())/30)::bigint;
  IF v_cipher IS NULL OR v_cipher<>p_cipher OR p_step NOT BETWEEN current_step-1 AND current_step+1
     OR (v_last IS NOT NULL AND p_step<=v_last) THEN RETURN false; END IF;
  UPDATE tailo.admin_identity SET mfa_confirmed=true,last_totp_step=p_step,
    attempt_count=0,attempt_window_start=NULL WHERE user_id=v_user;
  DELETE FROM tailo.admin_sessions WHERE token_hash=p_old;
  INSERT INTO tailo.admin_sessions(token_hash,user_id,mfa_verified,expires_at)
    VALUES(p_new,v_user,true,clock_timestamp()+interval '8 hours');
  INSERT INTO tailo.audit_events(actor_user_id,event_type,entity_type,entity_id)
    VALUES(v_user,'admin.signed_in','platform_user',v_user);
  RETURN true;
END $$;
CREATE FUNCTION tailo.v102_logout(p_token text)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 DELETE FROM tailo.admin_sessions WHERE token_hash=p_token;
$$;
-- Internal guard: do not grant it directly to untrusted browser or public DB credential.
CREATE FUNCTION tailo.v102_require_admin(p_token text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v_user uuid;
BEGIN
 SELECT s.user_id INTO v_user FROM tailo.admin_sessions s
 JOIN tailo.admin_identity i ON i.user_id=s.user_id
 JOIN tailo.platform_super_admins a ON a.user_id=s.user_id
 JOIN tailo.platform_users u ON u.id=s.user_id
 WHERE s.token_hash=p_token AND s.mfa_verified AND s.expires_at>clock_timestamp()
   AND i.mfa_confirmed AND u.status='active';
 IF v_user IS NULL THEN RAISE EXCEPTION 'admin_required' USING ERRCODE='28000'; END IF;
 RETURN v_user;
END $$;
CREATE FUNCTION tailo.v102_dashboard(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
BEGIN
 PERFORM tailo.v102_require_admin(p_token);
 RETURN jsonb_build_object(
 'boutiques',(SELECT count(*) FROM tailo.boutiques),
 'activeBoutiques',(SELECT count(*) FROM tailo.boutiques WHERE status='active'),
 'pendingBoutiques',(SELECT count(*) FROM tailo.boutiques WHERE status='pending'),
 'branches',(SELECT count(*) FROM tailo.branches WHERE is_active),
 'users',(SELECT count(*) FROM tailo.platform_users WHERE status='active'),
 'recentActivity',(SELECT coalesce(jsonb_agg(q),'[]'::jsonb) FROM (
 SELECT event_type,entity_type,reason,occurred_at FROM tailo.audit_events ORDER BY occurred_at DESC LIMIT 10) q)
 );
END $$;
CREATE FUNCTION tailo.v102_boutiques(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
BEGIN
 PERFORM tailo.v102_require_admin(p_token);
 RETURN (SELECT coalesce(jsonb_agg(q),'[]'::jsonb) FROM (
 SELECT b.id,b.name,b.slug,b.status,b.timezone,b.created_at,b.directory_visible,
 (SELECT count(*) FROM tailo.branches br WHERE br.boutique_id=b.id AND br.is_active) AS branch_count
 FROM tailo.boutiques b ORDER BY b.created_at DESC LIMIT 500) q);
END $$;
CREATE FUNCTION tailo.v102_create_boutique(p_token text,p_name text,p_slug text,p_branch text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v_actor uuid; v_id uuid;
BEGIN
 v_actor=tailo.v102_require_admin(p_token);
 IF p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 200 OR
    p_branch IS NULL OR length(btrim(p_branch)) NOT BETWEEN 1 AND 200 OR
    p_slug IS NULL OR length(p_slug) NOT BETWEEN 3 AND 80 OR p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' THEN
    RAISE EXCEPTION 'invalid_boutique' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.boutiques(name,slug,status) VALUES(btrim(p_name),p_slug,'pending') RETURNING id INTO v_id;
 INSERT INTO tailo.branches(boutique_id,code,name,is_default) VALUES(v_id,'MAIN',btrim(p_branch),true);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,reason)
 VALUES(v_id,v_actor,'boutique.created','boutique',v_id,'Manual registration');
 RETURN v_id;
END $$;
CREATE FUNCTION tailo.v102_set_boutique_status(p_token text,p_id uuid,p_status text,p_reason text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v_actor uuid; v_old text;
BEGIN
 v_actor=tailo.v102_require_admin(p_token);
 SELECT status INTO v_old FROM tailo.boutiques WHERE id=p_id FOR UPDATE;
 IF v_old IS NULL THEN RETURN false; END IF;
 IF p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 3 AND 500 THEN
  RAISE EXCEPTION 'reason_required' USING ERRCODE='22023'; END IF;
 IF NOT coalesce(((v_old='pending' AND p_status IN ('active','rejected')) OR
   (v_old='active' AND p_status IN ('suspended','inactive')) OR
   (v_old='suspended' AND p_status IN ('active','inactive')) OR
   (v_old='rejected' AND p_status='pending') OR
   (v_old='inactive' AND p_status='active')),false) THEN
  RAISE EXCEPTION 'invalid_transition' USING ERRCODE='22023'; END IF;
 UPDATE tailo.boutiques SET status=p_status,updated_at=clock_timestamp(),
   directory_visible=CASE WHEN p_status='active' THEN directory_visible ELSE false END WHERE id=p_id;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,reason,details)
 VALUES(p_id,v_actor,'boutique.status_changed','boutique',p_id,btrim(p_reason),
   jsonb_build_object('before',v_old,'after',p_status));
 RETURN true;
END $$;
-- Snapshot public/published and draft separately. Public endpoint never reads drafts.
CREATE FUNCTION tailo.v102_about_snapshot(p_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE result jsonb;
BEGIN
 PERFORM tailo.v102_require_admin(p_token);
 SELECT jsonb_build_object('published',(SELECT q.obj FROM (
   SELECT jsonb_build_object('id',v.id,'companyName',v.company_name,'tagline',v.tagline,'website',v.website,
     'contactEmail',v.contact_email,'contactPhone',v.contact_phone,'publishedAt',v.published_at,
     'translations',(SELECT jsonb_object_agg(t.language,jsonb_build_object('heading',t.heading,'body',t.body,
       'vision',t.vision,'mission',t.mission,'services',t.services)) FROM tailo.about_translations t WHERE t.version_id=v.id)) obj
   FROM tailo.about_versions v WHERE v.state='published') q),
   'draft',(SELECT q.obj FROM (
   SELECT jsonb_build_object('id',v.id,'companyName',v.company_name,'tagline',v.tagline,'website',v.website,
     'contactEmail',v.contact_email,'contactPhone',v.contact_phone,
     'translations',(SELECT jsonb_object_agg(t.language,jsonb_build_object('heading',t.heading,'body',t.body,
       'vision',t.vision,'mission',t.mission,'services',t.services)) FROM tailo.about_translations t WHERE t.version_id=v.id)) obj
   FROM tailo.about_versions v WHERE v.state='draft') q)) INTO result;
 RETURN result;
END $$;
CREATE FUNCTION tailo.v102_save_about(p_token text,p_data jsonb,p_expected uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v_actor uuid; v_id uuid; v_prior uuid; v_language text; v_translation jsonb;
BEGIN
 v_actor=tailo.v102_require_admin(p_token);
 PERFORM pg_advisory_xact_lock(102002);
 SELECT id INTO v_prior FROM tailo.about_versions WHERE state='draft';
 IF v_prior IS DISTINCT FROM p_expected THEN RAISE EXCEPTION 'draft_conflict' USING ERRCODE='40001'; END IF;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' OR
    coalesce(length(btrim(p_data->>'companyName')),0) NOT BETWEEN 1 AND 200 OR
    coalesce(length(p_data->>'tagline'),0)>200 OR coalesce(length(p_data->>'website'),0)>500 OR
    coalesce(length(p_data->>'contactEmail'),0)>254 OR coalesce(length(p_data->>'contactPhone'),0)>40
 THEN RAISE EXCEPTION 'invalid_content' USING ERRCODE='22023'; END IF;
 UPDATE tailo.about_versions SET state='archived' WHERE state='draft';
 INSERT INTO tailo.about_versions(company_name,tagline,website,contact_email,contact_phone,created_by)
 VALUES(btrim(p_data->>'companyName'),coalesce(p_data->>'tagline',''),coalesce(p_data->>'website',''),
   coalesce(p_data->>'contactEmail',''),coalesce(p_data->>'contactPhone',''),v_actor)
 RETURNING id INTO v_id;
 FOREACH v_language IN ARRAY ARRAY['en','kn'] LOOP
   v_translation=p_data->'translations'->v_language;
   IF jsonb_typeof(v_translation) IS DISTINCT FROM 'object' OR
     coalesce(length(btrim(v_translation->>'heading')),0) NOT BETWEEN 1 AND 200 OR
     coalesce(length(btrim(v_translation->>'body')),0) NOT BETWEEN 1 AND 10000 OR
     coalesce(length(v_translation->>'vision'),0)>3000 OR coalesce(length(v_translation->>'mission'),0)>3000 OR
     coalesce(length(v_translation->>'services'),0)>3000
   THEN RAISE EXCEPTION 'invalid_translation' USING ERRCODE='22023'; END IF;
   INSERT INTO tailo.about_translations(version_id,language,heading,body,vision,mission,services)
   VALUES(v_id,v_language,btrim(v_translation->>'heading'),v_translation->>'body',
     coalesce(v_translation->>'vision',''),coalesce(v_translation->>'mission',''),coalesce(v_translation->>'services',''));
 END LOOP;
 INSERT INTO tailo.audit_events(actor_user_id,event_type,entity_type,entity_id)
 VALUES(v_actor,'about.draft_saved','about_version',v_id);
 RETURN v_id;
END $$;
CREATE FUNCTION tailo.v102_publish_about(p_token text,p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v_actor uuid;
BEGIN
 v_actor=tailo.v102_require_admin(p_token);
 PERFORM pg_advisory_xact_lock(102002);
 IF NOT EXISTS(SELECT 1 FROM tailo.about_versions WHERE id=p_id AND state='draft') THEN RETURN false; END IF;
 IF (SELECT count(*) FROM tailo.about_translations WHERE version_id=p_id AND language IN ('en','kn'))<>2 THEN RETURN false; END IF;
 UPDATE tailo.about_versions SET state='archived' WHERE state='published';
 UPDATE tailo.about_versions SET state='published',published_at=clock_timestamp() WHERE id=p_id;
 INSERT INTO tailo.audit_events(actor_user_id,event_type,entity_type,entity_id)
 VALUES(v_actor,'about.published','about_version',p_id);
 RETURN true;
END $$;
-- Remove the PostgreSQL default EXECUTE permission from every new function.
REVOKE ALL ON FUNCTION tailo.v102_oauth_start(text,text,text,text),tailo.v102_oauth_consume(text,text),
 tailo.v102_begin_admin_session(text,text,text,text),tailo.v102_session(text),
 tailo.v102_mfa_prepare(text,text),tailo.v102_mfa_attempt(text),tailo.v102_mfa_complete(text,text,bigint,text),
 tailo.v102_logout(text),tailo.v102_require_admin(text),tailo.v102_dashboard(text),tailo.v102_boutiques(text),
 tailo.v102_create_boutique(text,text,text,text),tailo.v102_set_boutique_status(text,uuid,text,text),
 tailo.v102_about_snapshot(text),tailo.v102_save_about(text,jsonb,uuid),tailo.v102_publish_about(text,uuid) FROM PUBLIC;
INSERT INTO tailo.schema_migrations(version) VALUES('002_super_admin');
COMMIT;
