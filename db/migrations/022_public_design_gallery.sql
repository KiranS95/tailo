BEGIN;
-- Photos and design configurations remain private until the owner publishes a specific saved version.
CREATE TABLE tailo.stitching_gallery_publications(
 boutique_id uuid NOT NULL,service_id uuid NOT NULL,version integer NOT NULL,
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),published_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(boutique_id,service_id),
 FOREIGN KEY(boutique_id,service_id,version) REFERENCES tailo.stitching_design_versions(boutique_id,service_id,version)
);
ALTER TABLE tailo.stitching_gallery_publications ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON tailo.stitching_gallery_publications FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v122_published_version(b uuid,s uuid) RETURNS integer LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT p.version FROM tailo.stitching_gallery_publications p
 JOIN tailo.stitching_services svc ON svc.boutique_id=p.boutique_id AND svc.id=p.service_id AND svc.active AND svc.price_mode<>'quote'
 JOIN tailo.stitching_design_versions d ON d.boutique_id=p.boutique_id AND d.service_id=p.service_id AND d.version=p.version AND d.enabled
 WHERE p.boutique_id=b AND p.service_id=s AND p.version=(SELECT max(v.version) FROM tailo.stitching_design_versions v WHERE v.boutique_id=b AND v.service_id=s)
$$;
-- Only explicitly published current versions are served. No arbitrary image ID or historical version endpoint.
CREATE FUNCTION tailo.v122_gallery(sl text,sid uuid,ver integer,opt uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE b uuid;v jsonb;cfg jsonb;version_v integer;s tailo.stitching_services%ROWTYPE;image_id uuid;result jsonb;
BEGIN
 SELECT bt.id INTO b FROM tailo.boutiques bt JOIN tailo.storefront_settings st ON st.boutique_id=bt.id AND st.published AND st.stitching WHERE bt.slug=sl AND bt.status='active';
 IF b IS NULL THEN RETURN NULL;END IF;
 v=tailo.v112_state(b);
 IF v->>'state'='expired' OR NOT(v->'features'?'stitching') THEN RETURN NULL;END IF;
 version_v=tailo.v122_published_version(b,sid);IF version_v IS NULL THEN RETURN NULL;END IF;
 SELECT * INTO s FROM tailo.stitching_services WHERE boutique_id=b AND id=sid AND active;
 cfg=tailo.v116_design(b,sid);
 IF opt IS NOT NULL THEN
  IF ver IS DISTINCT FROM version_v THEN RETURN NULL;END IF;
  SELECT (o.value->>'imageId')::uuid INTO image_id FROM jsonb_array_elements(cfg->'parts') p CROSS JOIN LATERAL jsonb_array_elements(p.value->'options') o WHERE o.value->>'id'=opt::text;
  SELECT jsonb_build_object('image',jpeg) INTO result FROM tailo.stitching_design_images WHERE boutique_id=b AND id=image_id;
  RETURN result;
 END IF;
 IF ver IS NOT NULL THEN RETURN NULL;END IF;
 RETURN jsonb_build_object('serviceId',sid,'name',s.name,'version',version_v,'base',s.price,
 'parts',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',p.value->>'id','name',p.value->>'name','required',p.value->'required','options',
  (SELECT jsonb_agg(jsonb_build_object('id',o.value->>'id','name',o.value->>'name','price',(o.value->>'price')::int,'hasImage',nullif(o.value->>'imageId','') IS NOT NULL) ORDER BY o.n)
   FROM jsonb_array_elements(p.value->'options') WITH ORDINALITY o(value,n))) ORDER BY p.n),'[]'::jsonb)
  FROM jsonb_array_elements(cfg->'parts') WITH ORDINALITY p(value,n)));
END $$;
-- Extend the existing authenticated orders entry point (including V117 amendments).
ALTER FUNCTION tailo.v105_orders(text,uuid,text,jsonb) RENAME TO v105_orders_pre122;
REVOKE ALL ON FUNCTION tailo.v105_orders_pre122(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v105_orders(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;sid uuid;cfg jsonb;version_v integer;published boolean;s tailo.stitching_services%ROWTYPE;
BEGIN
 IF p_action='design_publish' THEN
  a=tailo.v103_require(p_token,p_boutique);PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;a=tailo.v103_require(p_token,p_boutique);
  IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a AND membership_type='owner' AND status='active') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
  IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' OR jsonb_typeof(p_data->'published') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_publication' USING ERRCODE='22023';END IF;
  sid=(p_data->>'serviceId')::uuid;published=(p_data->>'published')::boolean;version_v=(p_data->>'version')::int;
  SELECT * INTO s FROM tailo.stitching_services WHERE boutique_id=p_boutique AND id=sid;
  IF NOT FOUND THEN RAISE EXCEPTION 'service_access_required' USING ERRCODE='42501';END IF;
  cfg=tailo.v116_design(p_boutique,sid);
  IF version_v IS DISTINCT FROM (cfg->>'version')::int THEN RAISE EXCEPTION 'design_changed' USING ERRCODE='22023';END IF;
  IF published THEN
   PERFORM tailo.v112_guard(p_token,p_boutique,'stitching');
   IF NOT s.active OR s.price_mode='quote' OR NOT(cfg->>'enabled')::boolean OR p_data->'publicConsent' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'invalid_publication' USING ERRCODE='22023';END IF;
   INSERT INTO tailo.stitching_gallery_publications(boutique_id,service_id,version,actor) VALUES(p_boutique,sid,version_v,a)
   ON CONFLICT(boutique_id,service_id) DO UPDATE SET version=excluded.version,actor=excluded.actor,published_at=clock_timestamp();
  ELSE
   DELETE FROM tailo.stitching_gallery_publications WHERE boutique_id=p_boutique AND service_id=sid;
  END IF;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_boutique,a,'stitching.gallery_publication','stitching_service',sid,jsonb_build_object('version',version_v,'published',published));
  RETURN cfg||jsonb_build_object('publishedVersion',tailo.v122_published_version(p_boutique,sid));
 END IF;
 cfg=tailo.v105_orders_pre122(p_token,p_boutique,p_action,p_data);
 -- Editing the design or deactivating the service withdraws the old public consent.
 IF p_action='design_save' OR (p_action='service_save' AND p_data->'active'='false'::jsonb) THEN
  sid=CASE WHEN p_action='design_save' THEN (p_data->>'serviceId')::uuid ELSE (cfg->>'id')::uuid END;
  DELETE FROM tailo.stitching_gallery_publications WHERE boutique_id=p_boutique AND service_id=sid;
  IF FOUND THEN
   a=tailo.v103_require(p_token,p_boutique);
   INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_boutique,a,'stitching.gallery_withdrawn','stitching_service',sid,jsonb_build_object('reason',p_action));
  END IF;
 END IF;
 IF p_action IN ('design_get','design_save') THEN
  sid=(p_data->>'serviceId')::uuid;
  cfg=cfg||jsonb_build_object('publishedVersion',tailo.v122_published_version(p_boutique,sid));
 END IF;
 RETURN cfg;
END $$;
REVOKE ALL ON FUNCTION tailo.v122_published_version(uuid,uuid),tailo.v122_gallery(text,uuid,integer,uuid),tailo.v105_orders(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v122_gallery(text,uuid,integer,uuid),tailo.v105_orders(text,uuid,text,jsonb) TO tailo_boutique_runtime;

-- Narrow, checked edits to V116 storefront definitions preserve V118 commerce tracking and existing approval rules.
DO $patch$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v113_public(text,uuid,text)'::regprocedure) INTO original;
 changed=replace(original,$$custom_design,CASE WHEN price_mode='quote'$$,$$custom_design,tailo.v122_published_version(b,id) gallery_version,CASE WHEN price_mode='quote'$$);
 IF changed=original THEN RAISE EXCEPTION 'Public service catalogue definition mismatch';END IF;
 EXECUTE changed;
END $patch$;
DO $patch$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v113_customer(text,text,text,jsonb)'::regprocedure) INTO original;
 changed=replace(original,$$today date:=tailo.v112_today();$$,$$today date:=tailo.v112_today();prior tailo.customer_requests%ROWTYPE;gallery_v integer;design_v jsonb;total_v bigint;$$);
 IF changed=original THEN RAISE EXCEPTION 'Customer declaration mismatch';END IF;
 original=changed;
 changed=replace(original,$$IF EXISTS(SELECT 1 FROM tailo.customer_requests WHERE boutique_id=b AND id=x AND customer_id=c.customer_id) THEN RETURN '{"ok":true}';END IF;$$,
 $$SELECT * INTO prior FROM tailo.customer_requests WHERE boutique_id=b AND id=x AND customer_id=c.customer_id;
 IF FOUND THEN
  IF prior.payload?'designVersion' THEN
   IF prior.kind IS DISTINCT FROM kind_v OR prior.payload->>'serviceId' IS DISTINCT FROM p_data->>'serviceId' OR prior.payload->>'familyId' IS DISTINCT FROM p_data->>'familyId' OR prior.payload->>'due' IS DISTINCT FROM p_data->>'due' OR prior.notes IS DISTINCT FROM notes_v OR prior.payload->'designVersion' IS DISTINCT FROM p_data->'designVersion' OR prior.payload->'selections' IS DISTINCT FROM p_data->'selections' OR prior.payload->'price' IS DISTINCT FROM p_data->'expectedPrice' THEN RAISE EXCEPTION 'request_conflict' USING ERRCODE='22023';END IF;
  ELSIF p_data?'designVersion' OR p_data?'selections' OR p_data?'expectedPrice' THEN RAISE EXCEPTION 'request_conflict' USING ERRCODE='22023';
  END IF;
  RETURN '{"ok":true}';
 END IF;$$);
 IF changed=original THEN RAISE EXCEPTION 'Customer retry definition mismatch';END IF;
 original=changed;
 changed=replace(original,$$'due',due_v);
 ELSE
 IF jsonb_typeof(p_data->'lines')$$,
 $$'due',due_v);
 gallery_v=tailo.v122_published_version(b,v.id);
 IF gallery_v IS NOT NULL OR p_data?'designVersion' OR p_data?'selections' OR p_data?'expectedPrice' THEN
  IF gallery_v IS NULL OR gallery_v IS DISTINCT FROM (p_data->>'designVersion')::int THEN RAISE EXCEPTION 'gallery_changed' USING ERRCODE='22023';END IF;
  design_v=tailo.v116_design_quote(b,v.id,p_data->'selections',gallery_v);
  total_v=v.price::bigint+(design_v->>'extra')::bigint;
  IF total_v NOT BETWEEN 0 AND 100000000 OR jsonb_typeof(p_data->'expectedPrice') IS DISTINCT FROM 'number' OR (p_data->>'expectedPrice')::bigint IS DISTINCT FROM total_v THEN RAISE EXCEPTION 'price_changed' USING ERRCODE='22023';END IF;
  y=y||jsonb_build_object('price',total_v,'designVersion',gallery_v,'selections',p_data->'selections','designBase',v.price,'designExtra',(design_v->>'extra')::int,
   'designOptions',(SELECT coalesce(jsonb_agg(o.value - 'imageId' ORDER BY o.n),'[]'::jsonb) FROM jsonb_array_elements(design_v->'options') WITH ORDINALITY o(value,n)));
 END IF;
 ELSE
 IF jsonb_typeof(p_data->'lines')$$);
 IF changed=original THEN RAISE EXCEPTION 'Customer design submission definition mismatch';END IF;
 EXECUTE changed;
END $patch$;
DO $patch$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v113_manage(text,uuid,text,jsonb)'::regprocedure) INTO original;
 changed=replace(original,$$price_v=(p_data->>'price')::int;due_v=(p_data->>'due')::date;$$,
 $$price_v=(p_data->>'price')::int;due_v=(p_data->>'due')::date;
 IF req.payload?'designVersion' THEN
  IF p_data->'designConfirmed' IS DISTINCT FROM 'true'::jsonb OR p_data->'designVersion' IS DISTINCT FROM req.payload->'designVersion' OR p_data->'selections' IS DISTINCT FROM req.payload->'selections' OR price_v IS DISTINCT FROM (req.payload->>'price')::int OR due_v IS DISTINCT FROM (req.payload->>'due')::date THEN RAISE EXCEPTION 'customer_design_agreement_required' USING ERRCODE='22023';END IF;
  IF NOT(tailo.v116_design(p_b,s.id)->>'enabled')::boolean OR (tailo.v116_design(p_b,s.id)->>'version')::int IS DISTINCT FROM (req.payload->>'designVersion')::int THEN RAISE EXCEPTION 'design_changed' USING ERRCODE='22023';END IF;
 END IF;$$);
 IF changed=original THEN RAISE EXCEPTION 'Request approval definition mismatch';END IF;
 EXECUTE changed;
END $patch$;
INSERT INTO tailo.schema_migrations(version) VALUES('022_public_design_gallery');
COMMIT;
