-- Tailo V103: additive tenant access migration. Run as the same migration owner as 001/002.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM tailo.schema_migrations WHERE version='002_super_admin') THEN RAISE EXCEPTION 'Migration 002 required'; END IF; END $$;
CREATE TABLE tailo.boutique_entitlements (
 boutique_id uuid PRIMARY KEY REFERENCES tailo.boutiques(id),
 branch_limit integer NOT NULL DEFAULT 1 CHECK(branch_limit BETWEEN 1 AND 100),
 staff_mfa_required boolean NOT NULL DEFAULT true,
 contact_email text NOT NULL DEFAULT '', contact_phone text NOT NULL DEFAULT '',
 address text NOT NULL DEFAULT ''
);
CREATE TABLE tailo.boutique_access_invites (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id),
 email text NOT NULL CHECK(length(email) BETWEEN 3 AND 254 AND email=lower(email)),
 kind text NOT NULL CHECK(kind IN ('owner','staff')),
 role_id uuid, branch_ids uuid[] NOT NULL DEFAULT '{}',
 state text NOT NULL DEFAULT 'pending' CHECK(state IN ('pending','accepted','revoked')),
 user_id uuid REFERENCES tailo.platform_users(id), created_at timestamptz NOT NULL DEFAULT now(),
 created_by uuid NOT NULL REFERENCES tailo.platform_users(id),
 UNIQUE(boutique_id,email),
 FOREIGN KEY(boutique_id,role_id) REFERENCES tailo.boutique_roles(boutique_id,id),
 CHECK((kind='owner' AND role_id IS NULL AND cardinality(branch_ids)=0) OR (kind='staff' AND role_id IS NOT NULL AND cardinality(branch_ids)>0))
);
CREATE TABLE tailo.boutique_identity (
 user_id uuid PRIMARY KEY REFERENCES tailo.platform_users(id), google_sub text NOT NULL UNIQUE,
 email text NOT NULL, mfa_cipher text, mfa_confirmed boolean NOT NULL DEFAULT false,
 last_totp_step bigint, attempt_start timestamptz, attempt_count integer NOT NULL DEFAULT 0,
 CHECK(NOT mfa_confirmed OR mfa_cipher IS NOT NULL)
);
CREATE TABLE tailo.boutique_oauth_requests (
 state_hash text PRIMARY KEY CHECK(state_hash ~ '^[0-9a-f]{64}$'), browser_hash text NOT NULL CHECK(browser_hash ~ '^[0-9a-f]{64}$'),
 verifier text NOT NULL, nonce text NOT NULL, expires_at timestamptz NOT NULL
);
CREATE TABLE tailo.boutique_sessions (
 token_hash text PRIMARY KEY CHECK(token_hash ~ '^[0-9a-f]{64}$'),
 user_id uuid NOT NULL REFERENCES tailo.boutique_identity(user_id),
 state text NOT NULL CHECK(state IN ('pending','authenticated')), mfa_verified boolean NOT NULL DEFAULT false,
 expires_at timestamptz NOT NULL
);
CREATE INDEX boutique_session_user_idx ON tailo.boutique_sessions(user_id);
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['boutique_entitlements','boutique_access_invites','boutique_identity','boutique_oauth_requests','boutique_sessions'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC',t);
END LOOP; END $$;
INSERT INTO tailo.boutique_entitlements(boutique_id,branch_limit)
 SELECT b.id,greatest(1,(SELECT count(*) FROM tailo.branches br WHERE br.boutique_id=b.id AND br.is_active)) FROM tailo.boutiques b;
INSERT INTO tailo.permissions(code,description) VALUES
 ('branches.view','View assigned branches'),('customers.manage','Manage customers and measurements'),
 ('orders.manage','Manage stitching orders'),('courses.manage','Manage courses and students'),
 ('products.manage','Manage stock and sales'),('finance.view','View finance'),('reports.view','View reports')
 ON CONFLICT(code) DO NOTHING;

CREATE FUNCTION tailo.v103_oauth_start(p_state text,p_browser text,p_verifier text,p_nonce text) RETURNS void
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(103003);
 DELETE FROM tailo.boutique_oauth_requests WHERE expires_at<=clock_timestamp();
 IF (SELECT count(*) FROM tailo.boutique_oauth_requests)>=500 THEN RAISE EXCEPTION 'Too many requests' USING ERRCODE='53300'; END IF;
 INSERT INTO tailo.boutique_oauth_requests VALUES(p_state,p_browser,p_verifier,p_nonce,clock_timestamp()+interval '10 minutes');
END $$;
CREATE FUNCTION tailo.v103_oauth_consume(p_state text,p_browser text) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE result jsonb; BEGIN
 DELETE FROM tailo.boutique_oauth_requests WHERE state_hash=p_state AND browser_hash=p_browser AND expires_at>clock_timestamp()
 RETURNING jsonb_build_object('verifier',verifier,'nonce',nonce) INTO result; RETURN result;
END $$;
CREATE FUNCTION tailo.v103_needs_mfa(p_user uuid) RETURNS boolean LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT EXISTS(SELECT 1 FROM tailo.boutique_memberships m JOIN tailo.boutiques b ON b.id=m.boutique_id
 LEFT JOIN tailo.boutique_entitlements e ON e.boutique_id=b.id
 WHERE m.user_id=p_user AND m.status='active' AND b.status='active'
 AND (m.membership_type='owner' OR coalesce(e.staff_mfa_required,true)))
 OR EXISTS(SELECT 1 FROM tailo.boutique_identity i WHERE i.user_id=p_user AND i.mfa_confirmed);
$$;
-- Worker verifies Google's signed token, issuer, nonce, audience, and authoritative verified email.
CREATE FUNCTION tailo.v103_begin_session(p_sub text,p_email text,p_name text,p_token text) RETURNS boolean
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid; inv tailo.boutique_access_invites%ROWTYPE; pending boolean;
BEGIN
 PERFORM pg_advisory_xact_lock(103001);
 SELECT user_id INTO u FROM tailo.boutique_identity WHERE google_sub=p_sub;
 IF u IS NOT NULL AND NOT EXISTS(SELECT 1 FROM tailo.boutique_identity WHERE user_id=u AND email=lower(p_email)) THEN RETURN false; END IF;
 IF u IS NULL THEN
   SELECT user_id INTO u FROM tailo.admin_identity WHERE google_sub=p_sub AND google_email=lower(p_email);
   IF EXISTS(SELECT 1 FROM tailo.admin_identity WHERE google_sub=p_sub AND google_email<>lower(p_email)) THEN RETURN false; END IF;
   IF EXISTS(SELECT 1 FROM tailo.boutique_identity WHERE email=lower(p_email)) OR
     EXISTS(SELECT 1 FROM tailo.admin_identity WHERE google_email=lower(p_email) AND google_sub<>p_sub) THEN RETURN false; END IF;
   IF NOT EXISTS(SELECT 1 FROM tailo.boutique_access_invites i JOIN tailo.boutiques b ON b.id=i.boutique_id
     WHERE i.email=lower(p_email) AND i.state='pending' AND b.status='active') THEN RETURN false; END IF;
   IF u IS NULL THEN INSERT INTO tailo.platform_users(display_name) VALUES(left(p_name,200)) RETURNING id INTO u; END IF;
   INSERT INTO tailo.boutique_identity(user_id,google_sub,email) VALUES(u,p_sub,lower(p_email));
 END IF;
 IF NOT EXISTS(SELECT 1 FROM tailo.platform_users WHERE id=u AND status='active') THEN RETURN false; END IF;
 FOR inv IN SELECT i.* FROM tailo.boutique_access_invites i JOIN tailo.boutiques b ON b.id=i.boutique_id
  WHERE i.email=lower(p_email) AND i.state='pending' AND b.status='active' ORDER BY i.id FOR UPDATE OF i
 LOOP
  -- Never change an active membership's kind or assignments by accepting another invitation.
  IF EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=inv.boutique_id AND user_id=u AND status='active') THEN CONTINUE; END IF;
  IF inv.kind='staff' AND EXISTS(SELECT 1 FROM unnest(inv.branch_ids) x WHERE NOT EXISTS(
    SELECT 1 FROM tailo.branches br WHERE br.id=x AND br.boutique_id=inv.boutique_id AND br.is_active)) THEN CONTINUE; END IF;
  INSERT INTO tailo.boutique_memberships(boutique_id,user_id,membership_type,status) VALUES(inv.boutique_id,u,inv.kind,'active')
   ON CONFLICT(boutique_id,user_id) DO UPDATE SET membership_type=excluded.membership_type,status='active';
  DELETE FROM tailo.membership_roles WHERE boutique_id=inv.boutique_id AND user_id=u;
  DELETE FROM tailo.membership_branches WHERE boutique_id=inv.boutique_id AND user_id=u;
  IF inv.kind='staff' THEN
   INSERT INTO tailo.membership_roles VALUES(inv.boutique_id,u,inv.role_id);
   INSERT INTO tailo.membership_branches SELECT inv.boutique_id,u,x FROM unnest(inv.branch_ids) x;
  END IF;
  UPDATE tailo.boutique_access_invites SET state='accepted',user_id=u WHERE id=inv.id;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id)
   VALUES(inv.boutique_id,u,'membership.accepted','membership',inv.id);
 END LOOP;
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships m JOIN tailo.boutiques b ON b.id=m.boutique_id
  WHERE m.user_id=u AND m.status='active' AND b.status='active') THEN RETURN false; END IF;
 pending=tailo.v103_needs_mfa(u);
 DELETE FROM tailo.boutique_sessions WHERE expires_at<=clock_timestamp() OR (user_id=u AND state='pending');
 INSERT INTO tailo.boutique_sessions VALUES(p_token,u,CASE WHEN pending THEN 'pending' ELSE 'authenticated' END,false,
  clock_timestamp()+CASE WHEN pending THEN interval '10 minutes' ELSE interval '8 hours' END);
 RETURN true;
END $$;
CREATE FUNCTION tailo.v103_session(p_token text) RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT jsonb_build_object('state',CASE WHEN s.state='pending' OR (tailo.v103_needs_mfa(s.user_id) AND NOT s.mfa_verified) THEN 'mfa_pending' ELSE 'authenticated' END,
 'email',i.email,'name',u.display_name,'enrollmentRequired',NOT i.mfa_confirmed,
 'memberships',CASE WHEN s.state='authenticated' AND (s.mfa_verified OR NOT tailo.v103_needs_mfa(s.user_id)) THEN
 (SELECT coalesce(jsonb_agg(jsonb_build_object('id',b.id,'name',b.name,'slug',b.slug,'kind',m.membership_type) ORDER BY b.name),'[]'::jsonb)
 FROM tailo.boutique_memberships m JOIN tailo.boutiques b ON b.id=m.boutique_id WHERE m.user_id=s.user_id AND m.status='active' AND b.status='active')
 ELSE '[]'::jsonb END)
 FROM tailo.boutique_sessions s JOIN tailo.boutique_identity i ON i.user_id=s.user_id JOIN tailo.platform_users u ON u.id=s.user_id
 WHERE s.token_hash=p_token AND s.expires_at>clock_timestamp() AND u.status='active';
$$;
CREATE FUNCTION tailo.v103_mfa_prepare(p_token text,p_cipher text) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid; result text; BEGIN
 SELECT s.user_id INTO u FROM tailo.boutique_sessions s JOIN tailo.platform_users p ON p.id=s.user_id
 WHERE s.token_hash=p_token AND s.expires_at>clock_timestamp() AND p.status='active' AND NOT s.mfa_verified AND tailo.v103_needs_mfa(s.user_id);
 UPDATE tailo.boutique_identity SET mfa_cipher=coalesce(mfa_cipher,p_cipher) WHERE user_id=u AND NOT mfa_confirmed RETURNING mfa_cipher INTO result;
 RETURN result;
END $$;
CREATE FUNCTION tailo.v103_mfa_attempt(p_token text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid; c text; n integer; started timestamptz; BEGIN
 SELECT s.user_id INTO u FROM tailo.boutique_sessions s JOIN tailo.platform_users p ON p.id=s.user_id
 WHERE s.token_hash=p_token AND s.expires_at>clock_timestamp() AND p.status='active' AND NOT s.mfa_verified AND tailo.v103_needs_mfa(s.user_id);
 IF u IS NULL THEN RETURN jsonb_build_object('state','invalid'); END IF;
 SELECT mfa_cipher,attempt_count,attempt_start INTO c,n,started FROM tailo.boutique_identity WHERE user_id=u FOR UPDATE;
 IF c IS NULL THEN RETURN jsonb_build_object('state','enrollment_required'); END IF;
 IF started IS NULL OR started<clock_timestamp()-interval '10 minutes' THEN n=0; started=clock_timestamp(); END IF;
 IF n>=5 THEN RETURN jsonb_build_object('state','locked'); END IF;
 UPDATE tailo.boutique_identity SET attempt_count=n+1,attempt_start=started WHERE user_id=u;
 RETURN jsonb_build_object('state','allowed','cipher',c);
END $$;
CREATE FUNCTION tailo.v103_mfa_complete(p_token text,p_new text,p_step bigint,p_cipher text) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid; last_step bigint; c text; current_step bigint; BEGIN
 SELECT s.user_id INTO u FROM tailo.boutique_sessions s JOIN tailo.platform_users p ON p.id=s.user_id
 WHERE s.token_hash=p_token AND s.expires_at>clock_timestamp() AND p.status='active' AND NOT s.mfa_verified AND tailo.v103_needs_mfa(s.user_id) FOR UPDATE OF s;
 IF u IS NULL THEN RETURN false; END IF;
 SELECT last_totp_step,mfa_cipher INTO last_step,c FROM tailo.boutique_identity WHERE user_id=u FOR UPDATE;
 current_step=floor(extract(epoch FROM clock_timestamp())/30)::bigint;
 IF c IS NULL OR c<>p_cipher OR p_step NOT BETWEEN current_step-1 AND current_step+1 OR (last_step IS NOT NULL AND p_step<=last_step) THEN RETURN false; END IF;
 UPDATE tailo.boutique_identity SET mfa_confirmed=true,last_totp_step=p_step,attempt_count=0,attempt_start=NULL WHERE user_id=u;
 DELETE FROM tailo.boutique_sessions WHERE token_hash=p_token;
 INSERT INTO tailo.boutique_sessions VALUES(p_new,u,'authenticated',true,clock_timestamp()+interval '8 hours');
 INSERT INTO tailo.audit_events(actor_user_id,event_type,entity_type,entity_id) VALUES(u,'boutique.signed_in','platform_user',u);
 RETURN true;
END $$;
CREATE FUNCTION tailo.v103_logout(p_token text) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 DELETE FROM tailo.boutique_sessions WHERE token_hash=p_token;
$$;
-- Internal guard: every tenant operation independently verifies membership and status.
CREATE FUNCTION tailo.v103_require(p_token text,p_boutique uuid) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid; BEGIN
 SELECT s.user_id INTO u FROM tailo.boutique_sessions s JOIN tailo.platform_users p ON p.id=s.user_id
 JOIN tailo.boutique_memberships m ON m.user_id=s.user_id AND m.boutique_id=p_boutique
 JOIN tailo.boutiques b ON b.id=m.boutique_id
 WHERE s.token_hash=p_token AND s.expires_at>clock_timestamp() AND s.state='authenticated' AND p.status='active'
 AND b.status='active' AND m.status='active' AND (s.mfa_verified OR NOT tailo.v103_needs_mfa(s.user_id));
 IF u IS NULL THEN RAISE EXCEPTION 'tenant_access_required' USING ERRCODE='28000'; END IF; RETURN u;
END $$;
-- Invite operations are private functions. Pending invites do not provide credentials or unauthenticated access.
CREATE FUNCTION tailo.v103_invite(p_actor uuid,p_boutique uuid,p_email text,p_kind text,p_role uuid,p_branches uuid[]) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v_id uuid; BEGIN
 IF coalesce(length(p_email),0) NOT BETWEEN 3 AND 254 OR p_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' THEN RAISE EXCEPTION 'invalid_email' USING ERRCODE='22023'; END IF;
 IF p_kind='staff' AND (p_role IS NULL OR NOT EXISTS(SELECT 1 FROM tailo.boutique_roles WHERE boutique_id=p_boutique AND id=p_role)
 OR coalesce(cardinality(p_branches),0)=0 OR cardinality(p_branches)>100 OR EXISTS(SELECT 1 FROM unnest(p_branches) x WHERE x IS NULL OR NOT EXISTS(SELECT 1 FROM tailo.branches WHERE boutique_id=p_boutique AND id=x AND is_active))
 OR (SELECT count(DISTINCT x) FROM unnest(p_branches) x)<>cardinality(p_branches)) THEN RAISE EXCEPTION 'invalid_role_or_branch' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.boutique_access_invites(boutique_id,email,kind,role_id,branch_ids,created_by)
 VALUES(p_boutique,lower(p_email),p_kind,p_role,p_branches,p_actor)
 ON CONFLICT(boutique_id,email) DO UPDATE SET kind=excluded.kind,role_id=excluded.role_id,branch_ids=excluded.branch_ids,
  state='pending',user_id=NULL,created_at=clock_timestamp(),created_by=excluded.created_by
 WHERE tailo.boutique_access_invites.state='revoked'
 RETURNING id INTO v_id;
 IF v_id IS NULL THEN RAISE EXCEPTION 'existing_invitation' USING ERRCODE='23505'; END IF;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_boutique,p_actor,'membership.invited','membership',v_id);
 RETURN v_id;
END $$;
CREATE FUNCTION tailo.v103_revoke(p_actor uuid,p_boutique uuid,p_invite uuid,p_kind text) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid; BEGIN
 UPDATE tailo.boutique_access_invites SET state='revoked' WHERE id=p_invite AND boutique_id=p_boutique AND kind=p_kind AND state<>'revoked' RETURNING user_id INTO u;
 IF NOT FOUND THEN RETURN false; END IF;
 IF u IS NOT NULL THEN UPDATE tailo.boutique_memberships SET status='revoked' WHERE boutique_id=p_boutique AND user_id=u AND membership_type=p_kind; END IF;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_boutique,p_actor,'membership.revoked','membership',p_invite);
 RETURN true;
END $$;
CREATE FUNCTION tailo.v103_admin_access(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE actor uuid; v_limit integer; v_status text; BEGIN
 actor=tailo.v102_require_admin(p_token);
 SELECT status INTO v_status FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;
 IF v_status IS NULL THEN RAISE EXCEPTION 'unknown_boutique' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.boutique_entitlements(boutique_id) VALUES(p_boutique) ON CONFLICT DO NOTHING;
 IF p_action='invite' THEN
  IF v_status NOT IN ('pending','active') THEN RAISE EXCEPTION 'boutique_inactive' USING ERRCODE='22023'; END IF;
  RETURN jsonb_build_object('id',tailo.v103_invite(actor,p_boutique,p_data->>'email','owner',NULL,'{}'));
 ELSIF p_action='revoke' THEN RETURN jsonb_build_object('ok',tailo.v103_revoke(actor,p_boutique,(p_data->>'id')::uuid,'owner'));
 ELSIF p_action='limit' THEN
  v_limit=(p_data->>'branchLimit')::integer;
  IF v_limit IS NULL OR v_limit NOT BETWEEN 1 AND 100 OR v_limit<(SELECT count(*) FROM tailo.branches WHERE boutique_id=p_boutique AND is_active) THEN RAISE EXCEPTION 'invalid_branch_limit' USING ERRCODE='22023'; END IF;
  UPDATE tailo.boutique_entitlements SET branch_limit=v_limit WHERE boutique_id=p_boutique;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_boutique,actor,'entitlement.updated','boutique',p_boutique,jsonb_build_object('branchLimit',v_limit));
  RETURN jsonb_build_object('ok',true);
 ELSIF p_action='read' THEN RETURN jsonb_build_object('branchLimit',(SELECT branch_limit FROM tailo.boutique_entitlements WHERE boutique_id=p_boutique),
  'owners',(SELECT coalesce(jsonb_agg(q),'[]'::jsonb) FROM (SELECT id,email,state,created_at FROM tailo.boutique_access_invites WHERE boutique_id=p_boutique AND kind='owner' ORDER BY created_at DESC) q));
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
CREATE FUNCTION tailo.v103_workspace(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE actor uuid; owner_access boolean; v_id uuid; v_code text; v_default boolean; v_active boolean; v_permissions text[]; v_branches uuid[]; v_limit integer; v_role uuid; v_name text;
BEGIN
 actor=tailo.v103_require(p_token,p_boutique);
 -- Consistent order for concurrent writes and entitlement checks.
 PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;
 actor=tailo.v103_require(p_token,p_boutique);
 SELECT membership_type='owner' INTO owner_access FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=actor;
 INSERT INTO tailo.boutique_entitlements(boutique_id) VALUES(p_boutique) ON CONFLICT DO NOTHING;
 SELECT branch_limit INTO v_limit FROM tailo.boutique_entitlements WHERE boutique_id=p_boutique;
 IF p_action='read' THEN
  RETURN jsonb_build_object('boutique',(SELECT jsonb_build_object('id',b.id,'name',b.name,'slug',b.slug,'branchLimit',e.branch_limit,'staffMfa',e.staff_mfa_required,
   'email',e.contact_email,'phone',e.contact_phone,'address',e.address) FROM tailo.boutiques b JOIN tailo.boutique_entitlements e ON e.boutique_id=b.id WHERE b.id=p_boutique),
   'owner',owner_access,
   'permissions',(SELECT coalesce(jsonb_agg(code ORDER BY code),'[]'::jsonb) FROM tailo.permissions p WHERE owner_access OR EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=p_boutique AND mr.user_id=actor AND rp.permission_code=p.code)),
   'branches',(SELECT coalesce(jsonb_agg(q),'[]'::jsonb) FROM (SELECT id,code,name,is_default,is_active FROM tailo.branches br WHERE br.boutique_id=p_boutique AND (owner_access OR (br.is_active AND EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=p_boutique AND mr.user_id=actor AND rp.permission_code='branches.view') AND EXISTS(SELECT 1 FROM tailo.membership_branches mb WHERE mb.boutique_id=p_boutique AND mb.user_id=actor AND mb.branch_id=br.id))) ORDER BY is_default DESC,name) q),
   'roles',CASE WHEN owner_access THEN (SELECT coalesce(jsonb_agg(q),'[]'::jsonb) FROM (SELECT r.id,r.code,r.name,(SELECT coalesce(jsonb_agg(permission_code),'[]'::jsonb) FROM tailo.role_permissions p WHERE p.boutique_id=p_boutique AND p.role_id=r.id) permissions FROM tailo.boutique_roles r WHERE r.boutique_id=p_boutique ORDER BY r.name) q) ELSE '[]'::jsonb END,
   'staff',CASE WHEN owner_access THEN (SELECT coalesce(jsonb_agg(q),'[]'::jsonb) FROM (SELECT i.id,i.email,i.state,i.role_id,i.branch_ids,i.created_at FROM tailo.boutique_access_invites i WHERE i.boutique_id=p_boutique AND i.kind='staff' ORDER BY i.created_at DESC) q) ELSE '[]'::jsonb END,
   'catalog',CASE WHEN owner_access THEN (SELECT coalesce(jsonb_agg(p ORDER BY p.code),'[]'::jsonb) FROM tailo.permissions p) ELSE '[]'::jsonb END);
 END IF;
 IF NOT owner_access THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
 IF p_action='branch' THEN
  v_id=(p_data->>'id')::uuid; v_code=upper(btrim(p_data->>'code')); v_name=btrim(p_data->>'name'); v_active=(p_data->>'active')::boolean;
  IF coalesce(length(v_code),0) NOT BETWEEN 1 AND 40 OR v_code !~ '^[A-Z0-9_-]+$' OR coalesce(length(v_name),0) NOT BETWEEN 1 AND 200 OR v_active IS NULL THEN RAISE EXCEPTION 'invalid_branch' USING ERRCODE='22023'; END IF;
  IF v_id IS NOT NULL THEN
    SELECT is_default INTO v_default FROM tailo.branches WHERE boutique_id=p_boutique AND id=v_id FOR UPDATE;
    IF NOT FOUND OR (v_default AND NOT v_active) THEN RAISE EXCEPTION 'invalid_branch' USING ERRCODE='22023'; END IF;
  END IF;
  IF v_active AND (SELECT count(*) FROM tailo.branches WHERE boutique_id=p_boutique AND is_active AND id IS DISTINCT FROM v_id)>=v_limit THEN RAISE EXCEPTION 'branch_limit_reached' USING ERRCODE='22023'; END IF;
  IF v_id IS NULL THEN INSERT INTO tailo.branches(boutique_id,code,name,is_active) VALUES(p_boutique,v_code,v_name,v_active) RETURNING id INTO v_id;
  ELSE UPDATE tailo.branches SET code=v_code,name=v_name,is_active=v_active WHERE boutique_id=p_boutique AND id=v_id; END IF;
 ELSIF p_action='role' THEN
  v_id=(p_data->>'id')::uuid; v_code=lower(btrim(p_data->>'code')); v_name=btrim(p_data->>'name');
  SELECT coalesce(array_agg(distinct x),'{}') INTO v_permissions FROM jsonb_array_elements_text(p_data->'permissions') x;
  IF coalesce(length(v_code),0) NOT BETWEEN 1 AND 40 OR v_code !~ '^[a-z0-9_-]+$' OR coalesce(length(v_name),0) NOT BETWEEN 1 AND 200 OR EXISTS(SELECT 1 FROM unnest(v_permissions) x WHERE NOT EXISTS(SELECT 1 FROM tailo.permissions WHERE code=x)) THEN RAISE EXCEPTION 'invalid_role' USING ERRCODE='22023'; END IF;
  IF v_id IS NULL THEN INSERT INTO tailo.boutique_roles(boutique_id,code,name) VALUES(p_boutique,v_code,v_name) RETURNING id INTO v_id;
  ELSE UPDATE tailo.boutique_roles SET code=v_code,name=v_name WHERE boutique_id=p_boutique AND id=v_id; IF NOT FOUND THEN RAISE EXCEPTION 'invalid_role' USING ERRCODE='22023'; END IF; END IF;
  DELETE FROM tailo.role_permissions WHERE boutique_id=p_boutique AND role_id=v_id;
  INSERT INTO tailo.role_permissions SELECT p_boutique,v_id,x FROM unnest(v_permissions) x;
 ELSIF p_action='invite' THEN
  v_role=(p_data->>'roleId')::uuid; SELECT coalesce(array_agg(x::uuid),'{}') INTO v_branches FROM jsonb_array_elements_text(p_data->'branchIds') x;
  RETURN jsonb_build_object('id',tailo.v103_invite(actor,p_boutique,p_data->>'email','staff',v_role,v_branches));
 ELSIF p_action='revoke' THEN RETURN jsonb_build_object('ok',tailo.v103_revoke(actor,p_boutique,(p_data->>'id')::uuid,'staff'));
 ELSIF p_action='settings' THEN
  IF coalesce(length(p_data->>'name'),0) NOT BETWEEN 1 AND 200 OR coalesce(length(p_data->>'email'),0)>254 OR coalesce(length(p_data->>'phone'),0)>40 OR coalesce(length(p_data->>'address'),0)>1000 OR jsonb_typeof(p_data->'staffMfa') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_settings' USING ERRCODE='22023'; END IF;
  UPDATE tailo.boutiques SET name=btrim(p_data->>'name'),updated_at=clock_timestamp() WHERE id=p_boutique;
  UPDATE tailo.boutique_entitlements SET staff_mfa_required=(p_data->>'staffMfa')::boolean,contact_email=coalesce(p_data->>'email',''),contact_phone=coalesce(p_data->>'phone',''),address=coalesce(p_data->>'address','') WHERE boutique_id=p_boutique;
  v_id=p_boutique;
 ELSE RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_boutique,actor,'boutique.'||p_action||'_saved',p_action,v_id);
 RETURN jsonb_build_object('id',v_id);
END $$;
-- No direct table reads or internal function execution from runtime roles.
DO $$ DECLARE f record; BEGIN
 FOR f IN SELECT p.oid::regprocedure AS signature FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='tailo' AND p.proname LIKE 'v103_%' LOOP
 EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC',f.signature);
 END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION tailo.v103_admin_access(text,uuid,text,jsonb) TO tailo_admin_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('003_boutique_access');
COMMIT;
