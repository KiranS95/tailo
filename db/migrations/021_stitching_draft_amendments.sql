-- V117: owner-only amendment of pending, unstarted, never-paid, unbilled orders.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='020_operational_reports') THEN RAISE EXCEPTION 'Migration 020 required';END IF;END $$;
CREATE TABLE tailo.stitching_draft_amendments(
 boutique_id uuid NOT NULL,order_id uuid NOT NULL,id uuid NOT NULL,actor uuid NOT NULL REFERENCES tailo.platform_users(id),
 revision integer NOT NULL CHECK(revision>0),kind text NOT NULL CHECK(kind IN ('add','replace','remove','header')),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),agreed boolean NOT NULL CHECK(agreed),
 fingerprint text NOT NULL,before_order jsonb NOT NULL,after_order jsonb NOT NULL,before_item jsonb,after_item jsonb,
 at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,order_id,revision),
 FOREIGN KEY(boutique_id,order_id) REFERENCES tailo.stitching_orders(boutique_id,id)
);
ALTER TABLE tailo.stitching_draft_amendments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON tailo.stitching_draft_amendments FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
-- Add the new generic event label, preserving every existing label.
ALTER TABLE tailo.event_notices DROP CONSTRAINT event_notices_event_code_check;
ALTER TABLE tailo.event_notices ADD CONSTRAINT event_notices_event_code_check CHECK(event_code IN ('registration_pending','registration_approved','registration_rejected','registration_revoked','request_accepted','request_rejected','request_withdrawn','stitch_confirmed','stitch_cancelled','stitch_reopened','stitch_progress','stitch_delivered','stitch_rescheduled','stitch_hold','stitch_draft_amended','shop_reserved','shop_paid','shop_collected','shop_cancelled','shop_returned','shop_refund','customer_payment','customer_refund','enrolled','enrollment_changed','fee_payment','fee_refund','assessment_graded','assessment_returned','certificate_issued','certificate_revoked'));
-- Full current snapshot fingerprint catches header, item, and existing workflow edits.
CREATE FUNCTION tailo.v121_draft_version(b uuid,o uuid) RETURNS text LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT encode(sha256(convert_to(jsonb_build_object('order',to_jsonb(ord),'items',
 (SELECT coalesce(jsonb_agg(to_jsonb(i) ORDER BY i.id),'[]') FROM tailo.stitching_items i WHERE i.boutique_id=b AND i.order_id=o),
 'amendments',(SELECT count(*) FROM tailo.stitching_draft_amendments a WHERE a.boutique_id=b AND a.order_id=o))::text,'UTF8')),'hex')
 FROM tailo.stitching_orders ord WHERE ord.boutique_id=b AND ord.id=o;
$$;
CREATE FUNCTION tailo.v121_draft_eligible(b uuid,o uuid) RETURNS boolean LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT EXISTS(SELECT 1 FROM tailo.stitching_orders ord JOIN tailo.branches br ON br.boutique_id=ord.boutique_id AND br.id=ord.branch_id AND br.is_active
 JOIN tailo.boutique_customers bc ON bc.boutique_id=ord.boutique_id AND bc.id=ord.customer_id AND bc.status='active'
 JOIN tailo.customer_details cd ON cd.boutique_id=ord.boutique_id AND cd.customer_id=ord.customer_id AND cd.branch_id=ord.branch_id AND cd.consent_recorded
 WHERE ord.boutique_id=b AND ord.id=o AND NOT ord.cancelled AND NOT ord.confirmed AND (ord.hold_until IS NULL OR ord.hold_until>clock_timestamp()))
 AND NOT EXISTS(SELECT 1 FROM tailo.stitching_items i WHERE i.boutique_id=b AND i.order_id=o AND (i.stage<>0 OR i.delivered))
 AND NOT EXISTS(SELECT 1 FROM tailo.stitching_payments p WHERE p.boutique_id=b AND p.order_id=o)
 AND NOT EXISTS(SELECT 1 FROM tailo.finance_bills f WHERE f.boutique_id=b AND f.source='stitching' AND f.source_id=o);
$$;
CREATE FUNCTION tailo.v121_draft_amend(p_token text,b uuid,d jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;oid uuid;aid uuid;iid uuid;kind text;why text;fp text;version_v text;rev int;num int;total_v bigint;new_discount int;new_notes text;
 ord tailo.stitching_orders%ROWTYPE;next_ord tailo.stitching_orders%ROWTYPE;old_item tailo.stitching_items%ROWTYPE;next_item tailo.stitching_items%ROWTYPE;
 previous tailo.stitching_draft_amendments%ROWTYPE;s tailo.stitching_services%ROWTYPE;f tailo.customer_family%ROWTYPE;
 x jsonb;ds jsonb;cap jsonb;mat int;price_v bigint;fid uuid;mid uuid;due_v date;
BEGIN
 a=tailo.v103_require(p_token,b);
 -- Same tenant lock used by reservation, payment, membership and invoice operations.
 PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE;a=tailo.v103_require(p_token,b);
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships m WHERE m.boutique_id=b AND m.user_id=a AND m.membership_type='owner' AND m.status='active') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(d) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 oid=(d->>'orderId')::uuid;aid=(d->>'amendmentId')::uuid;kind=d->>'kind';why=btrim(coalesce(d->>'reason',''));version_v=d->>'version';
 SELECT * INTO ord FROM tailo.stitching_orders WHERE boutique_id=b AND id=oid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,b,ord.branch_id,true) THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501';END IF;
 IF aid IS NULL OR kind IS NULL OR kind NOT IN ('add','replace','remove','header') OR length(why) NOT BETWEEN 1 AND 500 OR d->'customerAgreed' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'invalid_amendment' USING ERRCODE='22023';END IF;
 fp=encode(sha256(convert_to(d::text,'UTF8')),'hex');
 SELECT * INTO previous FROM tailo.stitching_draft_amendments WHERE boutique_id=b AND id=aid;
 IF FOUND THEN
  IF previous.order_id<>oid OR previous.actor<>a OR previous.fingerprint<>fp THEN RAISE EXCEPTION 'amendment_conflict' USING ERRCODE='22023';END IF;
  RETURN jsonb_build_object('id',oid,'revision',previous.revision,'replayed',true);
 END IF;
 -- No changes after any payment, confirmation, start, expiry, or issued bill.
 IF NOT tailo.v121_draft_eligible(b,oid) THEN RAISE EXCEPTION 'draft_not_editable' USING ERRCODE='22023';END IF;
 IF version_v IS DISTINCT FROM tailo.v121_draft_version(b,oid) THEN RAISE EXCEPTION 'draft_changed' USING ERRCODE='22023';END IF;
 -- Adding or replacing new garment commitments requires current entitlement. A removal/header edit can resolve an existing pending order.
 IF kind IN ('add','replace') THEN PERFORM tailo.v112_guard(p_token,b,'stitching');END IF;
 SELECT count(*) INTO num FROM tailo.stitching_items WHERE boutique_id=b AND order_id=oid;
 IF (kind='add' AND num>=30) OR (kind='remove' AND num<=1) THEN RAISE EXCEPTION 'invalid_amendment_count' USING ERRCODE='22023';END IF;
 IF kind IN ('replace','remove') THEN
  iid=(d->>'itemId')::uuid;
  SELECT * INTO old_item FROM tailo.stitching_items WHERE boutique_id=b AND order_id=oid AND id=iid;
  IF NOT FOUND THEN RAISE EXCEPTION 'item_access_required' USING ERRCODE='42501';END IF;
 END IF;
 new_discount=coalesce((d->>'discount')::int,ord.discount);new_notes=coalesce(d->>'notes',ord.notes);
 IF new_discount<0 OR length(new_notes)>2000 THEN RAISE EXCEPTION 'invalid_amendment' USING ERRCODE='22023';END IF;
 IF kind IN ('add','replace') THEN
  x=d->'item';
  IF jsonb_typeof(x) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_items' USING ERRCODE='22023';END IF;
  SELECT * INTO s FROM tailo.stitching_services WHERE boutique_id=b AND id=(x->>'serviceId')::uuid AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'service_inactive' USING ERRCODE='22023';END IF;
  ds=tailo.v116_design_quote(b,s.id,coalesce(x->'selections','{}'::jsonb),(x->>'designVersion')::int);
  mat=coalesce((x->>'materialCharge')::int,0);
  IF mat NOT BETWEEN 0 AND 100000000 OR (mat>0 AND s.price_mode='quote') THEN RAISE EXCEPTION 'invalid_material_charge' USING ERRCODE='22023';END IF;
  price_v=CASE WHEN s.price_mode='quote' THEN (x->>'price')::bigint ELSE s.price::bigint+coalesce((ds->>'extra')::bigint,0)+mat END;
  IF price_v IS NULL OR price_v NOT BETWEEN 0 AND 100000000 THEN RAISE EXCEPTION 'invalid_price' USING ERRCODE='22023';END IF;
  IF (x->>'price')::bigint IS DISTINCT FROM price_v THEN RAISE EXCEPTION 'price_changed' USING ERRCODE='22023';END IF;
  IF ds IS NOT NULL THEN ds=ds||jsonb_build_object('base',s.price,'materialCharge',mat,'total',price_v);END IF;
  fid=(x->>'familyId')::uuid;mid=(x->>'measurementId')::uuid;due_v=(x->>'due')::date;
  SELECT * INTO f FROM tailo.customer_family WHERE boutique_id=b AND customer_id=ord.customer_id AND id=fid AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'family_access_required' USING ERRCODE='42501';END IF;
  IF mid IS NOT NULL AND NOT EXISTS(SELECT 1 FROM tailo.customer_measurements WHERE boutique_id=b AND customer_id=ord.customer_id AND family_id=fid AND id=mid AND branch_id=ord.branch_id AND (s.template_id IS NULL OR template_id=s.template_id)) THEN RAISE EXCEPTION 'measurement_mismatch' USING ERRCODE='22023';END IF;
  IF jsonb_typeof(x->'fabricReady') IS DISTINCT FROM 'boolean' OR jsonb_typeof(x->'designReady') IS DISTINCT FROM 'boolean' OR coalesce(x->>'fabric','') NOT IN ('customer','boutique') OR length(coalesce(x->>'design',''))>500 OR length(coalesce(x->>'notes',''))>1000 THEN RAISE EXCEPTION 'invalid_items' USING ERRCODE='22023';END IF;
  -- For a replacement, do not double-count the old reservation. No more than one line changes per amendment.
  cap=tailo.v116_reserve(b,ord.branch_id,due_v,s.category,s.points,CASE WHEN kind='replace' THEN iid ELSE NULL END,true,x->>'overrideReason');
  IF kind='add' THEN
   INSERT INTO tailo.stitching_items(boutique_id,order_id,customer_id,family_id,family_name,service_id,service_name,category,price_mode,template_id,measurement_id,price,points,design,fabric,due,fabric_ready,design_ready,notes,design_snapshot,material_charge)
   VALUES(b,oid,ord.customer_id,fid,f.name,s.id,s.name,s.category,s.price_mode,s.template_id,mid,price_v,s.points,coalesce(x->>'design',''),x->>'fabric',due_v,(x->>'fabricReady')::boolean,(x->>'designReady')::boolean,coalesce(x->>'notes',''),ds,mat) RETURNING * INTO next_item;
  ELSE
   -- Retain garment identity, archive previous values, reset assignment/hold for a replacement.
   UPDATE tailo.stitching_items SET family_id=fid,family_name=f.name,service_id=s.id,service_name=s.name,category=s.category,price_mode=s.price_mode,template_id=s.template_id,
    measurement_id=mid,price=price_v,points=s.points,design=coalesce(x->>'design',''),fabric=x->>'fabric',due=due_v,
    fabric_ready=(x->>'fabricReady')::boolean,design_ready=(x->>'designReady')::boolean,notes=coalesce(x->>'notes',''),design_snapshot=ds,material_charge=mat,
    assigned_tailor=NULL,assigned_tailor_name=NULL,on_hold=false,revision=revision+1
   WHERE boutique_id=b AND order_id=oid AND id=iid RETURNING * INTO next_item;
  END IF;
  IF cap?'override' THEN INSERT INTO tailo.stitching_events(boutique_id,order_id,item_id,action,details,actor) VALUES(b,oid,next_item.id,'capacity_override',cap,a);END IF;
 ELSIF kind='remove' THEN
  -- Removed pending line no longer consumes capacity or appears in active/finance/customer order views.
  -- Its complete prior snapshot remains in the append-only amendment history.
  DELETE FROM tailo.stitching_items WHERE boutique_id=b AND order_id=oid AND id=iid;
 END IF;
 SELECT coalesce(sum(price),0) INTO total_v FROM tailo.stitching_items WHERE boutique_id=b AND order_id=oid;
 IF total_v>1000000000 OR new_discount>total_v THEN RAISE EXCEPTION 'invalid_discount' USING ERRCODE='22023';END IF;
 UPDATE tailo.stitching_orders SET total=total_v-new_discount,discount=new_discount,notes=new_notes WHERE boutique_id=b AND id=oid RETURNING * INTO next_ord;
 SELECT coalesce(max(revision),0)+1 INTO rev FROM tailo.stitching_draft_amendments WHERE boutique_id=b AND order_id=oid;
 INSERT INTO tailo.stitching_draft_amendments(boutique_id,order_id,id,actor,revision,kind,reason,agreed,fingerprint,before_order,after_order,before_item,after_item)
 VALUES(b,oid,aid,a,rev,kind,why,true,fp,to_jsonb(ord),to_jsonb(next_ord),CASE WHEN kind IN ('remove','replace') THEN to_jsonb(old_item) END,CASE WHEN kind IN ('add','replace') THEN to_jsonb(next_item) END);
 INSERT INTO tailo.stitching_events(boutique_id,order_id,item_id,action,details,actor)
 VALUES(b,oid,coalesce(next_item.id,old_item.id),'draft_amended',jsonb_build_object('kind',kind,'reason',why,'revision',rev,'oldTotal',ord.total,'newTotal',next_ord.total,'customerAgreed',true),a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(b,a,'stitching.draft_amended','stitching_order',oid,jsonb_build_object('revision',rev,'kind',kind));
 PERFORM tailo.v119_customer_notice(b,ord.customer_id,'stitch_draft_amended','stitching',oid);
 RETURN jsonb_build_object('id',oid,'revision',rev,'replayed',false);
END $$;
-- Preserve existing wrapper/guard. Extend detail only for an authorized owner; private snapshot helper never granted.
ALTER FUNCTION tailo.v105_orders(text,uuid,text,jsonb) RENAME TO v105_orders_pre121;
REVOKE ALL ON FUNCTION tailo.v105_orders_pre121(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v105_orders(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;a uuid;oid uuid;v text;editable boolean;
BEGIN
 IF p_action='draft_amend' THEN RETURN tailo.v121_draft_amend(p_token,p_boutique,p_data);END IF;
 r=tailo.v105_orders_pre121(p_token,p_boutique,p_action,p_data);
 IF p_action='detail' THEN
  a=tailo.v103_require(p_token,p_boutique);oid=(p_data->>'orderId')::uuid;
  IF EXISTS(SELECT 1 FROM tailo.boutique_memberships m WHERE m.boutique_id=p_boutique AND m.user_id=a AND m.membership_type='owner' AND m.status='active') THEN
   editable=tailo.v121_draft_eligible(p_boutique,oid);v=CASE WHEN editable THEN tailo.v121_draft_version(p_boutique,oid) END;
   r=r||jsonb_build_object('draft',jsonb_build_object('editable',editable,'version',v,'history',
   (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT revision,kind,reason,at,before_order->>'total' old_total,after_order->>'total' new_total,before_order->>'discount' old_discount,after_order->>'discount' new_discount,before_order->>'notes' old_notes,after_order->>'notes' new_notes,
    before_item->>'service_name' old_service,before_item->>'family_name' old_family,before_item->>'due' old_due,before_item->>'price' old_price,
    after_item->>'service_name' new_service,after_item->>'family_name' new_family,after_item->>'due' new_due,after_item->>'price' new_price
    FROM tailo.stitching_draft_amendments WHERE boutique_id=p_boutique AND order_id=oid ORDER BY revision DESC LIMIT 100) z)));
  END IF;
 END IF;
 RETURN r;
END $$;
REVOKE ALL ON FUNCTION tailo.v121_draft_version(uuid,uuid),tailo.v121_draft_eligible(uuid,uuid),tailo.v121_draft_amend(text,uuid,jsonb),tailo.v105_orders(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v105_orders(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('021_stitching_draft_amendments');
COMMIT;
