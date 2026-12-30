-- V109: opt-in public storefront and verified customer accounts with explicit boutique approval.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='012_subscriptions_notifications') THEN RAISE EXCEPTION 'Migration 012 required';END IF;END $$;
CREATE TABLE tailo.storefront_settings(
 boutique_id uuid PRIMARY KEY REFERENCES tailo.boutiques(id),published boolean NOT NULL DEFAULT false,listed boolean NOT NULL DEFAULT false,
 tagline text NOT NULL DEFAULT '' CHECK(length(tagline)<=200),description text NOT NULL DEFAULT '' CHECK(length(description)<=2000),
 phone text NOT NULL DEFAULT '' CHECK(phone='' OR phone~'^\+[1-9][0-9]{7,14}$'),email text NOT NULL DEFAULT '' CHECK(length(email)<=254),
 address text NOT NULL DEFAULT '' CHECK(length(address)<=1000),hours text NOT NULL DEFAULT '' CHECK(length(hours)<=300),
 stitching boolean NOT NULL DEFAULT false,shop boolean NOT NULL DEFAULT false,registration boolean NOT NULL DEFAULT false,
 CHECK(NOT listed OR published)
);
CREATE TABLE tailo.customer_oauth(
 state_hash text PRIMARY KEY CHECK(state_hash~'^[0-9a-f]{64}$'),browser_hash text NOT NULL CHECK(browser_hash~'^[0-9a-f]{64}$'),
 verifier text NOT NULL,nonce text NOT NULL,slug text NOT NULL CHECK(slug~'^[a-z0-9-]{3,80}$'),expires_at timestamptz NOT NULL
);
-- Shared verified Google identity registry from V106.1; portal cookies and authorization remain separate.
CREATE TABLE tailo.customer_sessions(
 token_hash text PRIMARY KEY CHECK(token_hash~'^[0-9a-f]{64}$'),user_id uuid NOT NULL REFERENCES tailo.learner_google_identity(user_id),
 expires_at timestamptz NOT NULL
);
CREATE TABLE tailo.customer_registrations(
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id),user_id uuid NOT NULL REFERENCES tailo.learner_google_identity(user_id),
 branch_id uuid NOT NULL,name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 200),email text NOT NULL CHECK(length(email)<=254),
 phone text NOT NULL DEFAULT '' CHECK(phone='' OR phone~'^\+[1-9][0-9]{7,14}$'),
 state text NOT NULL CHECK(state IN ('pending','approved','rejected','revoked')),customer_id uuid,
 share_measurements boolean NOT NULL DEFAULT false,consent_at timestamptz NOT NULL DEFAULT now(),updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,user_id),FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id),
 FOREIGN KEY(boutique_id,customer_id) REFERENCES tailo.boutique_customers(boutique_id,id),
 CHECK(state<>'approved' OR customer_id IS NOT NULL)
);
CREATE TABLE tailo.customer_requests(
 boutique_id uuid NOT NULL,id uuid NOT NULL,customer_id uuid NOT NULL,branch_id uuid NOT NULL,
 kind text NOT NULL CHECK(kind IN ('stitching','shop')),state text NOT NULL DEFAULT 'pending' CHECK(state IN ('pending','accepted','rejected','withdrawn')),
 payload jsonb NOT NULL CHECK(jsonb_typeof(payload)='object'),notes text NOT NULL DEFAULT '' CHECK(length(notes)<=1000),
 order_id uuid,decision text NOT NULL DEFAULT '' CHECK(length(decision)<=500),created_at timestamptz NOT NULL DEFAULT now(),updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id),FOREIGN KEY(boutique_id,customer_id) REFERENCES tailo.boutique_customers(boutique_id,id),FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id),
 CHECK(state<>'accepted' OR order_id IS NOT NULL)
);
CREATE INDEX customer_request_lookup ON tailo.customer_requests(boutique_id,customer_id,created_at DESC);
DO $$ DECLARE t text;BEGIN FOREACH t IN ARRAY ARRAY['storefront_settings','customer_oauth','customer_sessions','customer_registrations','customer_requests'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime',t);
END LOOP;END $$;
CREATE FUNCTION tailo.v113_oauth_start(st text,br text,ver text,n text,sl text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM tailo.boutiques WHERE slug=sl AND status='active') THEN RAISE EXCEPTION 'store_not_available' USING ERRCODE='22023';END IF;
 PERFORM pg_advisory_xact_lock(113001);DELETE FROM tailo.customer_oauth WHERE expires_at<=now();
 IF (SELECT count(*) FROM tailo.customer_oauth)>=500 THEN RAISE EXCEPTION 'too_many_signins' USING ERRCODE='53300';END IF;
 INSERT INTO tailo.customer_oauth VALUES(st,br,ver,n,sl,clock_timestamp()+interval '10 minutes');
END $$;
CREATE FUNCTION tailo.v113_oauth_consume(st text,br text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;BEGIN DELETE FROM tailo.customer_oauth WHERE state_hash=st AND browser_hash=br AND expires_at>clock_timestamp() RETURNING jsonb_build_object('verifier',verifier,'nonce',nonce,'slug',slug) INTO r;RETURN r;END $$;
CREATE FUNCTION tailo.v113_begin(p_sub text,p_email text,p_name text,p_token text) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid;n int;
BEGIN
 PERFORM pg_advisory_xact_lock(107002);
 IF EXISTS(SELECT 1 FROM tailo.admin_identity WHERE (google_sub=p_sub AND google_email<>lower(p_email)) OR (google_email=lower(p_email) AND google_sub<>p_sub)) OR EXISTS(SELECT 1 FROM tailo.boutique_identity WHERE (google_sub=p_sub AND email<>lower(p_email)) OR (email=lower(p_email) AND google_sub<>p_sub)) OR EXISTS(SELECT 1 FROM tailo.learner_google_identity WHERE (google_sub=p_sub AND email<>lower(p_email)) OR (email=lower(p_email) AND google_sub<>p_sub)) THEN RETURN false;END IF;
 SELECT count(DISTINCT user_id) INTO n FROM (SELECT user_id FROM tailo.admin_identity WHERE google_sub=p_sub UNION SELECT user_id FROM tailo.boutique_identity WHERE google_sub=p_sub UNION SELECT user_id FROM tailo.learner_google_identity WHERE google_sub=p_sub) z;
 IF n>1 THEN RETURN false;END IF;
 SELECT user_id INTO u FROM (SELECT user_id FROM tailo.admin_identity WHERE google_sub=p_sub UNION SELECT user_id FROM tailo.boutique_identity WHERE google_sub=p_sub UNION SELECT user_id FROM tailo.learner_google_identity WHERE google_sub=p_sub) z LIMIT 1;
 IF u IS NULL THEN INSERT INTO tailo.platform_users(display_name) VALUES(left(CASE WHEN length(trim(p_name))>0 THEN p_name ELSE 'Customer' END,200)) RETURNING id INTO u;END IF;
 IF NOT EXISTS(SELECT 1 FROM tailo.platform_users WHERE id=u AND status='active') THEN RETURN false;END IF;
 INSERT INTO tailo.learner_google_identity VALUES(u,p_sub,lower(p_email)) ON CONFLICT(user_id) DO NOTHING;
 DELETE FROM tailo.customer_sessions WHERE expires_at<=clock_timestamp();
 INSERT INTO tailo.customer_sessions VALUES(p_token,u,clock_timestamp()+interval '8 hours');RETURN true;
END $$;
CREATE FUNCTION tailo.v113_logout(p_token text) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$ DELETE FROM tailo.customer_sessions WHERE token_hash=p_token $$;
CREATE FUNCTION tailo.v113_customer_user(p_token text) RETURNS uuid LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT s.user_id FROM tailo.customer_sessions s JOIN tailo.platform_users u ON u.id=s.user_id WHERE s.token_hash=p_token AND s.expires_at>clock_timestamp() AND u.status='active'
$$;
CREATE FUNCTION tailo.v113_public(p_slug text,p_branch uuid,p_search text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE b uuid;s tailo.storefront_settings%ROWTYPE;v jsonb;allow_shop boolean;allow_stitch boolean;avail jsonb;
BEGIN
 IF length(coalesce(p_search,''))>200 THEN RAISE EXCEPTION 'invalid_search' USING ERRCODE='22023';END IF;
 IF p_slug IS NULL THEN RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT bt.slug,bt.name,sf.tagline,sf.address FROM tailo.boutiques bt JOIN tailo.storefront_settings sf ON sf.boutique_id=bt.id WHERE bt.status='active' AND sf.published AND sf.listed AND (strpos(lower(bt.name),lower(coalesce(p_search,'')))>0 OR strpos(lower(sf.address),lower(coalesce(p_search,'')))>0) ORDER BY bt.name LIMIT 100) z);END IF;
 SELECT id INTO b FROM tailo.boutiques WHERE slug=p_slug AND status='active';
 SELECT * INTO s FROM tailo.storefront_settings WHERE boutique_id=b AND published;
 IF NOT FOUND THEN RETURN NULL;END IF;
 v=tailo.v112_state(b);allow_shop=s.shop AND v->>'state'<>'expired' AND v->'features'?'shop';allow_stitch=s.stitching AND v->>'state'<>'expired' AND v->'features'?'stitching';
 IF p_branch IS NOT NULL AND NOT EXISTS(SELECT 1 FROM tailo.branches WHERE boutique_id=b AND id=p_branch AND is_active) THEN RAISE EXCEPTION 'invalid_branch' USING ERRCODE='22023';END IF;
 RETURN jsonb_build_object('name',(SELECT name FROM tailo.boutiques WHERE id=b),'slug',p_slug,'tagline',s.tagline,'description',s.description,'phone',s.phone,'email',s.email,'address',s.address,'hours',s.hours,
 'registration',s.registration AND v->>'state'<>'expired' AND v->'features'?'customers','stitching',allow_stitch,'shop',allow_shop,
 'branches',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name FROM tailo.branches WHERE boutique_id=b AND is_active ORDER BY is_default DESC,name) z),
 'services',CASE WHEN allow_stitch THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name,category,price_mode,CASE WHEN price_mode='quote' THEN NULL ELSE price END price FROM tailo.stitching_services WHERE boutique_id=b AND active AND (strpos(lower(name),lower(coalesce(p_search,'')))>0 OR strpos(lower(category),lower(coalesce(p_search,'')))>0) ORDER BY name LIMIT 200) z) ELSE '[]'::jsonb END,
 'products',CASE WHEN allow_shop AND p_branch IS NOT NULL THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT v.id,v.label,v.unit,v.selling_price,p.name product,p.description,c.name category,(tailo.v110_shop_balance(b,p_branch,v.id)->>'available')::numeric>0 in_stock FROM tailo.shop_variants v JOIN tailo.shop_products p ON p.boutique_id=v.boutique_id AND p.id=v.product_id JOIN tailo.shop_categories c ON c.boutique_id=p.boutique_id AND c.id=p.category_id WHERE v.boutique_id=b AND v.active AND p.active AND c.active AND (strpos(lower(p.name),lower(coalesce(p_search,'')))>0 OR strpos(lower(v.label),lower(coalesce(p_search,'')))>0 OR strpos(lower(c.name),lower(coalesce(p_search,'')))>0) ORDER BY p.name,v.label LIMIT 200) z) ELSE '[]'::jsonb END);
END $$;
CREATE FUNCTION tailo.v113_new_allowed(p_b uuid,feature text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v jsonb;
BEGIN
 PERFORM 1 FROM tailo.boutiques WHERE id=p_b AND status='active' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'store_not_available' USING ERRCODE='42501';END IF;
 v=tailo.v112_state(p_b);
 IF v->>'state'='expired' OR NOT(v->'features'?feature) THEN RAISE EXCEPTION 'store_not_available' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM tailo.storefront_settings WHERE boutique_id=p_b AND published AND CASE feature WHEN 'customers' THEN registration WHEN 'stitching' THEN stitching WHEN 'shop' THEN shop ELSE false END) THEN RAISE EXCEPTION 'store_not_available' USING ERRCODE='42501';END IF;
END $$;
CREATE FUNCTION tailo.v113_customer(p_token text,p_slug text,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;b uuid;r tailo.customer_registrations%ROWTYPE; c tailo.customer_details%ROWTYPE; x uuid;bid uuid; y jsonb;lines jsonb:='[]';v record;qty numeric;due_v date;kind_v text;notes_v text;family_id_v uuid;email_v text;qname text;phone_v text;today date:=tailo.v112_today();
BEGIN
 a=tailo.v113_customer_user(p_token);IF a IS NULL THEN IF p_action='session' THEN RETURN '{"state":"anonymous"}'; ELSE RAISE EXCEPTION 'customer_signin_required' USING ERRCODE='28000';END IF;END IF;
 SELECT id INTO b FROM tailo.boutiques WHERE slug=p_slug AND status='active';IF b IS NULL THEN RAISE EXCEPTION 'store_not_available' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 IF p_action IN ('register','request','withdraw') THEN PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE; a=tailo.v113_customer_user(p_token);IF a IS NULL THEN RAISE EXCEPTION 'customer_signin_required' USING ERRCODE='28000';END IF;END IF;
 SELECT * INTO r FROM tailo.customer_registrations WHERE boutique_id=b AND user_id=a;
 SELECT email INTO email_v FROM tailo.learner_google_identity WHERE user_id=a;
 SELECT display_name INTO qname FROM tailo.platform_users WHERE id=a;
 IF r.state='approved' THEN SELECT d.* INTO c FROM tailo.customer_details d JOIN tailo.boutique_customers bc ON bc.boutique_id=d.boutique_id AND bc.id=d.customer_id WHERE d.boutique_id=b AND d.customer_id=r.customer_id AND bc.user_id=a AND bc.status='active' AND d.consent_recorded;END IF;
 IF p_action='session' THEN RETURN jsonb_build_object('state','authenticated','name',qname,'email',email_v,'boutique',(SELECT name FROM tailo.boutiques WHERE id=b),'registration',CASE WHEN r.state='approved' AND c.customer_id IS NULL THEN 'unavailable' ELSE coalesce(r.state,'none') END,'branchId',r.branch_id,'customerCode',c.customer_code,'shareMeasurements',coalesce(r.share_measurements,false));END IF;
 IF p_action='register' THEN
 PERFORM tailo.v113_new_allowed(b,'customers');
 IF r.state IN ('pending','approved') THEN RAISE EXCEPTION 'registration_exists' USING ERRCODE='22023';END IF;
 bid=(p_data->>'branchId')::uuid;phone_v=btrim(coalesce(p_data->>'phone',''));
 IF NOT EXISTS(SELECT 1 FROM tailo.branches WHERE boutique_id=b AND id=bid AND is_active) OR (p_data->>'consent')::boolean IS DISTINCT FROM true THEN RAISE EXCEPTION 'consent_required' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.customer_registrations(boutique_id,user_id,branch_id,name,email,phone,state) VALUES(b,a,bid,btrim(p_data->>'name'),email_v,phone_v,'pending')
 ON CONFLICT(boutique_id,user_id) DO UPDATE SET branch_id=excluded.branch_id,name=excluded.name,email=excluded.email,phone=excluded.phone,state='pending',customer_id=NULL,share_measurements=false,consent_at=now(),updated_at=now();
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(b,a,'customer.registration_requested','customer_registration',a);
 RETURN '{"ok":true}';
 END IF;
 IF c.customer_id IS NULL THEN RAISE EXCEPTION 'customer_approval_required' USING ERRCODE='42501';END IF;
 IF p_action='profile' THEN RETURN jsonb_build_object('customer',jsonb_build_object('name',c.name,'code',c.customer_code,'phone',c.phone,'email',c.email,'branchId',c.branch_id,'branch',(SELECT name FROM tailo.branches WHERE boutique_id=b AND id=c.branch_id)),
 'family',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name,relationship FROM tailo.customer_family WHERE boutique_id=b AND customer_id=c.customer_id AND active ORDER BY name) z),
 'measurements',CASE WHEN r.share_measurements THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT m.id,f.name family,mt.name_en template,mt.unit,mt.fields,m.readings,m.version,m.measured_on FROM tailo.customer_measurements m JOIN tailo.customer_family f ON f.boutique_id=m.boutique_id AND f.customer_id=m.customer_id AND f.id=m.family_id JOIN tailo.measurement_template_versions mt ON mt.boutique_id=m.boutique_id AND mt.id=m.template_version_id WHERE m.boutique_id=b AND m.customer_id=c.customer_id AND f.active ORDER BY m.created_at DESC LIMIT 100) z) ELSE '[]'::jsonb END);END IF;
 IF p_action='orders' THEN RETURN jsonb_build_object(
 'requests',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,kind,state,payload,notes,decision,created_at,order_id FROM tailo.customer_requests WHERE boutique_id=b AND customer_id=c.customer_id ORDER BY created_at DESC LIMIT 100) z),
 'stitching',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT o.id,o.number,o.total,o.confirmed,o.cancelled,o.created_at,coalesce((SELECT sum(amount) FROM tailo.stitching_payments WHERE boutique_id=b AND order_id=o.id),0) paid,
 (SELECT coalesce(jsonb_agg(i),'[]') FROM (SELECT service_name,family_name,due,delivered,stage,CASE WHEN delivered THEN 'Delivered' WHEN stage=0 THEN 'Awaiting start' WHEN stage<=jsonb_array_length(o.policy->'stages') THEN o.policy->'stages'->>(stage-1) ELSE 'Ready' END stage_name FROM tailo.stitching_items WHERE boutique_id=b AND order_id=o.id) i) items
 FROM tailo.stitching_orders o WHERE o.boutique_id=b AND o.customer_id=c.customer_id ORDER BY o.created_at DESC LIMIT 100) z),
 'shop',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT o.id,o.code,o.total,CASE WHEN o.state='reserved' AND o.expires_at<=now() THEN 'expired' ELSE o.state END state,o.created_at,o.expires_at,coalesce((SELECT sum(CASE kind WHEN 'receipt' THEN amount ELSE -amount END) FROM tailo.shop_payments WHERE boutique_id=b AND order_id=o.id),0) paid,
 (SELECT coalesce(jsonb_agg(i),'[]') FROM (SELECT sl.label,sl.qty,sl.unit,sl.amount FROM tailo.shop_order_lines sl WHERE sl.boutique_id=b AND sl.order_id=o.id) i) items FROM tailo.shop_orders o WHERE o.boutique_id=b AND o.customer_id=c.customer_id ORDER BY o.created_at DESC LIMIT 100) z),
 'payments',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT l.source,l.document,l.entry_date,l.amount,l.method,l.kind FROM tailo.finance_ledger l WHERE l.boutique_id=b AND ((l.source='stitching' AND EXISTS(SELECT 1 FROM tailo.stitching_orders o WHERE o.boutique_id=b AND o.id=l.source_id AND o.customer_id=c.customer_id)) OR (l.source='shop' AND EXISTS(SELECT 1 FROM tailo.shop_orders o WHERE o.boutique_id=b AND o.id=l.source_id AND o.customer_id=c.customer_id))) ORDER BY l.at DESC LIMIT 200) z));END IF;
 IF p_action='withdraw' THEN UPDATE tailo.customer_requests SET state='withdrawn',updated_at=now() WHERE boutique_id=b AND customer_id=c.customer_id AND id=(p_data->>'id')::uuid AND state='pending';IF NOT FOUND THEN RAISE EXCEPTION 'request_not_pending' USING ERRCODE='22023';END IF;RETURN '{"ok":true}';END IF;
 IF p_action='request' THEN
 x=(p_data->>'id')::uuid;kind_v=p_data->>'kind';notes_v=btrim(coalesce(p_data->>'notes',''));
 IF x IS NULL OR kind_v NOT IN ('shop','stitching') OR kind_v IS NULL THEN RAISE EXCEPTION 'invalid_request' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.customer_requests WHERE boutique_id=b AND id=x AND customer_id=c.customer_id) THEN RETURN '{"ok":true}';END IF;
 PERFORM tailo.v113_new_allowed(b,kind_v);
 IF NOT EXISTS(SELECT 1 FROM tailo.branches WHERE boutique_id=b AND id=c.branch_id AND is_active) THEN RAISE EXCEPTION 'invalid_branch' USING ERRCODE='22023';END IF;
 IF (SELECT count(*) FROM tailo.customer_requests WHERE boutique_id=b AND customer_id=c.customer_id AND state='pending')>=20 THEN RAISE EXCEPTION 'too_many_requests' USING ERRCODE='22023';END IF;
 IF kind_v='stitching' THEN
 SELECT id,name,price_mode,price INTO v FROM tailo.stitching_services WHERE boutique_id=b AND id=(p_data->>'serviceId')::uuid AND active;
 family_id_v=(p_data->>'familyId')::uuid;due_v=(p_data->>'due')::date;
 IF NOT FOUND OR due_v NOT BETWEEN today AND today+730 OR due_v IS NULL OR NOT EXISTS(SELECT 1 FROM tailo.customer_family WHERE boutique_id=b AND customer_id=c.customer_id AND id=family_id_v AND active) THEN RAISE EXCEPTION 'invalid_request' USING ERRCODE='22023';END IF;
 y=jsonb_build_object('serviceId',v.id,'service',v.name,'priceMode',v.price_mode,'price',CASE WHEN v.price_mode='quote' THEN NULL ELSE v.price END,'familyId',family_id_v,'family',(SELECT name FROM tailo.customer_family WHERE boutique_id=b AND customer_id=c.customer_id AND id=family_id_v),'due',due_v);
 ELSE
 IF jsonb_typeof(p_data->'lines') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'lines') NOT BETWEEN 1 AND 20 THEN RAISE EXCEPTION 'invalid_request' USING ERRCODE='22023';END IF;
 IF (SELECT count(DISTINCT z->>'variantId') FROM jsonb_array_elements(p_data->'lines') z)<>jsonb_array_length(p_data->'lines') THEN RAISE EXCEPTION 'invalid_request' USING ERRCODE='22023';END IF;
 FOR y IN SELECT value FROM jsonb_array_elements(p_data->'lines') LOOP
 SELECT v0.id,v0.label,v0.unit,v0.selling_price,p.name product INTO v FROM tailo.shop_variants v0 JOIN tailo.shop_products p ON p.boutique_id=v0.boutique_id AND p.id=v0.product_id JOIN tailo.shop_categories ca ON ca.boutique_id=p.boutique_id AND ca.id=p.category_id WHERE v0.boutique_id=b AND v0.id=(y->>'variantId')::uuid AND v0.active AND p.active AND ca.active;
 qty=(y->>'qty')::numeric;
 IF NOT FOUND OR qty IS NULL OR NOT tailo.v110_shop_qty(v.unit,qty) OR qty>(tailo.v110_shop_balance(b,c.branch_id,v.id)->>'available')::numeric OR (y->>'expectedPrice')::int IS DISTINCT FROM v.selling_price THEN RAISE EXCEPTION 'price_or_stock_changed' USING ERRCODE='22023';END IF;
 lines=lines||jsonb_build_array(jsonb_build_object('variantId',v.id,'label',v.product||' · '||v.label,'unit',v.unit,'qty',qty,'expectedPrice',v.selling_price));
 END LOOP;y=jsonb_build_object('lines',lines);
 END IF;
 INSERT INTO tailo.customer_requests(boutique_id,id,customer_id,branch_id,kind,payload,notes) VALUES(b,x,c.customer_id,c.branch_id,kind_v,y,notes_v);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(b,a,'customer.requested','customer_request',x);
 RETURN '{"ok":true}';
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
CREATE FUNCTION tailo.v113_manage(p_token text,p_b uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;own boolean;stitch boolean;shop_v boolean; r tailo.customer_registrations%ROWTYPE; req tailo.customer_requests%ROWTYPE;c tailo.customer_details%ROWTYPE;s tailo.stitching_services%ROWTYPE;
 x uuid;cid uuid;decision_v text;price_v int;due_v date; q text; result jsonb; share_v boolean;
BEGIN
 a=tailo.v103_require(p_token,p_b);
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 IF p_action IN ('settings_save','registration_decide','sharing','request_decide') THEN PERFORM 1 FROM tailo.boutiques WHERE id=p_b FOR UPDATE;a=tailo.v103_require(p_token,p_b);END IF;
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_b AND user_id=a AND status='active';
 SELECT own OR EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=p_b AND mr.user_id=a AND rp.permission_code='orders.manage'),own OR EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=p_b AND mr.user_id=a AND rp.permission_code='products.manage') INTO stitch,shop_v;
 IF p_action='setup' THEN
 IF NOT(own OR stitch OR shop_v) THEN RAISE EXCEPTION 'permission_required' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('owner',own,'stitching',stitch,'shop',shop_v,'slug',(SELECT slug FROM tailo.boutiques WHERE id=p_b),
 'settings',CASE WHEN own THEN coalesce((SELECT to_jsonb(sf) FROM tailo.storefront_settings sf WHERE sf.boutique_id=p_b),'{}') ELSE '{}'::jsonb END,
 'registrations',CASE WHEN own THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT r0.user_id,r0.name,r0.email,r0.phone,r0.state,r0.customer_id,r0.share_measurements,r0.branch_id,br.name branch,r0.consent_at FROM tailo.customer_registrations r0 JOIN tailo.branches br ON br.boutique_id=r0.boutique_id AND br.id=r0.branch_id WHERE r0.boutique_id=p_b ORDER BY (r0.state='pending') DESC,r0.updated_at DESC LIMIT 200) z) ELSE '[]'::jsonb END,
 'requests',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT r0.id,r0.kind,r0.state,r0.payload,r0.notes,r0.decision,r0.created_at,r0.order_id,d.name customer,br.name branch FROM tailo.customer_requests r0 JOIN tailo.customer_details d ON d.boutique_id=r0.boutique_id AND d.customer_id=r0.customer_id JOIN tailo.branches br ON br.boutique_id=r0.boutique_id AND br.id=r0.branch_id WHERE r0.boutique_id=p_b AND tailo.v104_branch_allowed(a,p_b,r0.branch_id,false) AND ((r0.kind='stitching' AND stitch) OR (r0.kind='shop' AND shop_v)) ORDER BY (r0.state='pending') DESC,r0.created_at DESC LIMIT 200) z));
 END IF;
 IF p_action IN ('settings_save','registration_decide','sharing','link_search') AND NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF p_action='settings_save' THEN
 INSERT INTO tailo.storefront_settings VALUES(p_b,(p_data->>'published')::boolean,(p_data->>'listed')::boolean,btrim(coalesce(p_data->>'tagline','')),btrim(coalesce(p_data->>'description','')),btrim(coalesce(p_data->>'phone','')),btrim(coalesce(p_data->>'email','')),btrim(coalesce(p_data->>'address','')),btrim(coalesce(p_data->>'hours','')),(p_data->>'stitching')::boolean,(p_data->>'shop')::boolean,(p_data->>'registration')::boolean)
 ON CONFLICT(boutique_id) DO UPDATE SET published=excluded.published,listed=excluded.listed,tagline=excluded.tagline,description=excluded.description,phone=excluded.phone,email=excluded.email,address=excluded.address,hours=excluded.hours,stitching=excluded.stitching,shop=excluded.shop,registration=excluded.registration;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_b,a,'storefront.settings','boutique',p_b);RETURN '{"ok":true}';
 END IF;
 IF p_action IN ('registration_decide','sharing','link_search') THEN
 x=(p_data->>'userId')::uuid;SELECT * INTO r FROM tailo.customer_registrations WHERE boutique_id=p_b AND user_id=x;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_b,r.branch_id,p_action<>'link_search') THEN RAISE EXCEPTION 'registration_access_required' USING ERRCODE='42501';END IF;
 IF p_action='link_search' THEN
 q=btrim(coalesce(p_data->>'search',''));IF length(q) NOT BETWEEN 1 AND 200 THEN RETURN '[]'::jsonb;END IF;
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT d.customer_id id,d.customer_code code,d.name,d.email FROM tailo.customer_details d JOIN tailo.boutique_customers bc ON bc.boutique_id=d.boutique_id AND bc.id=d.customer_id WHERE d.boutique_id=p_b AND d.branch_id=r.branch_id AND bc.status='active' AND bc.user_id IS NULL AND d.consent_recorded AND (d.email='' OR lower(d.email)=lower(r.email)) AND (strpos(lower(d.customer_code),lower(q))>0 OR strpos(lower(d.name),lower(q))>0) ORDER BY d.name LIMIT 20) z);
 END IF;
 IF p_action='sharing' THEN
 share_v=(p_data->>'share')::boolean;
 IF r.state<>'approved' OR share_v IS NULL OR (share_v AND (p_data->>'verified')::boolean IS DISTINCT FROM true) THEN RAISE EXCEPTION 'verification_required' USING ERRCODE='22023';END IF;
 UPDATE tailo.customer_registrations SET share_measurements=share_v,updated_at=now() WHERE boutique_id=p_b AND user_id=x;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_b,a,'customer.measurement_sharing','customer_registration',x,jsonb_build_object('share',share_v));RETURN '{"ok":true}';
 END IF;
 decision_v=p_data->>'decision';
 IF decision_v='revoke' AND r.state='approved' THEN
 UPDATE tailo.boutique_customers SET user_id=NULL WHERE boutique_id=p_b AND id=r.customer_id AND user_id=x;
 UPDATE tailo.customer_registrations SET state='revoked',share_measurements=false,updated_at=now() WHERE boutique_id=p_b AND user_id=x;
 ELSIF decision_v='reject' AND r.state='pending' THEN UPDATE tailo.customer_registrations SET state='rejected',updated_at=now() WHERE boutique_id=p_b AND user_id=x;
 ELSIF decision_v='approve' AND r.state='pending' THEN
 PERFORM tailo.v113_new_allowed(p_b,'customers');
 IF (p_data->>'verified')::boolean IS DISTINCT FROM true THEN RAISE EXCEPTION 'verification_required' USING ERRCODE='22023';END IF;
 cid=(p_data->>'customerId')::uuid;
 IF cid IS NULL THEN
 -- New record via existing registration function. Do not auto-match email/phone.
 IF EXISTS(SELECT 1 FROM tailo.customer_details d WHERE d.boutique_id=p_b AND ((d.email<>'' AND lower(d.email)=lower(r.email)) OR (r.phone<>'' AND d.phone=r.phone))) THEN RAISE EXCEPTION 'existing_customer_check' USING ERRCODE='22023';END IF;
 result=tailo.v104_customers(p_token,p_b,'customer_save',jsonb_build_object('customerId',NULL,'branchId',r.branch_id,'name',r.name,'phone',r.phone,'email',r.email,'address','','consent',true));cid=(result->>'id')::uuid;
 ELSE
 SELECT d.* INTO c FROM tailo.customer_details d JOIN tailo.boutique_customers bc ON bc.boutique_id=d.boutique_id AND bc.id=d.customer_id WHERE d.boutique_id=p_b AND d.customer_id=cid AND d.branch_id=r.branch_id AND bc.status='active' AND bc.user_id IS NULL AND d.consent_recorded AND (d.email='' OR lower(d.email)=lower(r.email));
 IF NOT FOUND THEN RAISE EXCEPTION 'customer_link_conflict' USING ERRCODE='22023';END IF;
 END IF;
 UPDATE tailo.boutique_customers SET user_id=x WHERE boutique_id=p_b AND id=cid AND user_id IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'customer_link_conflict' USING ERRCODE='22023';END IF;
 UPDATE tailo.customer_registrations SET customer_id=cid,state='approved',share_measurements=false,updated_at=now() WHERE boutique_id=p_b AND user_id=x;
 ELSE RAISE EXCEPTION 'registration_state_changed' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_b,a,'customer.registration_'||decision_v,'customer_registration',x,jsonb_build_object('customerId',coalesce(cid,r.customer_id)));
 RETURN '{"ok":true}';
 END IF;
 IF p_action='request_decide' THEN
 x=(p_data->>'id')::uuid;SELECT * INTO req FROM tailo.customer_requests WHERE boutique_id=p_b AND id=x;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_b,req.branch_id,true) OR NOT((req.kind='stitching' AND stitch) OR (req.kind='shop' AND shop_v)) THEN RAISE EXCEPTION 'request_access_required' USING ERRCODE='42501';END IF;
 decision_v=p_data->>'decision';IF req.state='accepted' AND decision_v='accept' THEN RETURN jsonb_build_object('id',req.order_id);END IF;
 IF req.state<>'pending' THEN RAISE EXCEPTION 'request_not_pending' USING ERRCODE='22023';END IF;
 IF decision_v='reject' THEN
 IF length(btrim(coalesce(p_data->>'reason',''))) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'reason_required' USING ERRCODE='22023';END IF;
 UPDATE tailo.customer_requests SET state='rejected',decision=btrim(p_data->>'reason'),updated_at=now() WHERE boutique_id=p_b AND id=x;
 ELSIF decision_v='accept' THEN
 PERFORM tailo.v113_new_allowed(p_b,req.kind);
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_customers bc JOIN tailo.customer_details d ON d.boutique_id=bc.boutique_id AND d.customer_id=bc.id WHERE bc.boutique_id=p_b AND bc.id=req.customer_id AND bc.status='active' AND bc.user_id IS NOT NULL AND d.branch_id=req.branch_id AND d.consent_recorded) THEN RAISE EXCEPTION 'customer_access_required' USING ERRCODE='42501';END IF;
 IF EXISTS(SELECT 1 FROM tailo.shop_orders WHERE boutique_id=p_b AND id=x) OR EXISTS(SELECT 1 FROM tailo.stitching_orders WHERE boutique_id=p_b AND id=x) THEN RAISE EXCEPTION 'order_conflict' USING ERRCODE='22023';END IF;
 IF req.kind='shop' THEN
 result=tailo.v110_shop(p_token,p_b,'order_create',jsonb_build_object('orderId',x,'branchId',req.branch_id,'customerId',req.customer_id,'kind','purchase_request','holdHours',coalesce((p_data->>'holdHours')::int,24),'lines',req.payload->'lines'));
 ELSE
 SELECT * INTO s FROM tailo.stitching_services WHERE boutique_id=p_b AND id=(req.payload->>'serviceId')::uuid AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'service_inactive' USING ERRCODE='22023';END IF;
 price_v=(p_data->>'price')::int;due_v=(p_data->>'due')::date;
 result=tailo.v105_orders(p_token,p_b,'create',jsonb_build_object('orderId',x,'branchId',req.branch_id,'customerId',req.customer_id,'discount',0,'notes',req.notes,
 'items',jsonb_build_array(jsonb_build_object('serviceId',s.id,'familyId',(req.payload->>'familyId')::uuid,'price',price_v,'due',due_v,'fabric','customer','fabricReady',false,'designReady',false,'design','','notes',''))));
 END IF;
 UPDATE tailo.customer_requests SET state='accepted',order_id=(result->>'id')::uuid,updated_at=now() WHERE boutique_id=p_b AND id=x;
 ELSE RAISE EXCEPTION 'invalid_decision' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_b,a,'customer.request_'||decision_v,'customer_request',x);RETURN '{"ok":true}';
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
REVOKE ALL ON FUNCTION tailo.v113_oauth_start(text,text,text,text,text),tailo.v113_oauth_consume(text,text),tailo.v113_begin(text,text,text,text),tailo.v113_logout(text),tailo.v113_customer_user(text),tailo.v113_public(text,uuid,text),tailo.v113_new_allowed(uuid,text),tailo.v113_customer(text,text,text,jsonb),tailo.v113_manage(text,uuid,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tailo.v113_oauth_start(text,text,text,text,text),tailo.v113_oauth_consume(text,text),tailo.v113_begin(text,text,text,text),tailo.v113_logout(text),tailo.v113_public(text,uuid,text),tailo.v113_customer(text,text,text,jsonb),tailo.v113_manage(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('013_customer_storefront');
COMMIT;
