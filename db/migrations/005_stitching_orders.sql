BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='004_customers_measurements') THEN RAISE EXCEPTION 'Migration 004 required'; END IF; END $$;
CREATE TABLE tailo.stitching_services(
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id), id uuid NOT NULL DEFAULT gen_random_uuid(), name text NOT NULL CHECK(length(trim(name)) BETWEEN 1 AND 150), category text NOT NULL CHECK(length(trim(category)) BETWEEN 1 AND 100), template_id uuid,
 price_mode text NOT NULL CHECK(price_mode IN ('fixed','design','quote')), price integer NOT NULL CHECK(price BETWEEN 0 AND 100000000), points integer NOT NULL CHECK(points BETWEEN 1 AND 1000), active boolean NOT NULL DEFAULT true,
 PRIMARY KEY(boutique_id,id), FOREIGN KEY(boutique_id,template_id) REFERENCES tailo.measurement_templates(boutique_id,id)
);
CREATE TABLE tailo.stitching_settings(
 boutique_id uuid NOT NULL, branch_id uuid NOT NULL, policy jsonb NOT NULL, PRIMARY KEY(boutique_id,branch_id), FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id)
);
CREATE TABLE tailo.stitching_orders(
 boutique_id uuid NOT NULL, id uuid NOT NULL, branch_id uuid NOT NULL, customer_id uuid NOT NULL, customer_name text NOT NULL,
 number text NOT NULL, created_at timestamptz NOT NULL DEFAULT now(), actor uuid NOT NULL REFERENCES tailo.platform_users(id),
 confirmed boolean NOT NULL DEFAULT false, cancelled boolean NOT NULL DEFAULT false, policy jsonb NOT NULL, discount integer NOT NULL CHECK(discount>=0), total integer NOT NULL CHECK(total>=0), notes text NOT NULL CHECK(length(notes)<=2000),
 PRIMARY KEY(boutique_id,id), UNIQUE(boutique_id,number), UNIQUE(boutique_id,id,customer_id), FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id), FOREIGN KEY(boutique_id,customer_id) REFERENCES tailo.customer_details(boutique_id,customer_id)
);
ALTER TABLE tailo.customer_measurements ADD UNIQUE(boutique_id,customer_id,family_id,id);
CREATE TABLE tailo.stitching_items(
 boutique_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(), order_id uuid NOT NULL, customer_id uuid NOT NULL, family_id uuid NOT NULL, family_name text NOT NULL,
 service_id uuid NOT NULL, service_name text NOT NULL, category text NOT NULL, price_mode text NOT NULL, template_id uuid, measurement_id uuid, price integer NOT NULL CHECK(price>=0), points integer NOT NULL CHECK(points>0),
 design text NOT NULL CHECK(length(design)<=500), fabric text NOT NULL CHECK(fabric IN ('customer','boutique')), due date NOT NULL, fabric_ready boolean NOT NULL, design_ready boolean NOT NULL,
 stage integer NOT NULL DEFAULT 0 CHECK(stage>=0), delivered boolean NOT NULL DEFAULT false, notes text NOT NULL CHECK(length(notes)<=1000),
 PRIMARY KEY(boutique_id,id), FOREIGN KEY(boutique_id,order_id,customer_id) REFERENCES tailo.stitching_orders(boutique_id,id,customer_id), FOREIGN KEY(boutique_id,customer_id,family_id) REFERENCES tailo.customer_family(boutique_id,customer_id,id), FOREIGN KEY(boutique_id,customer_id,family_id,measurement_id) REFERENCES tailo.customer_measurements(boutique_id,customer_id,family_id,id), FOREIGN KEY(boutique_id,service_id) REFERENCES tailo.stitching_services(boutique_id,id)
);
CREATE INDEX stitching_due_idx ON tailo.stitching_items(boutique_id,due);
CREATE TABLE tailo.stitching_payments(
 boutique_id uuid NOT NULL, id uuid NOT NULL, order_id uuid NOT NULL, amount integer NOT NULL CHECK(amount<>0), method text NOT NULL CHECK(method IN ('cash','upi')), reference text NOT NULL CHECK(length(reference)<=200), recorded_at timestamptz NOT NULL DEFAULT now(), actor uuid NOT NULL REFERENCES tailo.platform_users(id),
 PRIMARY KEY(boutique_id,id), FOREIGN KEY(boutique_id,order_id) REFERENCES tailo.stitching_orders(boutique_id,id)
);
CREATE TABLE tailo.stitching_events(
 boutique_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(), order_id uuid NOT NULL, item_id uuid, action text NOT NULL, details jsonb NOT NULL, actor uuid NOT NULL REFERENCES tailo.platform_users(id), at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id), FOREIGN KEY(boutique_id,order_id) REFERENCES tailo.stitching_orders(boutique_id,id)
);
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['stitching_services','stitching_settings','stitching_orders','stitching_items','stitching_payments','stitching_events'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t); EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC',t);
END LOOP; END $$;
CREATE FUNCTION tailo.v105_default() RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
 SELECT '{"stages":["Cutting","Stitching","Fitting","Finishing"],"confirmation":"manual","requireFabric":true,"requireDesign":true,"requireMeasurement":true,"paymentMode":"none","paymentValue":0,"paymentGate":"start","capacityMode":"count","capacityLimit":20,"leadDays":0}'::jsonb
$$;
CREATE FUNCTION tailo.v105_gate(p jsonb,t integer) RETURNS integer LANGUAGE sql IMMUTABLE AS $$
 SELECT CASE p->>'paymentMode' WHEN 'full' THEN t WHEN 'fixed' THEN least(t,(p->>'paymentValue')::int) WHEN 'percent' THEN ceil(t::numeric*(p->>'paymentValue')::numeric/100)::integer ELSE 0 END
$$;
CREATE FUNCTION tailo.v105_orders(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; own boolean; bid uuid; cid uuid; oid uuid; iid uuid; mid uuid; fid uuid; sid uuid; payid uuid; p jsonb; x jsonb; s tailo.stitching_services%ROWTYPE; o tailo.stitching_orders%ROWTYPE; i tailo.stitching_items%ROWTYPE; c tailo.customer_details%ROWTYPE; f tailo.customer_family%ROWTYPE; total_price bigint:=0; disc integer; price_v integer; paid integer; amt integer; due_v date; st integer; used integer; q text; offset_v integer; result jsonb; today date:=(now() at time zone 'Asia/Kolkata')::date;
BEGIN
 a=tailo.v103_require(p_token,p_boutique);
 -- Tenant lock serializes reservations, permissions, master updates and transactions.
 PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;
 a=tailo.v103_require(p_token,p_boutique);
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a;
 IF NOT own AND NOT EXISTS(SELECT 1 FROM tailo.membership_roles r JOIN tailo.role_permissions rp ON rp.boutique_id=r.boutique_id AND rp.role_id=r.role_id WHERE r.boutique_id=p_boutique AND r.user_id=a AND rp.permission_code='orders.manage') THEN RAISE EXCEPTION 'order_permission_required' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023'; END IF;
 IF p_action='setup' THEN
 RETURN jsonb_build_object('owner',own,'default',tailo.v105_default(),'branches',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT b.id,b.name,b.is_active,coalesce(ss.policy,tailo.v105_default()) policy FROM tailo.branches b LEFT JOIN tailo.stitching_settings ss ON ss.boutique_id=b.boutique_id AND ss.branch_id=b.id WHERE b.boutique_id=p_boutique AND tailo.v104_branch_allowed(a,p_boutique,b.id,false) ORDER BY b.is_default DESC,b.name) z),
 'services',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT * FROM tailo.stitching_services WHERE boutique_id=p_boutique ORDER BY name,id) z),
 'templates',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT t.id,v.name_en FROM tailo.measurement_templates t JOIN LATERAL(SELECT name_en FROM tailo.measurement_template_versions WHERE boutique_id=t.boutique_id AND template_id=t.id ORDER BY version DESC LIMIT 1) v ON true WHERE t.boutique_id=p_boutique AND t.active ORDER BY v.name_en) z));
 END IF;
 IF p_action IN ('service_save','policy_save') THEN
 IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
 IF p_action='service_save' THEN
  sid=coalesce((p_data->>'id')::uuid,gen_random_uuid());
  IF p_data->>'priceMode' NOT IN ('fixed','design','quote') OR jsonb_typeof(p_data->'active') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_service' USING ERRCODE='22023'; END IF;
  INSERT INTO tailo.stitching_services(boutique_id,id,name,category,template_id,price_mode,price,points,active) VALUES(p_boutique,sid,trim(p_data->>'name'),lower(trim(p_data->>'category')),(p_data->>'templateId')::uuid,p_data->>'priceMode',(p_data->>'price')::int,(p_data->>'points')::int,(p_data->>'active')::boolean)
  ON CONFLICT(boutique_id,id) DO UPDATE SET name=excluded.name,category=excluded.category,template_id=excluded.template_id,price_mode=excluded.price_mode,price=excluded.price,points=excluded.points,active=excluded.active;
  RETURN jsonb_build_object('id',sid);
 END IF;
 bid=(p_data->>'branchId')::uuid; p=p_data->'policy';
 IF NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p->'stages') IS DISTINCT FROM 'array' OR jsonb_array_length(p->'stages') NOT BETWEEN 1 AND 12 OR EXISTS(SELECT 1 FROM jsonb_array_elements(p->'stages') v WHERE jsonb_typeof(v)<>'string' OR length(trim(v#>>'{}')) NOT BETWEEN 1 AND 80)
 OR coalesce(p->>'confirmation','') NOT IN ('manual','automatic') OR coalesce(p->>'paymentMode','') NOT IN ('none','fixed','percent','full') OR coalesce(p->>'paymentGate','') NOT IN ('confirm','start')
 OR coalesce(p->>'capacityMode','') NOT IN ('count','category','points') OR coalesce((p->>'capacityLimit')::int,0) NOT BETWEEN 1 AND 100000 OR coalesce((p->>'leadDays')::int,-1) NOT BETWEEN 0 AND 365
 OR coalesce((p->>'paymentValue')::int,-1) NOT BETWEEN 0 AND 100000000 OR (p->>'paymentMode'='percent' AND (p->>'paymentValue')::int>100)
 OR jsonb_typeof(p->'requireFabric') IS DISTINCT FROM 'boolean' OR jsonb_typeof(p->'requireDesign') IS DISTINCT FROM 'boolean' OR jsonb_typeof(p->'requireMeasurement') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_policy' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.stitching_settings VALUES(p_boutique,bid,p) ON CONFLICT(boutique_id,branch_id) DO UPDATE SET policy=excluded.policy;
 RETURN '{"ok":true}';
 END IF;
 IF p_action='customers' THEN
 bid=(p_data->>'branchId')::uuid;q=lower(coalesce(p_data->>'search',''));
 IF NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT d.customer_id id,d.name,d.customer_code code FROM tailo.customer_details d JOIN tailo.boutique_customers bc ON bc.boutique_id=d.boutique_id AND bc.id=d.customer_id WHERE d.boutique_id=p_boutique AND d.branch_id=bid AND bc.status='active' AND d.consent_recorded AND (strpos(lower(d.name),q)>0 OR strpos(lower(d.customer_code),q)>0 OR strpos(d.phone,q)>0) ORDER BY d.name LIMIT 50) z);
 END IF;
 IF p_action='members' THEN
 cid=(p_data->>'customerId')::uuid; SELECT * INTO c FROM tailo.customer_details WHERE boutique_id=p_boutique AND customer_id=cid;
 IF NOT FOUND OR NOT c.consent_recorded OR NOT tailo.v104_branch_allowed(a,p_boutique,c.branch_id,true) OR NOT EXISTS(SELECT 1 FROM tailo.boutique_customers WHERE boutique_id=p_boutique AND id=cid AND status='active') THEN RAISE EXCEPTION 'customer_access_required' USING ERRCODE='42501'; END IF;
 RETURN jsonb_build_object('family',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name FROM tailo.customer_family WHERE boutique_id=p_boutique AND customer_id=cid AND active ORDER BY name) z),'measurements',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT m.id,m.family_id,m.template_id,m.version,m.measured_on,v.name_en FROM tailo.customer_measurements m JOIN tailo.measurement_template_versions v ON v.boutique_id=m.boutique_id AND v.id=m.template_version_id WHERE m.boutique_id=p_boutique AND m.customer_id=cid AND m.branch_id=c.branch_id ORDER BY m.version DESC,m.created_at DESC LIMIT 500) z));
 END IF;
 IF p_action='list' THEN
 q=lower(coalesce(p_data->>'search',''));offset_v=coalesce((p_data->>'offset')::int,0);
 IF offset_v NOT BETWEEN 0 AND 1000000 THEN RAISE EXCEPTION 'invalid_filter' USING ERRCODE='22023'; END IF;
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT ord.id,ord.number,ord.customer_name,ord.confirmed,ord.cancelled,ord.total,ord.created_at,b.name branch,(SELECT min(due) FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=ord.id AND NOT delivered) due,(SELECT count(*) FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=ord.id) items,(SELECT count(*) FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=ord.id AND delivered) delivered,(SELECT coalesce(sum(amount),0) FROM tailo.stitching_payments WHERE boutique_id=p_boutique AND order_id=ord.id) paid FROM tailo.stitching_orders ord JOIN tailo.branches b ON b.boutique_id=ord.boutique_id AND b.id=ord.branch_id WHERE ord.boutique_id=p_boutique AND tailo.v104_branch_allowed(a,p_boutique,ord.branch_id,false) AND (strpos(lower(ord.customer_name),q)>0 OR strpos(lower(ord.number),q)>0) ORDER BY ord.created_at DESC,ord.id LIMIT 51 OFFSET offset_v) z);
 END IF;
 oid=(p_data->>'orderId')::uuid;
 IF p_action='create' THEN
 bid=(p_data->>'branchId')::uuid;cid=(p_data->>'customerId')::uuid;
 IF oid IS NULL OR NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 SELECT * INTO o FROM tailo.stitching_orders WHERE boutique_id=p_boutique AND id=oid;
 IF FOUND THEN IF o.actor<>a OR o.branch_id<>bid OR o.customer_id<>cid THEN RAISE EXCEPTION 'order_conflict' USING ERRCODE='42501'; END IF; RETURN jsonb_build_object('id',oid); END IF;
 SELECT * INTO c FROM tailo.customer_details WHERE boutique_id=p_boutique AND customer_id=cid AND branch_id=bid AND consent_recorded;
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM tailo.boutique_customers WHERE boutique_id=p_boutique AND id=cid AND status='active') THEN RAISE EXCEPTION 'customer_access_required' USING ERRCODE='42501'; END IF;
 SELECT policy INTO p FROM tailo.stitching_settings WHERE boutique_id=p_boutique AND branch_id=bid; p=coalesce(p,tailo.v105_default());
 IF jsonb_typeof(p_data->'items') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'items') NOT BETWEEN 1 AND 30 THEN RAISE EXCEPTION 'invalid_items' USING ERRCODE='22023'; END IF;
 disc=coalesce((p_data->>'discount')::int,0); IF disc<0 OR (disc>0 AND NOT own) THEN RAISE EXCEPTION 'discount_owner_required' USING ERRCODE='42501'; END IF;
 INSERT INTO tailo.stitching_orders VALUES(p_boutique,oid,bid,cid,c.name,'O-'||upper(left(replace(oid::text,'-',''),12)),now(),a,false,false,p,disc,0,coalesce(p_data->>'notes',''));
 FOR x IN SELECT value FROM jsonb_array_elements(p_data->'items') LOOP
  SELECT * INTO s FROM tailo.stitching_services WHERE boutique_id=p_boutique AND id=(x->>'serviceId')::uuid AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'service_inactive' USING ERRCODE='22023'; END IF;
  IF s.price_mode='quote' AND NOT own THEN RAISE EXCEPTION 'quote_owner_required' USING ERRCODE='42501'; END IF;
  IF s.price_mode<>'quote' AND (x->>'price')::int IS DISTINCT FROM s.price THEN RAISE EXCEPTION 'price_changed' USING ERRCODE='22023'; END IF;
  price_v=CASE WHEN s.price_mode='quote' THEN (x->>'price')::int ELSE s.price END;
  IF price_v IS NULL OR price_v NOT BETWEEN 0 AND 100000000 THEN RAISE EXCEPTION 'invalid_price' USING ERRCODE='22023'; END IF;
  fid=(x->>'familyId')::uuid;mid=(x->>'measurementId')::uuid;due_v=(x->>'due')::date;
  SELECT * INTO f FROM tailo.customer_family WHERE boutique_id=p_boutique AND customer_id=cid AND id=fid AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'family_access_required' USING ERRCODE='42501'; END IF;
  IF mid IS NOT NULL AND NOT EXISTS(SELECT 1 FROM tailo.customer_measurements WHERE boutique_id=p_boutique AND customer_id=cid AND family_id=fid AND id=mid AND branch_id=bid AND (s.template_id IS NULL OR template_id=s.template_id)) THEN RAISE EXCEPTION 'measurement_mismatch' USING ERRCODE='22023'; END IF;
  IF due_v IS NULL OR due_v<today+(p->>'leadDays')::int OR due_v>today+730 THEN RAISE EXCEPTION 'invalid_due_date' USING ERRCODE='22023'; END IF;
  SELECT coalesce(sum(CASE WHEN p->>'capacityMode'='points' THEN si.points ELSE 1 END),0) INTO used FROM tailo.stitching_items si JOIN tailo.stitching_orders so ON so.boutique_id=si.boutique_id AND so.id=si.order_id WHERE si.boutique_id=p_boutique AND so.branch_id=bid AND NOT so.cancelled AND si.due=due_v AND (p->>'capacityMode'<>'category' OR si.category=s.category);
  IF used+(CASE WHEN p->>'capacityMode'='points' THEN s.points ELSE 1 END)>(p->>'capacityLimit')::int THEN RAISE EXCEPTION 'capacity_exceeded' USING ERRCODE='22023'; END IF;
  INSERT INTO tailo.stitching_items(boutique_id,order_id,customer_id,family_id,family_name,service_id,service_name,category,price_mode,template_id,measurement_id,price,points,design,fabric,due,fabric_ready,design_ready,notes)
  VALUES(p_boutique,oid,cid,fid,f.name,s.id,s.name,s.category,s.price_mode,s.template_id,mid,price_v,s.points,coalesce(x->>'design',''),x->>'fabric',due_v,coalesce((x->>'fabricReady')::boolean,false),coalesce((x->>'designReady')::boolean,false),coalesce(x->>'notes',''));
  total_price=total_price+price_v;
 END LOOP;
 IF disc>total_price OR total_price>1000000000 THEN RAISE EXCEPTION 'invalid_discount' USING ERRCODE='22023'; END IF;
 UPDATE tailo.stitching_orders SET total=total_price-disc,confirmed=(p->>'confirmation'='automatic' AND (p->>'paymentGate'<>'confirm' OR tailo.v105_gate(p,(total_price-disc)::int)=0)) WHERE boutique_id=p_boutique AND id=oid;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(p_boutique,oid,'created',jsonb_build_object('total',total_price-disc),a);
 RETURN jsonb_build_object('id',oid);
 END IF;
 SELECT * INTO o FROM tailo.stitching_orders WHERE boutique_id=p_boutique AND id=oid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_boutique,o.branch_id,p_action<>'detail') THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501'; END IF;
 p=o.policy; SELECT coalesce(sum(amount),0) INTO paid FROM tailo.stitching_payments WHERE boutique_id=p_boutique AND order_id=oid;
 IF p_action='detail' THEN
 RETURN jsonb_build_object('order',to_jsonb(o),'paid',paid,'items',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT si.*,m.version measurement_version,m.readings,v.fields,v.unit FROM tailo.stitching_items si LEFT JOIN tailo.customer_measurements m ON m.boutique_id=si.boutique_id AND m.id=si.measurement_id LEFT JOIN tailo.measurement_template_versions v ON v.boutique_id=m.boutique_id AND v.id=m.template_version_id WHERE si.boutique_id=p_boutique AND si.order_id=oid ORDER BY si.due,si.id) z),'payments',CASE WHEN own THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT amount,method,reference,recorded_at FROM tailo.stitching_payments WHERE boutique_id=p_boutique AND order_id=oid ORDER BY recorded_at) z) ELSE '[]'::jsonb END,'events',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT action,details,at,item_id FROM tailo.stitching_events WHERE boutique_id=p_boutique AND order_id=oid ORDER BY at DESC LIMIT 100) z));
 END IF;
 IF o.cancelled THEN RAISE EXCEPTION 'order_cancelled' USING ERRCODE='22023'; END IF;
 IF p_action='cancel' THEN
 IF NOT own OR paid<>0 OR EXISTS(SELECT 1 FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=oid AND stage<>0) OR length(trim(coalesce(p_data->>'reason',''))) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'cancel_not_allowed' USING ERRCODE='22023'; END IF;
 UPDATE tailo.stitching_orders SET cancelled=true WHERE boutique_id=p_boutique AND id=oid;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(p_boutique,oid,'cancelled',jsonb_build_object('reason',p_data->>'reason'),a); RETURN '{"ok":true}';
 END IF;
 IF p_action='confirm' THEN
 IF p->>'paymentGate'='confirm' AND paid<tailo.v105_gate(p,o.total) THEN RAISE EXCEPTION 'advance_required' USING ERRCODE='22023'; END IF;
 IF NOT o.confirmed THEN UPDATE tailo.stitching_orders SET confirmed=true WHERE boutique_id=p_boutique AND id=oid;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(p_boutique,oid,'confirmed','{}',a); END IF;
 RETURN '{"ok":true}';
 END IF;
 IF p_action='payment' THEN
 IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
 payid=(p_data->>'paymentId')::uuid; amt=(p_data->>'amount')::int;
 IF EXISTS(SELECT 1 FROM tailo.stitching_payments WHERE boutique_id=p_boutique AND id=payid AND order_id=oid AND amount=amt AND method=p_data->>'method' AND reference=coalesce(p_data->>'reference','')) THEN RETURN '{"ok":true}'; END IF;
 IF amt IS NULL OR amt=0 OR paid::bigint+amt NOT BETWEEN 0 AND o.total OR (amt<0 AND length(trim(coalesce(p_data->>'reference','')))=0) OR (p_data->>'method'='upi' AND length(trim(coalesce(p_data->>'reference','')))=0) THEN RAISE EXCEPTION 'invalid_payment' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.stitching_payments VALUES(p_boutique,payid,oid,amt,p_data->>'method',coalesce(p_data->>'reference',''),now(),a);
 IF p->>'confirmation'='automatic' AND p->>'paymentGate'='confirm' AND paid+amt>=tailo.v105_gate(p,o.total) THEN UPDATE tailo.stitching_orders SET confirmed=true WHERE boutique_id=p_boutique AND id=oid; END IF;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(p_boutique,oid,CASE WHEN amt>0 THEN 'payment' ELSE 'refund' END,jsonb_build_object('amount',amt),a);
 RETURN '{"ok":true}';
 END IF;
 iid=(p_data->>'itemId')::uuid;SELECT * INTO i FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=oid AND id=iid;
 IF NOT FOUND OR i.delivered THEN RAISE EXCEPTION 'item_access_required' USING ERRCODE='42501'; END IF;
 IF p_action='readiness' THEN
 IF i.stage<>0 THEN RAISE EXCEPTION 'already_started' USING ERRCODE='22023'; END IF;
 mid=(p_data->>'measurementId')::uuid;
 IF mid IS NOT NULL AND NOT EXISTS(SELECT 1 FROM tailo.customer_measurements WHERE boutique_id=p_boutique AND customer_id=i.customer_id AND family_id=i.family_id AND id=mid AND branch_id=o.branch_id AND (i.template_id IS NULL OR template_id=i.template_id)) THEN RAISE EXCEPTION 'measurement_mismatch' USING ERRCODE='22023'; END IF;
 UPDATE tailo.stitching_items SET measurement_id=mid,fabric_ready=(p_data->>'fabricReady')::boolean,design_ready=(p_data->>'designReady')::boolean WHERE boutique_id=p_boutique AND id=iid;
 ELSIF p_action='advance' THEN
 st=jsonb_array_length(p->'stages');
 IF NOT o.confirmed OR (p_data->>'expectedStage')::int IS DISTINCT FROM i.stage OR i.stage>st+1 THEN RAISE EXCEPTION 'invalid_transition' USING ERRCODE='22023'; END IF;
 IF i.stage=0 AND (((p->>'requireFabric')::boolean AND NOT i.fabric_ready) OR ((p->>'requireDesign')::boolean AND NOT i.design_ready) OR ((p->>'requireMeasurement')::boolean AND i.measurement_id IS NULL) OR paid<tailo.v105_gate(p,o.total)) THEN RAISE EXCEPTION 'readiness_required' USING ERRCODE='22023'; END IF;
 IF i.stage=st+1 THEN UPDATE tailo.stitching_items SET delivered=true WHERE boutique_id=p_boutique AND id=iid;
 ELSE UPDATE tailo.stitching_items SET stage=stage+1 WHERE boutique_id=p_boutique AND id=iid; END IF;
 ELSE RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,item_id,action,details,actor) VALUES(p_boutique,oid,iid,p_action,CASE WHEN p_action='advance' THEN jsonb_build_object('from',i.stage,'to',i.stage+1) ELSE p_data - 'action' END,a);
 RETURN '{"ok":true}';
END $$;
DO $$ DECLARE f record; BEGIN FOR f IN SELECT p.oid::regprocedure signature FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='tailo' AND p.proname LIKE 'v105_%' LOOP EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC',f.signature); END LOOP; END $$;
GRANT EXECUTE ON FUNCTION tailo.v105_orders(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('005_stitching_orders');
COMMIT;
