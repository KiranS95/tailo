-- V108.1 subscription and continuity. No automatic charges. Unassigned tenants retain existing access.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='011_finance_billing_reports') THEN RAISE EXCEPTION 'Migration 011 required';END IF;END $$;
CREATE TABLE tailo.subscription_plans(
 id uuid PRIMARY KEY,name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 120),
 duration_days int NOT NULL CHECK(duration_days BETWEEN 1 AND 3650),trial_days int NOT NULL CHECK(trial_days BETWEEN 0 AND 365),
 grace_days int NOT NULL CHECK(grace_days BETWEEN 0 AND 90),price int NOT NULL CHECK(price BETWEEN 0 AND 100000000),
 branch_limit int NOT NULL CHECK(branch_limit BETWEEN 1 AND 100),
 features text[] NOT NULL CHECK(features <@ ARRAY['customers','stitching','training','shop','finance']::text[]),
 active boolean NOT NULL DEFAULT true,created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX subscription_plan_name ON tailo.subscription_plans(lower(name));
CREATE TABLE tailo.subscription_periods(
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id),id uuid NOT NULL,plan_id uuid NOT NULL REFERENCES tailo.subscription_plans(id),
 plan_name text NOT NULL,starts_on date NOT NULL,ends_on date NOT NULL CHECK(ends_on>=starts_on),grace_days int NOT NULL CHECK(grace_days BETWEEN 0 AND 90),
 branch_limit int NOT NULL CHECK(branch_limit BETWEEN 1 AND 100),features text[] NOT NULL,
 trial boolean NOT NULL,fee int NOT NULL CHECK(fee>=0),actor uuid NOT NULL REFERENCES tailo.platform_users(id),created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,starts_on)
);
CREATE INDEX subscription_period_lookup ON tailo.subscription_periods(boutique_id,ends_on DESC);
CREATE TABLE tailo.subscription_payments(
 boutique_id uuid NOT NULL,id uuid NOT NULL,period_id uuid NOT NULL,amount int NOT NULL CHECK(amount<>0),method text NOT NULL CHECK(method IN ('cash','upi','bank','other')),
 reference text NOT NULL CHECK(length(reference)<=200),actor uuid NOT NULL REFERENCES tailo.platform_users(id),recorded_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id),FOREIGN KEY(boutique_id,period_id) REFERENCES tailo.subscription_periods(boutique_id,id)
);
CREATE TABLE tailo.notification_templates(
 id uuid PRIMARY KEY,name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 120),title text NOT NULL CHECK(length(btrim(title)) BETWEEN 1 AND 160),
 body text NOT NULL CHECK(length(btrim(body)) BETWEEN 1 AND 2000),title_kn text NOT NULL DEFAULT '' CHECK(length(title_kn)<=160),body_kn text NOT NULL DEFAULT '' CHECK(length(body_kn)<=2000),active boolean NOT NULL DEFAULT true
);
CREATE TABLE tailo.boutique_notices(
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id),id uuid NOT NULL,template_id uuid REFERENCES tailo.notification_templates(id),
 audience text NOT NULL CHECK(audience IN ('owner','all')),title text NOT NULL CHECK(length(btrim(title)) BETWEEN 1 AND 160),body text NOT NULL CHECK(length(btrim(body)) BETWEEN 1 AND 2000),
 title_kn text NOT NULL DEFAULT '' CHECK(length(title_kn)<=160),body_kn text NOT NULL DEFAULT '' CHECK(length(body_kn)<=2000),actor uuid NOT NULL REFERENCES tailo.platform_users(id),created_at timestamptz NOT NULL DEFAULT now(),PRIMARY KEY(boutique_id,id)
);
CREATE TABLE tailo.notice_reads(
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id),user_id uuid NOT NULL REFERENCES tailo.platform_users(id),notice_key text NOT NULL CHECK(length(notice_key) BETWEEN 1 AND 100),read_at timestamptz NOT NULL DEFAULT now(),PRIMARY KEY(boutique_id,user_id,notice_key)
);
DO $$ DECLARE t text;BEGIN FOREACH t IN ARRAY ARRAY['subscription_plans','subscription_periods','subscription_payments','notification_templates','boutique_notices','notice_reads'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime',t);
END LOOP;END $$;
CREATE FUNCTION tailo.v112_today() RETURNS date LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$ SELECT (now() AT TIME ZONE 'Asia/Kolkata')::date $$;
-- Current/most recent period, scheduled renewals never override an active term.
CREATE FUNCTION tailo.v112_state(p_b uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE p tailo.subscription_periods%ROWTYPE; d date:=tailo.v112_today(); state_v text; next_v date;
BEGIN
 SELECT * INTO p FROM tailo.subscription_periods WHERE boutique_id=p_b AND starts_on<=d ORDER BY starts_on DESC LIMIT 1;
 IF NOT FOUND THEN RETURN jsonb_build_object('state','unassigned','features',ARRAY['customers','stitching','training','shop','finance'],'branchLimit',100,'today',d); END IF;
 state_v=CASE WHEN d<=p.ends_on THEN CASE WHEN p.trial THEN 'trial' ELSE 'active' END WHEN d<=p.ends_on+p.grace_days THEN 'grace' ELSE 'expired' END;
 SELECT min(starts_on) INTO next_v FROM tailo.subscription_periods WHERE boutique_id=p_b AND starts_on>d;
 RETURN jsonb_build_object('state',state_v,'periodId',p.id,'plan',p.plan_name,'start',p.starts_on,'end',p.ends_on,'graceEnd',p.ends_on+p.grace_days,'features',p.features,'branchLimit',p.branch_limit,'nextStart',next_v,'today',d);
END $$;
CREATE FUNCTION tailo.v112_guard(p_token text,p_b uuid,p_feature text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE s jsonb;
BEGIN
 PERFORM tailo.v103_require(p_token,p_b);PERFORM 1 FROM tailo.boutiques WHERE id=p_b FOR UPDATE;PERFORM tailo.v103_require(p_token,p_b);
 s=tailo.v112_state(p_b);
 IF s->>'state'='expired' THEN RAISE EXCEPTION 'subscription_expired' USING ERRCODE='42501';END IF;
 IF p_feature IS NOT NULL AND NOT(s->'features' ? p_feature) THEN RAISE EXCEPTION 'subscription_feature_unavailable' USING ERRCODE='42501';END IF;
END $$;
CREATE FUNCTION tailo.v112_admin(p_token text,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; b uuid; x uuid; pl tailo.subscription_plans%ROWTYPE; pe tailo.subscription_periods%ROWTYPE; t tailo.notification_templates%ROWTYPE;
 d date:=tailo.v112_today(); start_v date; last_end date; trial_v boolean; features_v text[]; amount_v int; paid_v bigint; method_v text; ref_v text; active_v boolean; audience_v text;
BEGIN
 a=tailo.v102_require_admin(p_token);
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 IF p_action='setup' THEN RETURN jsonb_build_object('today',d,'plans',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT * FROM tailo.subscription_plans ORDER BY name) z),
 'boutiques',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name,status,tailo.v112_state(id) subscription FROM tailo.boutiques ORDER BY name) z),
 'templates',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT * FROM tailo.notification_templates ORDER BY name) z));END IF;
 IF p_action='plan_save' THEN
 x=(p_data->>'id')::uuid;active_v=(p_data->>'active')::boolean;
 SELECT coalesce(array_agg(DISTINCT value),'{}') INTO features_v FROM jsonb_array_elements_text(p_data->'features');
 IF x IS NULL OR active_v IS NULL OR jsonb_typeof(p_data->'features') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'invalid_plan' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.subscription_plans(id,name,duration_days,trial_days,grace_days,price,branch_limit,features,active)
 VALUES(x,btrim(p_data->>'name'),(p_data->>'durationDays')::int,(p_data->>'trialDays')::int,(p_data->>'graceDays')::int,(p_data->>'price')::int,(p_data->>'branchLimit')::int,features_v,active_v)
 ON CONFLICT(id) DO UPDATE SET name=excluded.name,duration_days=excluded.duration_days,trial_days=excluded.trial_days,grace_days=excluded.grace_days,price=excluded.price,branch_limit=excluded.branch_limit,features=excluded.features,active=excluded.active;
 INSERT INTO tailo.audit_events(actor_user_id,event_type,entity_type,entity_id) VALUES(a,'subscription.plan_save','subscription_plan',x);
 RETURN '{"ok":true}';
 END IF;
 IF p_action='template_save' THEN
 x=(p_data->>'id')::uuid;
 INSERT INTO tailo.notification_templates VALUES(x,btrim(p_data->>'name'),btrim(p_data->>'title'),btrim(p_data->>'body'),coalesce(p_data->>'titleKn',''),coalesce(p_data->>'bodyKn',''),(p_data->>'active')::boolean)
 ON CONFLICT(id) DO UPDATE SET name=excluded.name,title=excluded.title,body=excluded.body,title_kn=excluded.title_kn,body_kn=excluded.body_kn,active=excluded.active;
 INSERT INTO tailo.audit_events(actor_user_id,event_type,entity_type,entity_id) VALUES(a,'notification.template_save','notification_template',x);
 RETURN '{"ok":true}';
 END IF;
 b=(p_data->>'boutiqueId')::uuid;
 PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'unknown_boutique' USING ERRCODE='22023';END IF;
 IF p_action='detail' THEN RETURN jsonb_build_object('subscription',tailo.v112_state(b),'periods',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT p.*,(SELECT coalesce(sum(amount),0) FROM tailo.subscription_payments WHERE boutique_id=b AND period_id=p.id) paid FROM tailo.subscription_periods p WHERE p.boutique_id=b ORDER BY starts_on DESC) z),
 'payments',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT * FROM tailo.subscription_payments WHERE boutique_id=b ORDER BY recorded_at DESC LIMIT 500) z),
 'notices',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,title,body,title_kn,body_kn,audience,created_at FROM tailo.boutique_notices WHERE boutique_id=b ORDER BY created_at DESC LIMIT 100) z));END IF;
 IF p_action='assign' THEN
 x=(p_data->>'id')::uuid;trial_v=(p_data->>'trial')::boolean;
 IF x IS NULL OR trial_v IS NULL THEN RAISE EXCEPTION 'invalid_period' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.subscription_periods WHERE boutique_id=b AND id=x AND plan_id=(p_data->>'planId')::uuid AND trial=trial_v) THEN RETURN '{"ok":true}';END IF;
 SELECT * INTO pl FROM tailo.subscription_plans WHERE id=(p_data->>'planId')::uuid AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_plan' USING ERRCODE='22023';END IF;
 SELECT max(ends_on) INTO last_end FROM tailo.subscription_periods WHERE boutique_id=b;
 IF trial_v AND (pl.trial_days=0 OR last_end IS NOT NULL) THEN RAISE EXCEPTION 'trial_not_available' USING ERRCODE='22023';END IF;
 start_v=greatest(d,coalesce(last_end+1,d));
 INSERT INTO tailo.subscription_periods(boutique_id,id,plan_id,plan_name,starts_on,ends_on,grace_days,branch_limit,features,trial,fee,actor)
 VALUES(b,x,pl.id,pl.name,start_v,start_v+(CASE WHEN trial_v THEN pl.trial_days ELSE pl.duration_days END)-1,pl.grace_days,pl.branch_limit,pl.features,trial_v,CASE WHEN trial_v THEN 0 ELSE pl.price END,a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(b,a,'subscription.assigned','subscription_period',x);
 RETURN '{"ok":true}';
 END IF;
 IF p_action='payment' THEN
 x=(p_data->>'id')::uuid;amount_v=(p_data->>'amount')::int;method_v=p_data->>'method';ref_v=btrim(coalesce(p_data->>'reference',''));
 SELECT * INTO pe FROM tailo.subscription_periods WHERE boutique_id=b AND id=(p_data->>'periodId')::uuid;
 IF NOT FOUND OR x IS NULL OR amount_v IS NULL OR amount_v=0 OR method_v NOT IN ('cash','upi','bank','other') OR method_v IS NULL OR ((amount_v<0 OR method_v<>'cash') AND ref_v='') THEN RAISE EXCEPTION 'invalid_payment' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.subscription_payments WHERE boutique_id=b AND id=x AND amount=amount_v AND period_id=pe.id AND method=method_v AND reference=ref_v) THEN RETURN '{"ok":true}';END IF;
 SELECT coalesce(sum(amount),0) INTO paid_v FROM tailo.subscription_payments WHERE boutique_id=b AND period_id=pe.id;
 IF paid_v+amount_v NOT BETWEEN 0 AND pe.fee THEN RAISE EXCEPTION 'invalid_payment' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.subscription_payments VALUES(b,x,pe.id,amount_v,method_v,ref_v,a,now());
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(b,a,'subscription.payment','subscription_period',pe.id,jsonb_build_object('amount',amount_v));
 RETURN '{"ok":true}';
 END IF;
 IF p_action='notice_send' THEN
 x=(p_data->>'id')::uuid;audience_v=p_data->>'audience';
 IF x IS NULL OR audience_v NOT IN ('owner','all') OR audience_v IS NULL THEN RAISE EXCEPTION 'invalid_notice' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.boutique_notices WHERE boutique_id=b AND id=x) THEN RETURN '{"ok":true}';END IF;
 IF p_data->>'templateId' IS NOT NULL THEN
 SELECT * INTO t FROM tailo.notification_templates WHERE id=(p_data->>'templateId')::uuid AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'invalid_template' USING ERRCODE='22023';END IF;
 ELSE t.title=btrim(p_data->>'title');t.body=btrim(p_data->>'body');t.title_kn=coalesce(p_data->>'titleKn','');t.body_kn=coalesce(p_data->>'bodyKn','');END IF;
 INSERT INTO tailo.boutique_notices(boutique_id,id,template_id,audience,title,body,title_kn,body_kn,actor) VALUES(b,x,t.id,audience_v,t.title,t.body,t.title_kn,t.body_kn,a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(b,a,'notification.published','boutique_notice',x);
 RETURN '{"ok":true}';
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
CREATE FUNCTION tailo.v112_renewal_notice(s jsonb) RETURNS jsonb LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT CASE WHEN s->>'state'='expired' THEN jsonb_build_object('key','renewal:'||(s->>'periodId')||':expired','title','Subscription expired','body','New business commitments are restricted. Existing orders, learner access and payment history remain available. Contact KiMis Digital to renew.','title_kn','ಚಂದಾದಾರಿಕೆ ಮುಗಿದಿದೆ','body_kn','ನವೀಕರಣಕ್ಕಾಗಿ KiMis Digital ಸಂಪರ್ಕಿಸಿ.')
 WHEN s->>'state'='grace' AND s->>'nextStart' IS NULL THEN jsonb_build_object('key','renewal:'||(s->>'periodId')||':grace','title','Subscription grace period','body','Renew by '||(s->>'graceEnd')||' to retain new business access.','title_kn','ಚಂದಾದಾರಿಕೆ ನವೀಕರಣ','body_kn','ನವೀಕರಣಕ್ಕಾಗಿ KiMis Digital ಸಂಪರ್ಕಿಸಿ.')
 WHEN s->>'state' IN ('active','trial') AND s->>'nextStart' IS NULL AND (s->>'end')::date-tailo.v112_today()<=7 THEN jsonb_build_object('key','renewal:'||(s->>'periodId')||':due','title','Subscription renewal due','body','Your current period ends on '||(s->>'end')||'. Contact KiMis Digital to renew.','title_kn','ಚಂದಾದಾರಿಕೆ ನವೀಕರಣ','body_kn','ನವೀಕರಣಕ್ಕಾಗಿ KiMis Digital ಸಂಪರ್ಕಿಸಿ.')
 ELSE NULL END
$$;
CREATE FUNCTION tailo.v112_boutique(p_token text,p_b uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; own boolean; s jsonb;n jsonb;k text; ns jsonb;
BEGIN
 a=tailo.v103_require(p_token,p_b);
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_b AND user_id=a AND status='active';
 s=tailo.v112_state(p_b);n=CASE WHEN own THEN tailo.v112_renewal_notice(s) ELSE NULL END;
 IF p_action='read' THEN
 SELECT coalesce(jsonb_agg(z),'[]') INTO ns FROM (SELECT 'notice:'||v.id::text key,v.title,v.body,v.title_kn,v.body_kn,v.created_at,EXISTS(SELECT 1 FROM tailo.notice_reads r WHERE r.boutique_id=p_b AND r.user_id=a AND r.notice_key='notice:'||v.id::text) read FROM tailo.boutique_notices v WHERE v.boutique_id=p_b AND (own OR v.audience='all') ORDER BY v.created_at DESC LIMIT 100) z;
 IF n IS NOT NULL THEN ns=jsonb_build_array(n||jsonb_build_object('read',EXISTS(SELECT 1 FROM tailo.notice_reads WHERE boutique_id=p_b AND user_id=a AND notice_key=n->>'key')))||ns;END IF;
 RETURN jsonb_build_object('subscription',s,'owner',own,'notices',ns,
 'periods',CASE WHEN own THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT p.id,p.plan_name,p.starts_on,p.ends_on,p.trial,p.fee,(SELECT coalesce(sum(amount),0) FROM tailo.subscription_payments WHERE boutique_id=p_b AND period_id=p.id) paid FROM tailo.subscription_periods p WHERE p.boutique_id=p_b ORDER BY p.starts_on DESC) z) ELSE '[]'::jsonb END,
 'payments',CASE WHEN own THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,period_id,amount,method,reference,recorded_at FROM tailo.subscription_payments WHERE boutique_id=p_b ORDER BY recorded_at DESC LIMIT 500) z) ELSE '[]'::jsonb END);
 END IF;
 IF p_action='mark_read' THEN
 k=p_data->>'key';
 IF k IS NULL OR NOT (coalesce(k=n->>'key',false) OR EXISTS(SELECT 1 FROM tailo.boutique_notices v WHERE v.boutique_id=p_b AND (own OR v.audience='all') AND k='notice:'||v.id::text)) THEN RAISE EXCEPTION 'notice_access_required' USING ERRCODE='42501';END IF;
 INSERT INTO tailo.notice_reads(boutique_id,user_id,notice_key) VALUES(p_b,a,k) ON CONFLICT DO NOTHING;
 RETURN '{"ok":true}';
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;

ALTER FUNCTION tailo.v103_workspace(text,uuid,text,jsonb) RENAME TO v103_workspace_pre112;
REVOKE ALL ON FUNCTION tailo.v103_workspace_pre112(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v103_workspace(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;s jsonb;
BEGIN
 PERFORM tailo.v103_require(p_token,p_boutique);
 IF p_action='branch' AND coalesce((p_data->>'active')::boolean,false) AND NOT EXISTS(SELECT 1 FROM tailo.branches WHERE boutique_id=p_boutique AND id=(p_data->>'id')::uuid AND is_active) THEN
  PERFORM tailo.v112_guard(p_token,p_boutique,NULL);
 
  s=tailo.v112_state(p_boutique);
  IF (SELECT count(*) FROM tailo.branches WHERE boutique_id=p_boutique AND is_active)>=(s->>'branchLimit')::int THEN RAISE EXCEPTION 'subscription_branch_limit' USING ERRCODE='42501';END IF;

 END IF;
 r=tailo.v103_workspace_pre112(p_token,p_boutique,p_action,p_data);
 
 IF p_action='read' THEN s=tailo.v112_state(p_boutique);r=jsonb_set(r,'{boutique,branchLimit}',to_jsonb(least((r#>>'{boutique,branchLimit}')::int,(s->>'branchLimit')::int)));r=r||jsonb_build_object('subscription',s);END IF;

 RETURN r;
END $$;
REVOKE ALL ON FUNCTION tailo.v103_workspace(text,uuid,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tailo.v103_workspace(text,uuid,text,jsonb) TO tailo_boutique_runtime;

ALTER FUNCTION tailo.v104_customers(text,uuid,text,jsonb) RENAME TO v104_customers_pre112;
REVOKE ALL ON FUNCTION tailo.v104_customers_pre112(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v104_customers(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;s jsonb;
BEGIN
 PERFORM tailo.v103_require(p_token,p_boutique);
 IF p_action='customer_save' AND p_data->>'customerId' IS NULL THEN
  PERFORM tailo.v112_guard(p_token,p_boutique,'customers');
 
 END IF;
 r=tailo.v104_customers_pre112(p_token,p_boutique,p_action,p_data);
 
 RETURN r;
END $$;
REVOKE ALL ON FUNCTION tailo.v104_customers(text,uuid,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tailo.v104_customers(text,uuid,text,jsonb) TO tailo_boutique_runtime;

ALTER FUNCTION tailo.v105_orders(text,uuid,text,jsonb) RENAME TO v105_orders_pre112;
REVOKE ALL ON FUNCTION tailo.v105_orders_pre112(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v105_orders(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;s jsonb;
BEGIN
 PERFORM tailo.v103_require(p_token,p_boutique);
 IF p_action='create' AND NOT EXISTS(SELECT 1 FROM tailo.stitching_orders WHERE boutique_id=p_boutique AND id=(p_data->>'orderId')::uuid) THEN
  PERFORM tailo.v112_guard(p_token,p_boutique,'stitching');
 
 END IF;
 r=tailo.v105_orders_pre112(p_token,p_boutique,p_action,p_data);
 
 RETURN r;
END $$;
REVOKE ALL ON FUNCTION tailo.v105_orders(text,uuid,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tailo.v105_orders(text,uuid,text,jsonb) TO tailo_boutique_runtime;

ALTER FUNCTION tailo.v106_training(text,uuid,text,jsonb) RENAME TO v106_training_pre112;
REVOKE ALL ON FUNCTION tailo.v106_training_pre112(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v106_training(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;s jsonb;
BEGIN
 PERFORM tailo.v103_require(p_token,p_boutique);
 IF p_action IN ('course_create','course_revise','course_publish','batch_create') OR (p_action='enroll' AND NOT EXISTS(SELECT 1 FROM tailo.training_enrollments WHERE boutique_id=p_boutique AND id=(p_data->>'enrollmentId')::uuid)) OR (p_action='student_save' AND NOT EXISTS(SELECT 1 FROM tailo.training_students WHERE boutique_id=p_boutique AND id=(p_data->>'studentId')::uuid)) THEN
  PERFORM tailo.v112_guard(p_token,p_boutique,'training');
 
 END IF;
 r=tailo.v106_training_pre112(p_token,p_boutique,p_action,p_data);
 
 RETURN r;
END $$;
REVOKE ALL ON FUNCTION tailo.v106_training(text,uuid,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tailo.v106_training(text,uuid,text,jsonb) TO tailo_boutique_runtime;

ALTER FUNCTION tailo.v110_shop(text,uuid,text,jsonb) RENAME TO v110_shop_pre112;
REVOKE ALL ON FUNCTION tailo.v110_shop_pre112(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v110_shop(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;s jsonb;
BEGIN
 PERFORM tailo.v103_require(p_token,p_boutique);
 IF (p_action='order_create' AND NOT EXISTS(SELECT 1 FROM tailo.shop_orders WHERE boutique_id=p_boutique AND id=(p_data->>'orderId')::uuid)) OR (p_action='category_save' AND NOT EXISTS(SELECT 1 FROM tailo.shop_categories WHERE boutique_id=p_boutique AND id=(p_data->>'id')::uuid)) OR (p_action='product_save' AND NOT EXISTS(SELECT 1 FROM tailo.shop_products WHERE boutique_id=p_boutique AND id=(p_data->>'id')::uuid)) OR (p_action='variant_save' AND NOT EXISTS(SELECT 1 FROM tailo.shop_variants WHERE boutique_id=p_boutique AND id=(p_data->>'id')::uuid)) THEN
  PERFORM tailo.v112_guard(p_token,p_boutique,'shop');
 
 END IF;
 r=tailo.v110_shop_pre112(p_token,p_boutique,p_action,p_data);
 
 RETURN r;
END $$;
REVOKE ALL ON FUNCTION tailo.v110_shop(text,uuid,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tailo.v110_shop(text,uuid,text,jsonb) TO tailo_boutique_runtime;

ALTER FUNCTION tailo.v111_finance(text,uuid,text,jsonb) RENAME TO v111_finance_pre112;
REVOKE ALL ON FUNCTION tailo.v111_finance_pre112(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v111_finance(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;s jsonb;
BEGIN
 PERFORM tailo.v103_require(p_token,p_boutique);
 IF p_action='entry' AND NOT EXISTS(SELECT 1 FROM tailo.finance_entries WHERE boutique_id=p_boutique AND id=(p_data->>'id')::uuid) THEN
  PERFORM tailo.v112_guard(p_token,p_boutique,'finance');
 
 END IF;
 r=tailo.v111_finance_pre112(p_token,p_boutique,p_action,p_data);
 
 RETURN r;
END $$;
REVOKE ALL ON FUNCTION tailo.v111_finance(text,uuid,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tailo.v111_finance(text,uuid,text,jsonb) TO tailo_boutique_runtime;

REVOKE ALL ON FUNCTION tailo.v112_today(),tailo.v112_state(uuid),tailo.v112_guard(text,uuid,text),tailo.v112_admin(text,text,jsonb),tailo.v112_renewal_notice(jsonb),tailo.v112_boutique(text,uuid,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tailo.v112_admin(text,text,jsonb) TO tailo_admin_runtime;
GRANT EXECUTE ON FUNCTION tailo.v112_boutique(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('012_subscriptions_notifications');
COMMIT;
