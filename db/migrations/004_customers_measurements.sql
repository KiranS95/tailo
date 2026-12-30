-- V104: additive customer registration, tenant-local family, versioned tailoring templates and measurements.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM tailo.schema_migrations WHERE version='003_boutique_access') THEN RAISE EXCEPTION 'Migration 003 required'; END IF; END $$;
CREATE TABLE tailo.customer_details (
 boutique_id uuid NOT NULL, customer_id uuid NOT NULL,
 branch_id uuid NOT NULL, customer_code text NOT NULL,
 name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 200),
 phone text NOT NULL DEFAULT '' CHECK(phone='' OR phone ~ '^\+[1-9][0-9]{7,14}$'),
 email text NOT NULL DEFAULT '' CHECK(length(email)<=254),
 address text NOT NULL DEFAULT '' CHECK(length(address)<=1000),
 consent_recorded boolean NOT NULL DEFAULT false, consent_at timestamptz,
 created_by uuid NOT NULL REFERENCES tailo.platform_users(id), updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,customer_id), UNIQUE(boutique_id,customer_code),
 FOREIGN KEY(boutique_id,customer_id) REFERENCES tailo.boutique_customers(boutique_id,id),
 FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id),
 CHECK(consent_recorded=(consent_at IS NOT NULL))
);
CREATE INDEX customer_branch_idx ON tailo.customer_details(boutique_id,branch_id,name);
CREATE INDEX customer_phone_idx ON tailo.customer_details(boutique_id,phone);
CREATE TABLE tailo.customer_family (
 boutique_id uuid NOT NULL, customer_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
 name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 200),
 relationship text NOT NULL CHECK(relationship IN ('self','spouse','child','parent','sibling','other')),
 active boolean NOT NULL DEFAULT true, created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,customer_id,id),
 FOREIGN KEY(boutique_id,customer_id) REFERENCES tailo.customer_details(boutique_id,customer_id)
);
CREATE UNIQUE INDEX family_self_once ON tailo.customer_family(boutique_id,customer_id) WHERE relationship='self';
CREATE TABLE tailo.measurement_templates (
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id), id uuid NOT NULL DEFAULT gen_random_uuid(),
 code text NOT NULL CHECK(code ~ '^[a-z0-9_-]{1,40}$'), active boolean NOT NULL DEFAULT true,
 source text NOT NULL DEFAULT 'custom', created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id), UNIQUE(boutique_id,code)
);
CREATE TABLE tailo.measurement_template_versions (
 boutique_id uuid NOT NULL, template_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(), version integer NOT NULL CHECK(version>0),
 name_en text NOT NULL, name_kn text NOT NULL, unit text NOT NULL CHECK(unit IN ('in','cm')),
 fields jsonb NOT NULL CHECK(jsonb_typeof(fields)='array'), created_by uuid NOT NULL REFERENCES tailo.platform_users(id), created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id), UNIQUE(boutique_id,template_id,id), UNIQUE(boutique_id,template_id,version),
 FOREIGN KEY(boutique_id,template_id) REFERENCES tailo.measurement_templates(boutique_id,id)
);
CREATE TABLE tailo.customer_measurements (
 boutique_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
 customer_id uuid NOT NULL, family_id uuid NOT NULL, template_id uuid NOT NULL, template_version_id uuid NOT NULL,
 branch_id uuid NOT NULL, version integer NOT NULL CHECK(version>0), measured_on date NOT NULL,
 readings jsonb NOT NULL CHECK(jsonb_typeof(readings)='object'), notes text NOT NULL DEFAULT '' CHECK(length(notes)<=2000),
 captured_by uuid NOT NULL REFERENCES tailo.platform_users(id), created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id), UNIQUE(boutique_id,customer_id,family_id,template_id,version),
 FOREIGN KEY(boutique_id,customer_id,family_id) REFERENCES tailo.customer_family(boutique_id,customer_id,id),
 FOREIGN KEY(boutique_id,template_id,template_version_id) REFERENCES tailo.measurement_template_versions(boutique_id,template_id,id),
 FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id)
);
CREATE INDEX measurement_customer_idx ON tailo.customer_measurements(boutique_id,customer_id,created_at DESC);
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['customer_details','customer_family','measurement_templates','measurement_template_versions','customer_measurements'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC',t);
END LOOP; END $$;
-- Scope all accesses to an active boutique, active membership and current permission.
CREATE FUNCTION tailo.v104_require_customer(p_token text,p_boutique uuid) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid; BEGIN
 u=tailo.v103_require(p_token,p_boutique);
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=u AND membership_type='owner')
 AND NOT EXISTS(SELECT 1 FROM tailo.membership_roles r JOIN tailo.role_permissions p ON p.boutique_id=r.boutique_id AND p.role_id=r.role_id
 WHERE r.boutique_id=p_boutique AND r.user_id=u AND p.permission_code='customers.manage') THEN RAISE EXCEPTION 'customer_permission_required' USING ERRCODE='42501'; END IF;
 RETURN u;
END $$;
CREATE FUNCTION tailo.v104_branch_allowed(p_actor uuid,p_boutique uuid,p_branch uuid,p_write boolean) RETURNS boolean LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT EXISTS(SELECT 1 FROM tailo.branches br JOIN tailo.boutique_memberships m ON m.boutique_id=br.boutique_id AND m.user_id=p_actor AND m.status='active'
 WHERE br.boutique_id=p_boutique AND br.id=p_branch AND (NOT p_write OR br.is_active)
 AND (m.membership_type='owner' OR (br.is_active AND EXISTS(SELECT 1 FROM tailo.membership_branches mb WHERE mb.boutique_id=p_boutique AND mb.user_id=p_actor AND mb.branch_id=br.id))));
$$;
-- System presets: explicit defaults, copied into a boutique before use, never automatically overwrite customizations.
CREATE FUNCTION tailo.v104_presets() RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT jsonb_build_array(
 jsonb_build_object('code','blouse','nameEn','Blouse','nameKn','ರವಿಕೆ','unit','in','fields',
  jsonb_build_array(
    jsonb_build_object('code','bust','nameEn','Bust','nameKn','ಎದೆ','required',true,'min',1,'max',100,'precision',2,'instructions','Measure around the fullest part.'),
    jsonb_build_object('code','waist','nameEn','Waist','nameKn','ಸೊಂಟ','required',true,'min',1,'max',100,'precision',2,'instructions','Measure around waist.'),
    jsonb_build_object('code','shoulder','nameEn','Shoulder','nameKn','ಭುಜ','required',true,'min',1,'max',60,'precision',2,'instructions',''),
    jsonb_build_object('code','blouse_length','nameEn','Blouse length','nameKn','ರವಿಕೆ ಉದ್ದ','required',true,'min',1,'max',70,'precision',2,'instructions',''),
    jsonb_build_object('code','sleeve_length','nameEn','Sleeve length','nameKn','ತೋಳಿನ ಉದ್ದ','required',false,'min',0,'max',60,'precision',2,'instructions',''),
    jsonb_build_object('code','armhole','nameEn','Armhole','nameKn','ತೋಳಿನ ಸುತ್ತಳತೆ','required',false,'min',1,'max',60,'precision',2,'instructions',''))),
 jsonb_build_object('code','kurti','nameEn','Kurti','nameKn','ಕುರ್ತಿ','unit','in','fields',
  jsonb_build_array(
    jsonb_build_object('code','bust','nameEn','Bust','nameKn','ಎದೆ','required',true,'min',1,'max',100,'precision',2,'instructions',''),
    jsonb_build_object('code','waist','nameEn','Waist','nameKn','ಸೊಂಟ','required',true,'min',1,'max',100,'precision',2,'instructions',''),
    jsonb_build_object('code','hip','nameEn','Hip','nameKn','ನಿತಂಬ','required',true,'min',1,'max',100,'precision',2,'instructions',''),
    jsonb_build_object('code','shoulder','nameEn','Shoulder','nameKn','ಭುಜ','required',true,'min',1,'max',60,'precision',2,'instructions',''),
    jsonb_build_object('code','length','nameEn','Garment length','nameKn','ಉಡುಪಿನ ಉದ್ದ','required',true,'min',1,'max',100,'precision',2,'instructions',''),
    jsonb_build_object('code','sleeve_length','nameEn','Sleeve length','nameKn','ತೋಳಿನ ಉದ್ದ','required',false,'min',0,'max',60,'precision',2,'instructions',''))),
 jsonb_build_object('code','salwar','nameEn','Salwar / pants','nameKn','ಸಲ್ವಾರ್ / ಪ್ಯಾಂಟ್','unit','in','fields',
  jsonb_build_array(
    jsonb_build_object('code','waist','nameEn','Waist','nameKn','ಸೊಂಟ','required',true,'min',1,'max',100,'precision',2,'instructions',''),
    jsonb_build_object('code','hip','nameEn','Hip','nameKn','ನಿತಂಬ','required',true,'min',1,'max',100,'precision',2,'instructions',''),
    jsonb_build_object('code','length','nameEn','Length','nameKn','ಉದ್ದ','required',true,'min',1,'max',100,'precision',2,'instructions',''),
    jsonb_build_object('code','inseam','nameEn','Inseam','nameKn','ಒಳಗಿನ ಉದ್ದ','required',false,'min',0,'max',100,'precision',2,'instructions',''),
    jsonb_build_object('code','ankle','nameEn','Ankle opening','nameKn','ಕಣಕಾಲು','required',false,'min',1,'max',60,'precision',2,'instructions',''))));
$$;
CREATE FUNCTION tailo.v104_validate_fields(p_fields jsonb) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE f jsonb; seen text[]='{}'; code text; BEGIN
 IF jsonb_typeof(p_fields) IS DISTINCT FROM 'array' OR jsonb_array_length(p_fields) NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'invalid_fields' USING ERRCODE='22023'; END IF;
 FOR f IN SELECT value FROM jsonb_array_elements(p_fields) LOOP
 code=f->>'code';
 IF jsonb_typeof(f) IS DISTINCT FROM 'object' OR coalesce(length(code),0) NOT BETWEEN 1 AND 40 OR code !~ '^[a-z][a-z0-9_]*$' OR code=ANY(seen)
 OR coalesce(length(btrim(f->>'nameEn')),0) NOT BETWEEN 1 AND 100 OR coalesce(length(btrim(f->>'nameKn')),0) NOT BETWEEN 1 AND 100
 OR jsonb_typeof(f->'required') IS DISTINCT FROM 'boolean' OR jsonb_typeof(f->'min') IS DISTINCT FROM 'number' OR jsonb_typeof(f->'max') IS DISTINCT FROM 'number'
 OR jsonb_typeof(f->'precision') IS DISTINCT FROM 'number' OR coalesce(length(f->>'instructions'),0)>500 THEN RAISE EXCEPTION 'invalid_field_definition' USING ERRCODE='22023'; END IF;
 IF (f->>'min')::numeric<0 OR (f->>'max')::numeric>(10000) OR (f->>'max')::numeric<=(f->>'min')::numeric OR (f->>'precision')::numeric NOT IN (0,1,2,3) THEN RAISE EXCEPTION 'invalid_field_bounds' USING ERRCODE='22023'; END IF;
 seen=array_append(seen,code);
 END LOOP;
END $$;
CREATE FUNCTION tailo.v104_validate_readings(p_fields jsonb,p_values jsonb) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE f jsonb; k text; v numeric; BEGIN
 IF jsonb_typeof(p_values) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_readings' USING ERRCODE='22023'; END IF;
 FOR k IN SELECT jsonb_object_keys(p_values) LOOP
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_fields) f2 WHERE f2->>'code'=k) THEN RAISE EXCEPTION 'unknown_measurement_field' USING ERRCODE='22023'; END IF;
 END LOOP;
 FOR f IN SELECT value FROM jsonb_array_elements(p_fields) LOOP
 k=f->>'code';
 IF NOT (p_values ? k) THEN
  IF (f->>'required')::boolean THEN RAISE EXCEPTION 'required_measurement' USING ERRCODE='22023'; END IF;
  CONTINUE;
 END IF;
 IF jsonb_typeof(p_values->k) IS DISTINCT FROM 'number' THEN RAISE EXCEPTION 'invalid_measurement_value' USING ERRCODE='22023'; END IF;
 v=(p_values->>k)::numeric;
 IF v<(f->>'min')::numeric OR v>(f->>'max')::numeric OR v<>round(v,(f->>'precision')::int) THEN RAISE EXCEPTION 'measurement_out_of_range' USING ERRCODE='22023'; END IF;
 END LOOP;
END $$;
CREATE FUNCTION tailo.v104_customers(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE actor uuid; owner_access boolean; cid uuid; fid uuid; tid uuid; tvid uuid; bid uuid; v_id uuid; v_num integer; v_offset integer; q text; stat text; v_name text; v_phone text; v_email text; v_address text; v_consent boolean; v_active boolean; v_relationship text; v_code text; v_unit text; v_fields jsonb; v_date date; v_readings jsonb; v_notes text; v_version tailo.measurement_template_versions%ROWTYPE; v_source text='custom';
BEGIN
 actor=tailo.v104_require_customer(p_token,p_boutique);
 -- Serialize customer and template changes with tenant admin status and staff assignment changes.
 PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;
 actor=tailo.v104_require_customer(p_token,p_boutique);
 SELECT membership_type='owner' INTO owner_access FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=actor;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023'; END IF;
 IF p_action='list' THEN
  q=lower(coalesce(p_data->>'search','')); stat=coalesce(p_data->>'status','active'); v_offset=coalesce((p_data->>'offset')::int,0);
  IF length(q)>200 OR stat NOT IN ('active','inactive','all') OR v_offset NOT BETWEEN 0 AND 1000000 THEN RAISE EXCEPTION 'invalid_filter' USING ERRCODE='22023'; END IF;
  RETURN jsonb_build_object('rows',(SELECT coalesce(jsonb_agg(x),'[]'::jsonb) FROM (
   SELECT d.customer_id id,d.customer_code code,d.name,d.phone,d.email,d.branch_id,br.name branch,c.status,d.consent_recorded consent,(c.user_id IS NOT NULL) linked
   FROM tailo.customer_details d JOIN tailo.boutique_customers c ON c.boutique_id=d.boutique_id AND c.id=d.customer_id JOIN tailo.branches br ON br.boutique_id=d.boutique_id AND br.id=d.branch_id
   WHERE d.boutique_id=p_boutique AND tailo.v104_branch_allowed(actor,p_boutique,d.branch_id,false) AND (stat='all' OR c.status=stat)
   AND (strpos(lower(d.name),q)>0 OR strpos(lower(d.customer_code),q)>0 OR strpos(lower(d.phone),q)>0 OR strpos(lower(d.email),q)>0)
   ORDER BY d.name,d.customer_id LIMIT 51 OFFSET v_offset) x),
   'branches',(SELECT coalesce(jsonb_agg(x),'[]'::jsonb) FROM (SELECT id,name,is_active FROM tailo.branches WHERE boutique_id=p_boutique AND tailo.v104_branch_allowed(actor,p_boutique,id,false) ORDER BY is_default DESC,name) x));
 END IF;
 IF p_action='templates' THEN
  RETURN jsonb_build_object('owner',owner_access,'presets',tailo.v104_presets(),'templates',(SELECT coalesce(jsonb_agg(x),'[]'::jsonb) FROM (
  SELECT t.id,t.code,t.active,t.source,v.id version_id,v.version,v.name_en,v.name_kn,v.unit,v.fields
  FROM tailo.measurement_templates t JOIN LATERAL (SELECT * FROM tailo.measurement_template_versions v WHERE v.boutique_id=t.boutique_id AND v.template_id=t.id ORDER BY version DESC LIMIT 1) v ON true
  WHERE t.boutique_id=p_boutique ORDER BY v.name_en) x));
 END IF;
 IF p_action IN ('template_save','template_status','template_history') THEN
  tid=(p_data->>'id')::uuid;
  IF p_action='template_history' THEN
   RETURN (SELECT coalesce(jsonb_agg(x),'[]'::jsonb) FROM (SELECT id,version,name_en,name_kn,unit,fields,created_at FROM tailo.measurement_template_versions WHERE boutique_id=p_boutique AND template_id=tid ORDER BY version DESC) x);
  END IF;
  IF NOT owner_access THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
  IF p_action='template_status' THEN
   IF tid IS NULL OR jsonb_typeof(p_data->'active') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_template_status' USING ERRCODE='22023'; END IF;
   UPDATE tailo.measurement_templates SET active=(p_data->>'active')::boolean WHERE boutique_id=p_boutique AND id=tid;
   IF NOT FOUND THEN RAISE EXCEPTION 'template_not_found' USING ERRCODE='22023'; END IF;
   INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_boutique,actor,'template.status_changed','measurement_template',tid);
   RETURN jsonb_build_object('id',tid);
  END IF;
  IF p_data->>'preset' IS NOT NULL THEN
   IF tid IS NOT NULL THEN RAISE EXCEPTION 'invalid_preset' USING ERRCODE='22023'; END IF;
   SELECT x INTO v_fields FROM jsonb_array_elements(tailo.v104_presets()) x WHERE x->>'code'=p_data->>'preset';
   IF NOT FOUND THEN RAISE EXCEPTION 'unknown_preset' USING ERRCODE='22023'; END IF;
   p_data=v_fields; v_source='system:'||(p_data->>'code');
  END IF;
  v_code=lower(btrim(p_data->>'code')); v_unit=p_data->>'unit'; v_fields=p_data->'fields';
  IF coalesce(length(v_code),0) NOT BETWEEN 1 AND 40 OR v_code !~ '^[a-z0-9_-]+$' OR coalesce(length(btrim(p_data->>'nameEn')),0) NOT BETWEEN 1 AND 100
   OR coalesce(length(btrim(p_data->>'nameKn')),0) NOT BETWEEN 1 AND 100 OR coalesce(v_unit,'') NOT IN ('in','cm') THEN RAISE EXCEPTION 'invalid_template' USING ERRCODE='22023'; END IF;
  PERFORM tailo.v104_validate_fields(v_fields);
  IF tid IS NULL THEN
   INSERT INTO tailo.measurement_templates(boutique_id,code,source) VALUES(p_boutique,v_code,v_source) RETURNING id INTO tid; v_num=1;
  ELSE
   IF NOT EXISTS(SELECT 1 FROM tailo.measurement_templates WHERE boutique_id=p_boutique AND id=tid AND code=v_code) THEN RAISE EXCEPTION 'template_not_found_or_code_changed' USING ERRCODE='22023'; END IF;
   SELECT max(version)+1 INTO v_num FROM tailo.measurement_template_versions WHERE boutique_id=p_boutique AND template_id=tid;
   IF (p_data->>'expectedVersion')::int IS DISTINCT FROM v_num-1 THEN RAISE EXCEPTION 'template_version_conflict' USING ERRCODE='40001'; END IF;
  END IF;
  INSERT INTO tailo.measurement_template_versions(boutique_id,template_id,version,name_en,name_kn,unit,fields,created_by)
   VALUES(p_boutique,tid,v_num,btrim(p_data->>'nameEn'),btrim(p_data->>'nameKn'),v_unit,v_fields,actor) RETURNING id INTO v_id;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_boutique,actor,'template.version_created','measurement_template',tid,jsonb_build_object('version',v_num));
  RETURN jsonb_build_object('id',tid,'versionId',v_id,'version',v_num);
 END IF;
 cid=(p_data->>'customerId')::uuid;
 IF p_action='customer_save' THEN
  bid=(p_data->>'branchId')::uuid; v_name=btrim(p_data->>'name'); v_phone=coalesce(p_data->>'phone',''); v_email=lower(btrim(coalesce(p_data->>'email',''))); v_address=coalesce(p_data->>'address','');
  v_consent=(p_data->>'consent')::boolean;
  IF NOT tailo.v104_branch_allowed(actor,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
  IF coalesce(length(v_name),0) NOT BETWEEN 1 AND 200 OR (v_phone<>'' AND v_phone !~ '^\+[1-9][0-9]{7,14}$') OR length(v_email)>254 OR (v_email<>'' AND v_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$') OR length(v_address)>1000 OR jsonb_typeof(p_data->'consent') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_customer' USING ERRCODE='22023'; END IF;
  IF cid IS NULL THEN
   INSERT INTO tailo.boutique_customers(boutique_id) VALUES(p_boutique) RETURNING id INTO cid;
   INSERT INTO tailo.customer_details(boutique_id,customer_id,branch_id,customer_code,name,phone,email,address,consent_recorded,consent_at,created_by)
    VALUES(p_boutique,cid,bid,'C-'||upper(substr(replace(cid::text,'-',''),1,12)),v_name,v_phone,v_email,v_address,v_consent,CASE WHEN v_consent THEN clock_timestamp() END,actor);
   INSERT INTO tailo.customer_family(boutique_id,customer_id,name,relationship) VALUES(p_boutique,cid,v_name,'self');
  ELSE
   IF NOT EXISTS(SELECT 1 FROM tailo.customer_details d JOIN tailo.boutique_customers c ON c.boutique_id=d.boutique_id AND c.id=d.customer_id WHERE d.boutique_id=p_boutique AND d.customer_id=cid AND d.branch_id=bid AND c.status='active' AND tailo.v104_branch_allowed(actor,p_boutique,d.branch_id,true)) THEN RAISE EXCEPTION 'customer_not_found_or_branch_change' USING ERRCODE='42501'; END IF;
   UPDATE tailo.customer_details SET name=v_name,phone=v_phone,email=v_email,address=v_address,consent_recorded=v_consent,
    consent_at=CASE WHEN v_consent THEN coalesce(consent_at,clock_timestamp()) ELSE NULL END,updated_at=clock_timestamp() WHERE boutique_id=p_boutique AND customer_id=cid;
   UPDATE tailo.customer_family SET name=v_name WHERE boutique_id=p_boutique AND customer_id=cid AND relationship='self';
  END IF;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_boutique,actor,'customer.saved','customer',cid,jsonb_build_object('consentRecorded',v_consent));
  RETURN jsonb_build_object('id',cid);
 END IF;
 SELECT d.branch_id,c.status,d.consent_recorded INTO bid,stat,v_consent FROM tailo.customer_details d JOIN tailo.boutique_customers c ON c.boutique_id=d.boutique_id AND c.id=d.customer_id
  WHERE d.boutique_id=p_boutique AND d.customer_id=cid AND tailo.v104_branch_allowed(actor,p_boutique,d.branch_id,false);
 IF NOT FOUND THEN RAISE EXCEPTION 'customer_access_required' USING ERRCODE='42501'; END IF;
 IF p_action='detail' THEN
  RETURN jsonb_build_object('customer',(SELECT jsonb_build_object('id',d.customer_id,'code',d.customer_code,'name',d.name,'phone',d.phone,'email',d.email,'address',d.address,'branch_id',d.branch_id,'branch',br.name,'status',c.status,'consent',d.consent_recorded,'linked',c.user_id IS NOT NULL)
   FROM tailo.customer_details d JOIN tailo.boutique_customers c ON c.boutique_id=d.boutique_id AND c.id=d.customer_id JOIN tailo.branches br ON br.boutique_id=d.boutique_id AND br.id=d.branch_id WHERE d.boutique_id=p_boutique AND d.customer_id=cid),
   'family',(SELECT coalesce(jsonb_agg(x),'[]'::jsonb) FROM (SELECT id,name,relationship,active FROM tailo.customer_family WHERE boutique_id=p_boutique AND customer_id=cid ORDER BY (relationship='self') DESC,name) x));
 END IF;
 IF p_action='history' THEN
  fid=(p_data->>'familyId')::uuid; v_offset=coalesce((p_data->>'offset')::int,0);
  IF v_offset NOT BETWEEN 0 AND 1000000 THEN RAISE EXCEPTION 'invalid_offset' USING ERRCODE='22023'; END IF;
  RETURN (SELECT coalesce(jsonb_agg(x),'[]'::jsonb) FROM (
   SELECT m.id,m.family_id,f.name family_name,m.template_id,m.template_version_id,m.version,m.measured_on,m.readings,m.notes,m.created_at,v.version template_version,v.name_en,v.name_kn,v.unit,v.fields,u.display_name captured_by
   FROM tailo.customer_measurements m JOIN tailo.customer_family f ON f.boutique_id=m.boutique_id AND f.customer_id=m.customer_id AND f.id=m.family_id
   JOIN tailo.measurement_template_versions v ON v.boutique_id=m.boutique_id AND v.id=m.template_version_id JOIN tailo.platform_users u ON u.id=m.captured_by
   WHERE m.boutique_id=p_boutique AND m.customer_id=cid AND (fid IS NULL OR m.family_id=fid) ORDER BY m.created_at DESC,m.id LIMIT 21 OFFSET v_offset) x);
 END IF;
 IF NOT tailo.v104_branch_allowed(actor,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 IF p_action='customer_status' THEN
  IF NOT owner_access THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
  IF coalesce(p_data->>'status','') NOT IN ('active','inactive') THEN RAISE EXCEPTION 'invalid_status' USING ERRCODE='22023'; END IF;
  UPDATE tailo.boutique_customers SET status=p_data->>'status' WHERE boutique_id=p_boutique AND id=cid;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_boutique,actor,'customer.status_changed','customer',cid,jsonb_build_object('status',p_data->>'status'));
  RETURN jsonb_build_object('id',cid);
 END IF;
 IF stat<>'active' THEN RAISE EXCEPTION 'customer_inactive' USING ERRCODE='22023'; END IF;
 IF NOT v_consent THEN RAISE EXCEPTION 'consent_required' USING ERRCODE='22023'; END IF;
 IF p_action='family_save' THEN
  fid=(p_data->>'familyId')::uuid; v_name=btrim(p_data->>'name'); v_relationship=p_data->>'relationship'; v_active=(p_data->>'active')::boolean;
  IF coalesce(length(v_name),0) NOT BETWEEN 1 AND 200 OR coalesce(v_relationship,'') NOT IN ('spouse','child','parent','sibling','other') OR jsonb_typeof(p_data->'active') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_family' USING ERRCODE='22023'; END IF;
  IF fid IS NULL THEN
   INSERT INTO tailo.customer_family(boutique_id,customer_id,name,relationship,active) VALUES(p_boutique,cid,v_name,v_relationship,v_active) RETURNING id INTO fid;
  ELSE
   UPDATE tailo.customer_family SET name=v_name,relationship=v_relationship,active=v_active WHERE boutique_id=p_boutique AND customer_id=cid AND id=fid AND relationship<>'self';
   IF NOT FOUND THEN RAISE EXCEPTION 'family_access_required' USING ERRCODE='42501'; END IF;
  END IF;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_boutique,actor,'family.saved','family',fid);
  RETURN jsonb_build_object('id',fid);
 ELSIF p_action='measurement_save' THEN
  fid=(p_data->>'familyId')::uuid; tvid=(p_data->>'templateVersionId')::uuid; v_date=(p_data->>'measuredOn')::date; v_readings=p_data->'readings'; v_notes=coalesce(p_data->>'notes','');
  IF v_date IS NULL OR v_date> (clock_timestamp() AT TIME ZONE 'Asia/Kolkata')::date OR v_date<date '1900-01-01' OR length(v_notes)>2000 THEN RAISE EXCEPTION 'invalid_measurement_date' USING ERRCODE='22023'; END IF;
  IF NOT EXISTS(SELECT 1 FROM tailo.customer_family WHERE boutique_id=p_boutique AND customer_id=cid AND id=fid AND active) THEN RAISE EXCEPTION 'family_access_required' USING ERRCODE='42501'; END IF;
  SELECT v.* INTO v_version FROM tailo.measurement_template_versions v JOIN tailo.measurement_templates t ON t.boutique_id=v.boutique_id AND t.id=v.template_id WHERE v.boutique_id=p_boutique AND v.id=tvid AND t.active
   AND v.version=(SELECT max(v2.version) FROM tailo.measurement_template_versions v2 WHERE v2.boutique_id=v.boutique_id AND v2.template_id=v.template_id);
  IF NOT FOUND THEN RAISE EXCEPTION 'template_changed_or_inactive' USING ERRCODE='40001'; END IF;
  PERFORM tailo.v104_validate_readings(v_version.fields,v_readings);
  SELECT coalesce(max(version),0)+1 INTO v_num FROM tailo.customer_measurements WHERE boutique_id=p_boutique AND customer_id=cid AND family_id=fid AND template_id=v_version.template_id;
  INSERT INTO tailo.customer_measurements(boutique_id,customer_id,family_id,template_id,template_version_id,branch_id,version,measured_on,readings,notes,captured_by)
   VALUES(p_boutique,cid,fid,v_version.template_id,tvid,bid,v_num,v_date,v_readings,v_notes,actor) RETURNING id INTO v_id;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_boutique,actor,'measurement.version_created','measurement',v_id,jsonb_build_object('version',v_num));
  RETURN jsonb_build_object('id',v_id,'version',v_num);
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
DO $$ DECLARE f record; BEGIN
 FOR f IN SELECT p.oid::regprocedure signature FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='tailo' AND p.proname LIKE 'v104_%' LOOP
 EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC',f.signature);
 END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION tailo.v104_customers(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('004_customers_measurements');
COMMIT;
