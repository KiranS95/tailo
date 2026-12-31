-- V111: boutique operations. Additive; use the migration owner.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='014_learning_completion') THEN RAISE EXCEPTION 'Migration 014 required'; END IF; END $$;
ALTER TABLE tailo.subscription_plans DROP CONSTRAINT subscription_plans_features_check;
ALTER TABLE tailo.subscription_plans ADD CONSTRAINT subscription_plans_features_check CHECK(features <@ ARRAY['customers','stitching','training','shop','finance','branding']::text[]);
CREATE TABLE tailo.storefront_branding(
 boutique_id uuid PRIMARY KEY REFERENCES tailo.boutiques(id),
 display_name text NOT NULL DEFAULT '' CHECK(length(display_name)<=150),
 theme text NOT NULL DEFAULT 'teal' CHECK(theme IN ('teal','navy','plum','rose')),
 logo text NOT NULL DEFAULT '' CHECK(length(logo)<=40000),
 cover text NOT NULL DEFAULT '' CHECK(length(cover)<=40000),
 revision int NOT NULL DEFAULT 1 CHECK(revision>0)
);
CREATE TABLE tailo.service_master_versions(
 code text NOT NULL CHECK(code~'^[a-z0-9_-]{1,40}$'),version int NOT NULL CHECK(version>0),
 name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 150),
 category text NOT NULL CHECK(length(btrim(category)) BETWEEN 1 AND 100),
 points int NOT NULL CHECK(points BETWEEN 1 AND 1000),active boolean NOT NULL,
 created_at timestamptz NOT NULL DEFAULT now(),created_by uuid REFERENCES tailo.platform_users(id),PRIMARY KEY(code,version)
);
INSERT INTO tailo.service_master_versions(code,version,name,category,points,active) VALUES
 ('blouse',1,'Blouse stitching','blouse',1,true),('kurta',1,'Kurta stitching','kurta',2,true),('salwar',1,'Salwar suit stitching','salwar',2,true),('alteration',1,'Garment alteration','alteration',1,true);
CREATE TABLE tailo.service_master_copies(
 boutique_id uuid NOT NULL,code text NOT NULL,version int NOT NULL,service_id uuid NOT NULL,
 PRIMARY KEY(boutique_id,code),FOREIGN KEY(code,version) REFERENCES tailo.service_master_versions(code,version),
 FOREIGN KEY(boutique_id,service_id) REFERENCES tailo.stitching_services(boutique_id,id)
);
CREATE TABLE tailo.operations_import_jobs(
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id),id uuid NOT NULL,branch_id uuid NOT NULL,kind text NOT NULL CHECK(kind IN ('customer','student')),
 fingerprint text NOT NULL,created_by uuid NOT NULL REFERENCES tailo.platform_users(id),created_at timestamptz NOT NULL DEFAULT now(),results jsonb NOT NULL,
 PRIMARY KEY(boutique_id,id),FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id)
);
CREATE TABLE tailo.support_tickets(
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id),id uuid NOT NULL DEFAULT gen_random_uuid(),requester uuid NOT NULL REFERENCES tailo.platform_users(id),
 category text NOT NULL CHECK(category IN ('technical','billing','training','other')),
 priority text NOT NULL CHECK(priority IN ('normal','high')),title text NOT NULL CHECK(length(btrim(title)) BETWEEN 1 AND 150),
 state text NOT NULL DEFAULT 'open' CHECK(state IN ('open','in_progress','resolved','closed')),
 created_at timestamptz NOT NULL DEFAULT now(),updated_at timestamptz NOT NULL DEFAULT now(),PRIMARY KEY(boutique_id,id)
);
CREATE TABLE tailo.support_messages(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),boutique_id uuid NOT NULL,ticket_id uuid NOT NULL,actor uuid NOT NULL REFERENCES tailo.platform_users(id),
 author_type text NOT NULL CHECK(author_type IN ('boutique','platform')),body text NOT NULL CHECK(length(btrim(body)) BETWEEN 1 AND 4000),
 state_after text CHECK(state_after IN ('open','in_progress','resolved','closed')),created_at timestamptz NOT NULL DEFAULT now(),
 FOREIGN KEY(boutique_id,ticket_id) REFERENCES tailo.support_tickets(boutique_id,id)
);
CREATE INDEX support_messages_ticket ON tailo.support_messages(boutique_id,ticket_id,created_at);
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['storefront_branding','service_master_versions','service_master_copies','operations_import_jobs','support_tickets','support_messages'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime',t);
END LOOP; END $$;
CREATE FUNCTION tailo.v115_brand_entitled(p_b uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT s->>'state'='unassigned' OR s->'features'?'branding' FROM (SELECT tailo.v112_state(p_b) s) v
$$;
CREATE FUNCTION tailo.v115_brand_public(p_slug text) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT jsonb_build_object('display_name',g.display_name,'theme',g.theme,'logo',g.logo,'cover',g.cover)
 FROM tailo.storefront_branding g JOIN tailo.boutiques b ON b.id=g.boutique_id JOIN tailo.storefront_settings s ON s.boutique_id=b.id
 WHERE b.slug=p_slug AND b.status='active' AND s.published AND tailo.v115_brand_entitled(b.id)
$$;
CREATE FUNCTION tailo.v115_masters() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.name),'[]'::jsonb) FROM
 (SELECT DISTINCT ON(code) code,version,name,category,points,active FROM tailo.service_master_versions ORDER BY code,version DESC) x
$$;
-- A preview is stateless; commit repeats every validation under the same tenant lock.
CREATE FUNCTION tailo.v115_import_check(p_b uuid,p_kind text,p_rows jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb; i int:=0; n text; p text; e text; ad text; errors text[]; results jsonb:='[]'; bad int:=0; seen jsonb:='[]';
BEGIN
 IF p_kind NOT IN ('customer','student') OR p_kind IS NULL OR jsonb_typeof(p_rows) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'invalid_import' USING ERRCODE='22023'; END IF;
 IF jsonb_array_length(p_rows) NOT BETWEEN 1 AND 30 THEN RAISE EXCEPTION 'invalid_import' USING ERRCODE='22023'; END IF;
 FOR r IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
  i=i+1; errors=ARRAY[]::text[]; n=btrim(coalesce(r->>'name',''));p=btrim(coalesce(r->>'phone',''));e=lower(btrim(coalesce(r->>'email','')));ad=btrim(coalesce(r->>'address',''));
  IF jsonb_typeof(r) IS DISTINCT FROM 'object' OR length(n) NOT BETWEEN 1 AND 200 THEN errors=array_append(errors,'Name required (1–200 characters)'); END IF;
  IF p<>'' AND p!~'^\+[1-9][0-9]{7,14}$' THEN errors=array_append(errors,'Use country code, e.g. +91'); END IF;
  IF length(e)>254 OR (e<>'' AND e!~'^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$') THEN errors=array_append(errors,'Invalid email'); END IF;
  IF length(ad)>1000 OR (p_kind='student' AND ad<>'') THEN errors=array_append(errors,'Invalid address'); END IF;
  IF r->'consent' IS DISTINCT FROM 'true'::jsonb THEN errors=array_append(errors,'Recorded consent required'); END IF;
  IF EXISTS(SELECT 1 FROM jsonb_array_elements(seen) x WHERE (p<>'' AND x->>'phone'=p) OR (e<>'' AND x->>'email'=e) OR (lower(n)=lower(x->>'name') AND p='' AND e='')) THEN errors=array_append(errors,'Possible duplicate within file'); END IF;
  seen=seen||jsonb_build_array(jsonb_build_object('phone',p,'email',e,'name',n));
  IF p_kind='customer' AND EXISTS(SELECT 1 FROM tailo.customer_details d WHERE d.boutique_id=p_b AND ((p<>'' AND d.phone=p) OR (e<>'' AND lower(d.email)=e) OR (lower(d.name)=lower(n) AND p='' AND e=''))) THEN errors=array_append(errors,'Possible existing customer; review manually'); END IF;
  IF p_kind='student' AND EXISTS(SELECT 1 FROM tailo.training_students s LEFT JOIN tailo.customer_details d ON d.boutique_id=s.boutique_id AND d.customer_id=s.customer_id WHERE s.boutique_id=p_b AND ((p<>'' AND coalesce(d.phone,s.phone)=p) OR (e<>'' AND lower(coalesce(d.email,s.email))=e) OR (lower(coalesce(d.name,s.name))=lower(n) AND p='' AND e=''))) THEN errors=array_append(errors,'Possible existing student; review manually'); END IF;
  IF cardinality(errors)>0 THEN bad=bad+1; END IF;
  results=results||jsonb_build_array(jsonb_build_object('row',i+1,'name',n,'errors',to_jsonb(errors)));
 END LOOP;
 RETURN jsonb_build_object('valid',bad=0,'invalid',bad,'rows',results);
END $$;
-- Only explicitly authorized participants may view a ticket or append a message.
CREATE FUNCTION tailo.v115_ticket_detail(p_b uuid,p_id uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT jsonb_build_object('ticket',to_jsonb(t)-'requester','messages',(SELECT coalesce(jsonb_agg(z ORDER BY z.created_at,z.id),'[]') FROM (SELECT id,author_type,body,state_after,created_at FROM tailo.support_messages WHERE boutique_id=p_b AND ticket_id=p_id ORDER BY created_at DESC,id DESC LIMIT 200) z))
 FROM tailo.support_tickets t WHERE t.boutique_id=p_b AND t.id=p_id
$$;
CREATE FUNCTION tailo.v115_ticket_update(p_b uuid,p_id uuid,a uuid,p_admin boolean,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE t tailo.support_tickets%ROWTYPE; v text; msg text;
BEGIN
 SELECT * INTO t FROM tailo.support_tickets WHERE boutique_id=p_b AND id=p_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'ticket_access_required' USING ERRCODE='42501'; END IF;
 IF p_action='ticket_detail' THEN RETURN tailo.v115_ticket_detail(p_b,p_id); END IF;
 msg=btrim(coalesce(p_data->>'message','')); v=coalesce(p_data->>'state',t.state);
 IF length(msg) NOT BETWEEN 1 AND 4000 OR v NOT IN ('open','in_progress','resolved','closed') THEN RAISE EXCEPTION 'invalid_ticket' USING ERRCODE='22023'; END IF;
 IF p_data->>'expectedState' IS DISTINCT FROM t.state THEN RAISE EXCEPTION 'ticket_changed' USING ERRCODE='22023'; END IF;
 IF (NOT p_admin AND v<>t.state AND NOT ((t.state='resolved' AND v IN ('open','closed')) OR (t.state='closed' AND v='open'))) OR (t.state='closed' AND v='closed') THEN RAISE EXCEPTION 'invalid_ticket_transition' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.support_messages(boutique_id,ticket_id,actor,author_type,body,state_after) VALUES(p_b,p_id,a,CASE WHEN p_admin THEN 'platform' ELSE 'boutique' END,msg,CASE WHEN v<>t.state THEN v END);
 UPDATE tailo.support_tickets SET state=v,updated_at=clock_timestamp() WHERE boutique_id=p_b AND id=p_id;
 RETURN tailo.v115_ticket_detail(p_b,p_id);
END $$;
CREATE FUNCTION tailo.v115_manage(p_token text,p_b uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; own boolean; br uuid; k text; idv uuid; rowv jsonb; result jsonb; results jsonb:='[]'; job tailo.operations_import_jobs%ROWTYPE; fp text; g tailo.storefront_branding%ROWTYPE; asset text; img text; master tailo.service_master_versions%ROWTYPE; copied uuid; n int:=0; existing uuid;
BEGIN
 a=tailo.v103_require(p_token,p_b);
 PERFORM 1 FROM tailo.boutiques WHERE id=p_b FOR UPDATE;
 a=tailo.v103_require(p_token,p_b);
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_b AND user_id=a AND status='active';
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023'; END IF;
 IF p_action='tickets' THEN RETURN (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.updated_at DESC),'[]') FROM (SELECT id,title,category,priority,state,created_at,updated_at FROM tailo.support_tickets WHERE boutique_id=p_b AND (own OR requester=a) ORDER BY updated_at DESC LIMIT 100) x); END IF;
 IF p_action='ticket_new' THEN
  INSERT INTO tailo.support_tickets(boutique_id,requester,title,category,priority) VALUES(p_b,a,btrim(p_data->>'title'),p_data->>'category',p_data->>'priority') RETURNING id INTO idv;
  INSERT INTO tailo.support_messages(boutique_id,ticket_id,actor,author_type,body) VALUES(p_b,idv,a,'boutique',btrim(p_data->>'message'));
  RETURN tailo.v115_ticket_detail(p_b,idv);
 END IF;
 IF p_action IN ('ticket_detail','ticket_reply') THEN
  idv=(p_data->>'id')::uuid;
  IF NOT EXISTS(SELECT 1 FROM tailo.support_tickets WHERE boutique_id=p_b AND id=idv AND (own OR requester=a)) THEN RAISE EXCEPTION 'ticket_access_required' USING ERRCODE='42501'; END IF;
  RETURN tailo.v115_ticket_update(p_b,idv,a,false,p_action,p_data);
 END IF;
 IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
 IF p_action='branding' THEN
  RETURN jsonb_build_object('slug',(SELECT slug FROM tailo.boutiques WHERE id=p_b),'published',coalesce((SELECT published FROM tailo.storefront_settings WHERE boutique_id=p_b),false),'customizable',tailo.v115_brand_entitled(p_b) AND tailo.v112_state(p_b)->>'state'<>'expired','brand',coalesce((SELECT to_jsonb(x)-'boutique_id' FROM tailo.storefront_branding x WHERE boutique_id=p_b),'{"display_name":"","theme":"teal","logo":"","cover":"","revision":0}'));
 END IF;
 IF p_action IN ('branding_save','branding_asset') THEN
  IF NOT tailo.v115_brand_entitled(p_b) OR tailo.v112_state(p_b)->>'state'='expired' THEN RAISE EXCEPTION 'subscription_feature_unavailable' USING ERRCODE='42501'; END IF;
  SELECT * INTO g FROM tailo.storefront_branding WHERE boutique_id=p_b;
  IF coalesce(g.revision,0) IS DISTINCT FROM (p_data->>'revision')::int THEN RAISE EXCEPTION 'branding_changed' USING ERRCODE='22023'; END IF;
  INSERT INTO tailo.storefront_branding(boutique_id) VALUES(p_b) ON CONFLICT DO NOTHING;
  IF p_action='branding_save' THEN
   UPDATE tailo.storefront_branding SET display_name=btrim(coalesce(p_data->>'displayName','')),theme=p_data->>'theme',revision=coalesce(g.revision,0)+1 WHERE boutique_id=p_b;
  ELSE
   asset=p_data->>'asset';img=p_data->>'image';
   IF asset NOT IN ('logo','cover') OR asset IS NULL OR img IS NULL OR length(img)>40000 OR (img<>'' AND (img!~'^[A-Za-z0-9+/]+={0,2}$' OR left(img,4)<>'/9j/' OR length(img)%4<>0)) THEN RAISE EXCEPTION 'invalid_image' USING ERRCODE='22023'; END IF;
   IF img<>'' THEN PERFORM decode(img,'base64'); END IF;
   UPDATE tailo.storefront_branding SET logo=CASE WHEN asset='logo' THEN img ELSE logo END,cover=CASE WHEN asset='cover' THEN img ELSE cover END,revision=coalesce(g.revision,0)+1 WHERE boutique_id=p_b;
  END IF;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_b,a,'storefront.branding_updated','boutique',p_b);
  RETURN jsonb_build_object('ok',true);
 END IF;
 IF p_action='masters' THEN RETURN jsonb_build_object('masters',tailo.v115_masters(),'copies',(SELECT coalesce(jsonb_agg(to_jsonb(x)),'[]') FROM (SELECT code,version,service_id FROM tailo.service_master_copies WHERE boutique_id=p_b) x)); END IF;
 IF p_action='master_copy' THEN
  SELECT * INTO master FROM tailo.service_master_versions WHERE code=p_data->>'code' ORDER BY version DESC LIMIT 1;
  IF NOT FOUND OR NOT master.active OR master.version IS DISTINCT FROM (p_data->>'version')::int THEN RAISE EXCEPTION 'master_changed' USING ERRCODE='22023'; END IF;
  SELECT service_id INTO copied FROM tailo.service_master_copies WHERE boutique_id=p_b AND code=master.code;
  IF FOUND THEN RETURN jsonb_build_object('id',copied,'alreadyCopied',true); END IF;
  PERFORM tailo.v112_guard(p_token,p_b,'stitching');
  IF EXISTS(SELECT 1 FROM tailo.stitching_services WHERE boutique_id=p_b AND lower(name)=lower(master.name)) THEN RAISE EXCEPTION 'service_exists' USING ERRCODE='22023'; END IF;
  result=tailo.v105_orders(p_token,p_b,'service_save',jsonb_build_object('name',master.name,'category',master.category,'priceMode',p_data->>'priceMode','price',p_data->'price','points',master.points,'active',true));
  copied=(result->>'id')::uuid;
  INSERT INTO tailo.service_master_copies VALUES(p_b,master.code,master.version,copied);
  RETURN result;
 END IF;
 IF p_action='import_history' THEN
  RETURN (SELECT coalesce(jsonb_agg(to_jsonb(z) ORDER BY z.created_at DESC),'[]') FROM (SELECT j.id,j.kind,br.name branch,j.created_at,jsonb_array_length(j.results) count FROM tailo.operations_import_jobs j JOIN tailo.branches br ON br.boutique_id=j.boutique_id AND br.id=j.branch_id WHERE j.boutique_id=p_b ORDER BY j.created_at DESC LIMIT 50) z);
 END IF;
 IF p_action IN ('import_preview','import_commit') THEN
  br=(p_data->>'branchId')::uuid;k=p_data->>'kind';
  IF NOT tailo.v104_branch_allowed(a,p_b,br,true) OR br IS NULL THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
  IF k IS NULL OR k NOT IN ('customer','student') THEN RAISE EXCEPTION 'invalid_import' USING ERRCODE='22023'; END IF;
  fp=encode(sha256(convert_to(jsonb_build_object('branch',br,'kind',k,'rows',p_data->'rows')::text,'UTF8')),'hex');
  IF p_action='import_commit' THEN
   idv=(p_data->>'jobId')::uuid;
   IF idv IS NULL OR p_data->>'fingerprint' IS DISTINCT FROM fp THEN RAISE EXCEPTION 'preview_required' USING ERRCODE='22023'; END IF;
   SELECT * INTO job FROM tailo.operations_import_jobs WHERE boutique_id=p_b AND id=idv;
   IF FOUND THEN
    IF job.fingerprint<>fp THEN RAISE EXCEPTION 'import_conflict' USING ERRCODE='22023'; END IF;
    RETURN jsonb_build_object('results',job.results,'replayed',true);
   END IF;
  END IF;
  PERFORM tailo.v112_guard(p_token,p_b,CASE WHEN k='customer' THEN 'customers' ELSE 'training' END);
  result=tailo.v115_import_check(p_b,k,p_data->'rows');
  IF p_action='import_preview' THEN RETURN result||jsonb_build_object('fingerprint',fp); END IF;
  IF result->'valid' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'import_invalid' USING ERRCODE='22023'; END IF;
  FOR rowv IN SELECT value FROM jsonb_array_elements(p_data->'rows') LOOP
   n=n+1;
   rowv=jsonb_build_object('branchId',br,'name',btrim(rowv->>'name'),'phone',btrim(coalesce(rowv->>'phone','')),'email',lower(btrim(coalesce(rowv->>'email',''))),'address',btrim(coalesce(rowv->>'address','')),'consent',true);
   IF k='customer' THEN result=tailo.v104_customers(p_token,p_b,'customer_save',rowv);
   ELSE result=tailo.v106_training(p_token,p_b,'student_save',rowv||jsonb_build_object('studentId',gen_random_uuid())); END IF;
   results=results||jsonb_build_array(jsonb_build_object('row',n+1,'id',result->>'id'));
  END LOOP;
  INSERT INTO tailo.operations_import_jobs(boutique_id,id,branch_id,kind,fingerprint,created_by,results) VALUES(p_b,idv,br,k,fp,a,results);
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_b,a,'import.committed','import_job',idv,jsonb_build_object('count',n,'kind',k));
  RETURN jsonb_build_object('results',results,'replayed',false);
 END IF;
 RAISE EXCEPTION 'unknown_action' USING ERRCODE='22023';
END $$;
CREATE FUNCTION tailo.v115_admin(p_token text,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; c text; v int; p_b uuid; idv uuid;
BEGIN
 a=tailo.v102_require_admin(p_token);
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023'; END IF;
 IF p_action='masters' THEN RETURN tailo.v115_masters(); END IF;
 IF p_action='master_save' THEN
  c=lower(btrim(p_data->>'code'));
  IF c IS NULL OR c!~'^[a-z0-9_-]{1,40}$' OR jsonb_typeof(p_data->'active') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_master' USING ERRCODE='22023'; END IF;
  PERFORM pg_advisory_xact_lock(hashtext('v115_master:'||c));
  SELECT coalesce(max(version),0) INTO v FROM tailo.service_master_versions WHERE code=c;
  IF v IS DISTINCT FROM (p_data->>'version')::int THEN RAISE EXCEPTION 'master_changed' USING ERRCODE='22023'; END IF;
  INSERT INTO tailo.service_master_versions(code,version,name,category,points,active,created_by) VALUES(c,v+1,btrim(p_data->>'name'),lower(btrim(p_data->>'category')),(p_data->>'points')::int,(p_data->>'active')::boolean,a);
  RETURN jsonb_build_object('version',v+1);
 END IF;
 IF p_action='tickets' THEN RETURN (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.updated_at DESC),'[]') FROM (SELECT t.boutique_id,t.id,b.name boutique,t.title,t.category,t.priority,t.state,t.created_at,t.updated_at FROM tailo.support_tickets t JOIN tailo.boutiques b ON b.id=t.boutique_id ORDER BY t.updated_at DESC LIMIT 200) x); END IF;
 IF p_action IN ('ticket_detail','ticket_reply') THEN p_b=(p_data->>'tenant')::uuid;idv=(p_data->>'id')::uuid; RETURN tailo.v115_ticket_update(p_b,idv,a,true,p_action,p_data); END IF;
 RAISE EXCEPTION 'unknown_action' USING ERRCODE='22023';
END $$;
REVOKE ALL ON FUNCTION tailo.v115_brand_entitled(uuid),tailo.v115_brand_public(text),tailo.v115_masters(),tailo.v115_import_check(uuid,text,jsonb),tailo.v115_ticket_detail(uuid,uuid),tailo.v115_ticket_update(uuid,uuid,uuid,boolean,text,jsonb),tailo.v115_manage(text,uuid,text,jsonb),tailo.v115_admin(text,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v115_brand_public(text),tailo.v115_manage(text,uuid,text,jsonb) TO tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v115_admin(text,text,jsonb) TO tailo_admin_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('015_boutique_operations');
COMMIT;
