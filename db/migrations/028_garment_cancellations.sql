-- V124: confirmed garment cancellation, retained charges and complete immutable audit.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='027_report_analysis_dashboard') THEN RAISE EXCEPTION 'Migration 027 required';END IF;END $$;
CREATE TABLE tailo.stitching_cancellation_policies(
 boutique_id uuid NOT NULL,branch_id uuid NOT NULL,mode text NOT NULL CHECK(mode IN ('disabled','before_start','before_delivery')),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(boutique_id,branch_id),FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id)
);
CREATE TABLE tailo.stitching_item_cancellations(
 boutique_id uuid NOT NULL,order_id uuid NOT NULL,id uuid NOT NULL,item_id uuid NOT NULL,actor uuid NOT NULL REFERENCES tailo.platform_users(id),
 mode text NOT NULL CHECK(mode IN ('before_start','before_delivery')),reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 agreed boolean NOT NULL CHECK(agreed),fingerprint text NOT NULL,item_snapshot jsonb NOT NULL,
 discount_share integer NOT NULL CHECK(discount_share>=0),retained_charge integer NOT NULL CHECK(retained_charge>=0),
 old_total integer NOT NULL CHECK(old_total>=0),new_total integer NOT NULL CHECK(new_total>=0 AND new_total<=old_total),
 old_discount integer NOT NULL CHECK(old_discount>=0),new_discount integer NOT NULL CHECK(new_discount>=0),paid integer NOT NULL CHECK(paid>=0 AND paid<=new_total),
 at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,item_id),
 FOREIGN KEY(boutique_id,order_id) REFERENCES tailo.stitching_orders(boutique_id,id)
);
CREATE INDEX stitching_cancellation_order_idx ON tailo.stitching_item_cancellations(boutique_id,order_id,at);
ALTER TABLE tailo.stitching_cancellation_policies ENABLE ROW LEVEL SECURITY;
ALTER TABLE tailo.stitching_item_cancellations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON tailo.stitching_cancellation_policies,tailo.stitching_item_cancellations FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
ALTER TABLE tailo.event_notices DROP CONSTRAINT event_notices_event_code_check;
ALTER TABLE tailo.event_notices ADD CONSTRAINT event_notices_event_code_check CHECK(event_code IN ('registration_pending','registration_approved','registration_rejected','registration_revoked','request_accepted','request_rejected','request_withdrawn','stitch_confirmed','stitch_cancelled','stitch_reopened','stitch_progress','stitch_delivered','stitch_rescheduled','stitch_hold','stitch_draft_amended','stitch_item_cancelled','shop_reserved','shop_paid','shop_collected','shop_cancelled','shop_returned','shop_refund','customer_payment','customer_refund','enrolled','enrollment_changed','fee_payment','fee_refund','assessment_graded','assessment_returned','certificate_issued','certificate_revoked'));
CREATE FUNCTION tailo.v128_cancel_mode(b uuid,br uuid) RETURNS text LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce((SELECT mode FROM tailo.stitching_cancellation_policies WHERE boutique_id=b AND branch_id=br),'disabled')
$$;
CREATE FUNCTION tailo.v128_cancel_quote(b uuid,o uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT jsonb_build_object('mode',tailo.v128_cancel_mode(b,ord.branch_id),
 'version',encode(sha256(convert_to(jsonb_build_object('orderVersion',tailo.v121_draft_version(b,o),'paid',p.paid,'billed',p.billed,'mode',tailo.v128_cancel_mode(b,ord.branch_id),'fees',agg.fees,'cancelledCount',agg.cnt)::text,'UTF8')),'hex'),
 'billed',p.billed,'eligible',ord.confirmed AND NOT ord.cancelled AND NOT p.billed AND agg.num>1 AND br.is_active AND tailo.v128_cancel_mode(b,ord.branch_id)<>'disabled' AND ord.total=agg.gross-ord.discount+agg.fees AND ord.discount<=agg.gross,
 'retainedCharges',agg.fees,
 'items',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',i.id,'allowed',NOT i.delivered AND (i.stage=0 OR tailo.v128_cancel_mode(b,ord.branch_id)='before_delivery'),'discountShare',CASE WHEN agg.gross=0 THEN 0 ELSE round(ord.discount::numeric*i.price/agg.gross)::int END,'netValue',i.price-CASE WHEN agg.gross=0 THEN 0 ELSE round(ord.discount::numeric*i.price/agg.gross)::int END) ORDER BY i.id),'[]') FROM tailo.stitching_items i WHERE i.boutique_id=b AND i.order_id=o))
 FROM tailo.stitching_orders ord JOIN tailo.branches br ON br.boutique_id=ord.boutique_id AND br.id=ord.branch_id
 CROSS JOIN LATERAL(SELECT coalesce((SELECT sum(amount) FROM tailo.stitching_payments WHERE boutique_id=b AND order_id=o),0) paid,EXISTS(SELECT 1 FROM tailo.finance_bills WHERE boutique_id=b AND source='stitching' AND source_id=o) billed)p
 CROSS JOIN LATERAL(SELECT count(*) num,coalesce(sum(price),0) gross,(SELECT coalesce(sum(retained_charge),0) FROM tailo.stitching_item_cancellations WHERE boutique_id=b AND order_id=o) fees,(SELECT count(*) FROM tailo.stitching_item_cancellations WHERE boutique_id=b AND order_id=o) cnt FROM tailo.stitching_items WHERE boutique_id=b AND order_id=o)agg
 WHERE ord.boutique_id=b AND ord.id=o
$$;
CREATE FUNCTION tailo.v128_cancel_item(p_token text,b uuid,d jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;oid uuid;iid uuid;cid uuid;why text;fp text;fee int;share int;net_value int;new_total int;paid int;quote jsonb;line_quote jsonb;
 ord tailo.stitching_orders%ROWTYPE;item tailo.stitching_items%ROWTYPE;previous tailo.stitching_item_cancellations%ROWTYPE;
BEGIN
 a=tailo.v103_require(p_token,b);PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE;a=tailo.v103_require(p_token,b);
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=b AND user_id=a AND status='active' AND membership_type='owner') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(d) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 oid=(d->>'orderId')::uuid;iid=(d->>'itemId')::uuid;cid=(d->>'cancellationId')::uuid;why=btrim(coalesce(d->>'reason',''));
 SELECT * INTO ord FROM tailo.stitching_orders WHERE boutique_id=b AND id=oid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,b,ord.branch_id,true) THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(d->'retainedCharge') IS DISTINCT FROM 'number' OR (d->>'retainedCharge') !~ '^[0-9]{1,10}$' OR cid IS NULL OR iid IS NULL OR length(why) NOT BETWEEN 1 AND 500 OR d->'customerAgreed' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'invalid_item_cancellation' USING ERRCODE='22023';END IF;
 fee=(d->>'retainedCharge')::int;
 fp=encode(sha256(convert_to(d::text,'UTF8')),'hex');
 SELECT * INTO previous FROM tailo.stitching_item_cancellations WHERE boutique_id=b AND id=cid;
 IF FOUND THEN
  IF previous.actor<>a OR previous.order_id<>oid OR previous.item_id<>iid OR previous.fingerprint<>fp THEN RAISE EXCEPTION 'cancellation_conflict' USING ERRCODE='22023';END IF;
  RETURN jsonb_build_object('ok',true,'replayed',true,'newTotal',previous.new_total);
 END IF;
 quote=tailo.v128_cancel_quote(b,oid);
 IF quote->>'version' IS DISTINCT FROM d->>'version' THEN RAISE EXCEPTION 'cancellation_changed' USING ERRCODE='22023';END IF;
 IF coalesce((quote->>'eligible')::boolean,false) IS NOT TRUE THEN RAISE EXCEPTION 'item_cancel_not_allowed' USING ERRCODE='22023';END IF;
 SELECT * INTO item FROM tailo.stitching_items WHERE boutique_id=b AND order_id=oid AND id=iid;
 IF NOT FOUND THEN RAISE EXCEPTION 'item_access_required' USING ERRCODE='42501';END IF;
 SELECT x INTO line_quote FROM jsonb_array_elements(quote->'items') x WHERE x->>'id'=iid::text;
 IF coalesce((line_quote->>'allowed')::boolean,false) IS NOT TRUE THEN RAISE EXCEPTION 'item_cancel_not_allowed' USING ERRCODE='22023';END IF;
 share=(line_quote->>'discountShare')::int;net_value=(line_quote->>'netValue')::int;
 IF fee NOT BETWEEN 0 AND net_value THEN RAISE EXCEPTION 'invalid_cancellation_charge' USING ERRCODE='22023';END IF;
 new_total=ord.total-net_value+fee;
 SELECT coalesce(sum(amount),0) INTO paid FROM tailo.stitching_payments WHERE boutique_id=b AND order_id=oid;
 IF paid>new_total THEN RAISE EXCEPTION 'cancellation_refund_required' USING ERRCODE='22023';END IF;
 -- Active line removal releases capacity and excludes this garment from every existing active workflow/report.
 -- The identical item snapshot is permanently retained first, along with its financial reconciliation.
 INSERT INTO tailo.stitching_item_cancellations(boutique_id,order_id,id,item_id,actor,mode,reason,agreed,fingerprint,item_snapshot,discount_share,retained_charge,old_total,new_total,old_discount,new_discount,paid)
 VALUES(b,oid,cid,iid,a,quote->>'mode',why,true,fp,to_jsonb(item),share,fee,ord.total,new_total,ord.discount,ord.discount-share,paid);
 DELETE FROM tailo.stitching_items WHERE boutique_id=b AND order_id=oid AND id=iid;
 UPDATE tailo.stitching_orders SET total=new_total,discount=ord.discount-share WHERE boutique_id=b AND id=oid;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,item_id,action,details,actor)
 VALUES(b,oid,iid,'item_cancelled',jsonb_build_object('reason',why,'service',item.service_name,'stage',item.stage,'oldTotal',ord.total,'newTotal',new_total,'discountShare',share,'retainedCharge',fee,'customerAgreed',true),a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(b,a,'stitching.item_cancelled','stitching_order',oid);
 PERFORM tailo.v119_customer_notice(b,ord.customer_id,'stitch_item_cancelled','stitching',oid);
 RETURN jsonb_build_object('ok',true,'newTotal',new_total);
END $$;
-- Keep cancelled design photographs protected by the same historical reference rule.
ALTER FUNCTION tailo.v123_photo_unused(uuid,uuid) RENAME TO v123_photo_unused_pre128;
REVOKE ALL ON FUNCTION tailo.v123_photo_unused_pre128(uuid,uuid) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v123_photo_unused(b uuid,i uuid) RETURNS boolean LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT tailo.v123_photo_unused_pre128(b,i)
 AND NOT EXISTS(SELECT 1 FROM tailo.stitching_item_cancellations c CROSS JOIN LATERAL jsonb_array_elements(coalesce(nullif(c.item_snapshot->'design_snapshot'->'options','null'::jsonb),'[]'::jsonb)) x WHERE c.boutique_id=b AND lower(x.value->>'imageId')=i::text)
$$;
-- Preserve every other order action and existing access checks.
ALTER FUNCTION tailo.v105_orders(text,uuid,text,jsonb) RENAME TO v105_orders_pre128;
REVOKE ALL ON FUNCTION tailo.v105_orders_pre128(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v105_orders(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;r jsonb;bid uuid;oid uuid;mode_v text;own boolean;h jsonb;
BEGIN
 IF p_action='item_cancel' THEN RETURN tailo.v128_cancel_item(p_token,p_boutique,p_data);END IF;
 IF p_action IN ('item_cancel_policy','cancel','reopen') THEN
  a=tailo.v103_require(p_token,p_boutique);PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;a=tailo.v103_require(p_token,p_boutique);
  IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a AND status='active' AND membership_type='owner') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
  IF p_action='item_cancel_policy' THEN
   bid=(p_data->>'branchId')::uuid;mode_v=p_data->>'mode';
   IF bid IS NULL OR NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
   IF mode_v IS NULL OR mode_v NOT IN ('disabled','before_start','before_delivery') THEN RAISE EXCEPTION 'invalid_cancellation_policy' USING ERRCODE='22023';END IF;
   INSERT INTO tailo.stitching_cancellation_policies(boutique_id,branch_id,mode,actor) VALUES(p_boutique,bid,mode_v,a)
   ON CONFLICT(boutique_id,branch_id) DO UPDATE SET mode=excluded.mode,actor=excluded.actor,updated_at=clock_timestamp();
   INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_boutique,a,'stitching.cancellation_policy_changed','branch',bid,jsonb_build_object('mode',mode_v));
   RETURN '{"ok":true}';
  END IF;
  oid=(p_data->>'orderId')::uuid;
  SELECT branch_id INTO bid FROM tailo.stitching_orders WHERE boutique_id=p_boutique AND id=oid;
  IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501';END IF;
  IF EXISTS(SELECT 1 FROM tailo.stitching_item_cancellations WHERE boutique_id=p_boutique AND order_id=oid AND (p_action='reopen' OR retained_charge>0)) THEN RAISE EXCEPTION 'cancellation_history_blocks_action' USING ERRCODE='22023';END IF;
 END IF;
 r=tailo.v105_orders_pre128(p_token,p_boutique,p_action,p_data);
 IF p_action='setup' THEN
  r=r||jsonb_build_object('branches',(SELECT coalesce(jsonb_agg(x.value||jsonb_build_object('itemCancellation',tailo.v128_cancel_mode(p_boutique,(x.value->>'id')::uuid)) ORDER BY x.n),'[]') FROM jsonb_array_elements(r->'branches') WITH ORDINALITY x(value,n)));
 ELSIF p_action='detail' THEN
  a=tailo.v103_require(p_token,p_boutique);oid=(p_data->>'orderId')::uuid;
  SELECT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a AND membership_type='owner' AND status='active') INTO own;
  SELECT coalesce(jsonb_agg(z ORDER BY z.at DESC,z.id),'[]') INTO h FROM (SELECT id,item_id,item_snapshot->>'service_name' service_name,item_snapshot->>'family_name' family_name,item_snapshot->>'due' due,(item_snapshot->>'price')::int original_price,(item_snapshot->>'stage')::int stage,discount_share,retained_charge,old_total,new_total,reason,at FROM tailo.stitching_item_cancellations WHERE boutique_id=p_boutique AND order_id=oid) z;
  r=r||jsonb_build_object('cancelledItems',h,'itemCancellation',CASE WHEN own THEN tailo.v128_cancel_quote(p_boutique,oid) ELSE NULL END);
 END IF;
 RETURN r;
END $$;
-- Existing financial obligation totals come from the revised order; include retained charges in future bill lines.
CREATE OR REPLACE VIEW tailo.finance_obligations AS
 SELECT o.boutique_id,o.branch_id,'stitching'::text source,o.id source_id,o.number document,o.customer_name party,o.total::bigint total,o.discount::bigint discount,
 coalesce((SELECT sum(p.amount) FROM tailo.stitching_payments p WHERE p.boutique_id=o.boutique_id AND p.order_id=o.id),0)::bigint paid,
 CASE WHEN o.cancelled THEN 'cancelled' WHEN o.confirmed THEN 'confirmed' ELSE 'pending' END state,o.created_at,
 (SELECT coalesce(jsonb_agg(jsonb_build_object('label',i.service_name,'qty',1,'amount',i.price) ORDER BY i.id),'[]') FROM tailo.stitching_items i WHERE i.boutique_id=o.boutique_id AND i.order_id=o.id) || (SELECT coalesce(jsonb_agg(jsonb_build_object('label','Cancellation charge — '||(c.item_snapshot->>'service_name'),'qty',1,'amount',c.retained_charge) ORDER BY c.at,c.id),'[]') FROM tailo.stitching_item_cancellations c WHERE c.boutique_id=o.boutique_id AND c.order_id=o.id AND c.retained_charge>0) lines
 FROM tailo.stitching_orders o
 UNION ALL
 SELECT e.boutique_id,e.branch_id,'course',e.id,'E-'||upper(replace(e.id::text,'-','')),s.name,e.fee::bigint,e.discount::bigint,
 coalesce((SELECT sum(p.amount) FROM tailo.training_payments p WHERE p.boutique_id=e.boutique_id AND p.enrollment_id=e.id),0)::bigint,e.state,e.created_at,
 jsonb_build_array(jsonb_build_object('label',v.title,'qty',1,'amount',e.fee::bigint+e.discount))
 FROM tailo.training_enrollments e JOIN tailo.training_students s ON s.boutique_id=e.boutique_id AND s.id=e.student_id JOIN tailo.training_course_versions v ON v.boutique_id=e.boutique_id AND v.id=e.version_id
 UNION ALL
 SELECT o.boutique_id,o.branch_id,'shop',o.id,o.code,o.customer_name,(o.total-coalesce((SELECT sum(r.total) FROM tailo.shop_returns r WHERE r.boutique_id=o.boutique_id AND r.order_id=o.id),0))::bigint,0::bigint,
 coalesce((SELECT sum(CASE WHEN p.kind='receipt' THEN p.amount ELSE -p.amount END) FROM tailo.shop_payments p WHERE p.boutique_id=o.boutique_id AND p.order_id=o.id),0)::bigint-coalesce((SELECT sum(r.total) FROM tailo.shop_returns r WHERE r.boutique_id=o.boutique_id AND r.order_id=o.id),0)::bigint,
 CASE WHEN o.state='reserved' AND o.expires_at<=clock_timestamp() THEN 'expired' ELSE o.state END,o.created_at,
 (SELECT coalesce(jsonb_agg(jsonb_build_object('label',l.label,'qty',l.qty,'unit',l.unit,'amount',l.amount) ORDER BY l.sku),'[]') FROM tailo.shop_order_lines l WHERE l.boutique_id=o.boutique_id AND l.order_id=o.id)
 FROM tailo.shop_orders o;
-- Both paged and full operational reports retain cancelled garment history in the cancelled count.
DO $$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v120_reports(text,uuid,text,jsonb)'::regprocedure) INTO original;
 changed=replace(original,$old$   SELECT b.name branch,i.due,count(*) garments,
    count(*) FILTER(WHERE NOT o.cancelled AND NOT o.confirmed) pending,
    count(*) FILTER(WHERE NOT o.cancelled AND o.confirmed AND NOT i.delivered AND NOT i.on_hold) in_progress,
    count(*) FILTER(WHERE NOT o.cancelled AND o.confirmed AND NOT i.delivered AND i.on_hold) held,
    count(*) FILTER(WHERE NOT o.cancelled AND i.delivered) delivered,
    count(*) FILTER(WHERE o.cancelled) cancelled,
    count(*) FILTER(WHERE NOT o.cancelled AND NOT i.delivered AND i.due<today) overdue
   FROM tailo.stitching_items i JOIN tailo.stitching_orders o ON o.boutique_id=i.boutique_id AND o.id=i.order_id
   JOIN tailo.branches b ON b.boutique_id=o.boutique_id AND b.id=o.branch_id
   WHERE i.boutique_id=p_b AND o.branch_id=ANY(branches) AND i.due BETWEEN d1 AND d2 AND strpos(lower(b.name),q)>0
$old$,$new$   SELECT b.name branch,i.due,count(*) garments,
    count(*) FILTER(WHERE NOT (o.cancelled OR i.item_cancelled) AND NOT o.confirmed) pending,
    count(*) FILTER(WHERE NOT (o.cancelled OR i.item_cancelled) AND o.confirmed AND NOT i.delivered AND NOT i.on_hold) in_progress,
    count(*) FILTER(WHERE NOT (o.cancelled OR i.item_cancelled) AND o.confirmed AND NOT i.delivered AND i.on_hold) held,
    count(*) FILTER(WHERE NOT (o.cancelled OR i.item_cancelled) AND i.delivered) delivered,
    count(*) FILTER(WHERE o.cancelled OR i.item_cancelled) cancelled,
    count(*) FILTER(WHERE NOT (o.cancelled OR i.item_cancelled) AND NOT i.delivered AND i.due<today) overdue
   FROM (SELECT boutique_id,order_id,due,delivered,on_hold,false item_cancelled FROM tailo.stitching_items UNION ALL SELECT boutique_id,order_id,(item_snapshot->>'due')::date,false,false,true FROM tailo.stitching_item_cancellations) i JOIN tailo.stitching_orders o ON o.boutique_id=i.boutique_id AND o.id=i.order_id
   JOIN tailo.branches b ON b.boutique_id=o.boutique_id AND b.id=o.branch_id
   WHERE i.boutique_id=p_b AND o.branch_id=ANY(branches) AND i.due BETWEEN d1 AND d2 AND strpos(lower(b.name),q)>0
$new$);
 IF changed=original THEN RAISE EXCEPTION 'Deadline report definition mismatch';END IF;EXECUTE changed;
END $$;
-- Customer order history receives only the cancelled service, family name and retained charge.
DO $$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v113_customer(text,text,text,jsonb)'::regprocedure) INTO original;
 changed=replace(original,$old$FROM tailo.stitching_items WHERE boutique_id=b AND order_id=o.id) i) items$old$,$new$FROM tailo.stitching_items WHERE boutique_id=b AND order_id=o.id) i) items,
 (SELECT coalesce(jsonb_agg(jsonb_build_object('service_name',sc.item_snapshot->>'service_name','family_name',sc.item_snapshot->>'family_name','retained_charge',sc.retained_charge,'at',sc.at) ORDER BY sc.at,sc.id),'[]') FROM tailo.stitching_item_cancellations sc WHERE sc.boutique_id=b AND sc.order_id=o.id) cancelled_items$new$);
 IF changed=original THEN RAISE EXCEPTION 'Customer stitching history definition mismatch';END IF;
 EXECUTE changed;
END $$;
REVOKE ALL ON FUNCTION tailo.v128_cancel_mode(uuid,uuid),tailo.v128_cancel_quote(uuid,uuid),tailo.v128_cancel_item(text,uuid,jsonb),tailo.v123_photo_unused(uuid,uuid),tailo.v105_orders(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v105_orders(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('028_garment_cancellations');
COMMIT;
