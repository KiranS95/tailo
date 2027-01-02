-- V126: actual boutique-owned material issue, returns, waste and purchase-cost snapshots.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='029_purchase_unit_conversion') THEN RAISE EXCEPTION 'Migration 029 required';END IF;END $$;

CREATE TABLE tailo.garment_material_issues(
 boutique_id uuid NOT NULL,id uuid NOT NULL,order_id uuid NOT NULL,item_id uuid NOT NULL,branch_id uuid NOT NULL,
 variant_id uuid NOT NULL,sku text NOT NULL,label text NOT NULL,unit text NOT NULL,
 qty numeric(15,3) NOT NULL CHECK(tailo.v110_shop_qty(unit,qty)),
 basis_qty numeric,basis_amount numeric,cost bigint,
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(boutique_id,id),
 FOREIGN KEY(boutique_id,order_id) REFERENCES tailo.stitching_orders(boutique_id,id),
 FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id),
 FOREIGN KEY(boutique_id,variant_id) REFERENCES tailo.shop_variants(boutique_id,id),
 CHECK((basis_qty IS NULL AND basis_amount IS NULL AND cost IS NULL) OR (basis_qty>0 AND basis_amount>=0 AND cost>=0 AND cost=round(qty*basis_amount/basis_qty) AND basis_qty IS NOT NULL AND basis_amount IS NOT NULL AND cost IS NOT NULL))
);
CREATE INDEX garment_material_issue_lookup ON tailo.garment_material_issues(boutique_id,item_id,at,id);
CREATE INDEX garment_material_issue_order ON tailo.garment_material_issues(boutique_id,order_id);
CREATE TABLE tailo.garment_material_events(
 boutique_id uuid NOT NULL,id uuid NOT NULL,issue_id uuid NOT NULL,
 kind text NOT NULL CHECK(kind IN ('return','waste','reverse_return','reverse_waste')),
 qty numeric(15,3) NOT NULL CHECK(qty>0),
 -- signed change in retained issued cost (only return/reverse_return affect this).
 cost_delta bigint, target_id uuid,reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,id,issue_id),UNIQUE(boutique_id,target_id),
 FOREIGN KEY(boutique_id,issue_id) REFERENCES tailo.garment_material_issues(boutique_id,id),
 FOREIGN KEY(boutique_id,target_id,issue_id) REFERENCES tailo.garment_material_events(boutique_id,id,issue_id),
 CHECK((kind IN ('return','waste') AND target_id IS NULL) OR (kind IN ('reverse_return','reverse_waste') AND target_id IS NOT NULL)),
 CHECK(cost_delta IS NULL OR (kind='return' AND cost_delta<=0) OR (kind='reverse_return' AND cost_delta>=0) OR (kind IN ('waste','reverse_waste') AND cost_delta=0))
);
CREATE INDEX garment_material_event_lookup ON tailo.garment_material_events(boutique_id,issue_id,at,id);
ALTER TABLE tailo.garment_material_issues ENABLE ROW LEVEL SECURITY;
ALTER TABLE tailo.garment_material_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE tailo.garment_material_issues,tailo.garment_material_events FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;

-- The item_id is an immutable historical identifier: V124 archives and removes
-- cancelled active garments, rather than cascading away physical material history.
CREATE VIEW tailo.garment_material_targets AS
 SELECT i.boutique_id,i.id item_id,o.id order_id,o.branch_id,o.number order_number,i.service_name,i.family_name,i.fabric,
 CASE WHEN o.cancelled THEN 'cancelled' WHEN i.delivered THEN 'delivered' WHEN NOT o.confirmed THEN 'pending' WHEN i.on_hold THEN 'held' ELSE 'confirmed' END status,
 (o.confirmed AND NOT o.cancelled AND NOT i.delivered AND NOT i.on_hold AND i.stage<=1) can_issue,
 i.stage
 FROM tailo.stitching_items i JOIN tailo.stitching_orders o ON o.boutique_id=i.boutique_id AND o.id=i.order_id
 UNION ALL
 SELECT c.boutique_id,c.item_id,o.id,o.branch_id,o.number,c.item_snapshot->>'service_name',c.item_snapshot->>'family_name',c.item_snapshot->>'fabric','cancelled',false,(c.item_snapshot->>'stage')::int
 FROM tailo.stitching_item_cancellations c JOIN tailo.stitching_orders o ON o.boutique_id=c.boutique_id AND o.id=c.order_id;
CREATE VIEW tailo.garment_material_balances AS
 SELECT i.*,
 coalesce(e.returned,0) returned,coalesce(e.wasted,0) wasted,
 CASE WHEN i.cost IS NULL THEN NULL ELSE i.cost+coalesce(e.delta,0) END net_cost
 FROM tailo.garment_material_issues i
 LEFT JOIN LATERAL (
  SELECT sum(CASE kind WHEN 'return' THEN qty WHEN 'reverse_return' THEN -qty ELSE 0 END) returned,
   sum(CASE kind WHEN 'waste' THEN qty WHEN 'reverse_waste' THEN -qty ELSE 0 END) wasted,
   sum(cost_delta) delta FROM tailo.garment_material_events WHERE boutique_id=i.boutique_id AND issue_id=i.id
 ) e ON true;
REVOKE ALL ON TABLE tailo.garment_material_targets,tailo.garment_material_balances FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;

CREATE FUNCTION tailo.v126_material_access(b uuid,a uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=b AND user_id=a AND status='active' AND membership_type='owner')
 OR EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=b AND mr.user_id=a AND rp.permission_code='products.manage')
$$;

-- Historical weighted average net PURCHASE cost per stock unit at the branch.
-- Not perpetual inventory valuation: opening/manual/transfer movements have no
-- supplier invoice evidence. Missing evidence stays NULL, never zero or a guess.
CREATE FUNCTION tailo.v126_purchase_basis(b uuid,br uuid,v uuid) RETURNS TABLE(qty numeric,amount numeric) LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT sum(l.qty-coalesce(r.qty,0)),sum(l.amount-coalesce(r.amount,0))
 FROM tailo.supplier_purchase_lines l JOIN tailo.supplier_purchases p ON p.boutique_id=l.boutique_id AND p.id=l.purchase_id
 LEFT JOIN LATERAL(SELECT sum(c.qty) qty,sum(c.amount) amount FROM tailo.supplier_credit_lines c WHERE c.boutique_id=l.boutique_id AND c.purchase_id=l.purchase_id AND c.variant_id=l.variant_id) r ON true
 WHERE l.boutique_id=b AND p.branch_id=br AND l.variant_id=v
$$;

CREATE FUNCTION tailo.v126_materials(p_token text,b uuid,p_action text,d jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; own boolean; br uuid; item uuid; mid uuid; iid uuid; vid uuid; tgt uuid; q text; off_v int; r text; k text; n numeric; rq numeric; wq numeric; bq numeric; ba numeric; c bigint; delta bigint; after_r numeric;
 g tailo.garment_material_targets%ROWTYPE; v tailo.shop_variants%ROWTYPE; i tailo.garment_material_balances%ROWTYPE; t tailo.garment_material_events%ROWTYPE;
BEGIN
 a=tailo.v103_require(p_token,b);PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE;a=tailo.v103_require(p_token,b);
 IF NOT tailo.v126_material_access(b,a) THEN RAISE EXCEPTION 'products_permission_required' USING ERRCODE='42501';END IF;
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=b AND user_id=a AND status='active';
 IF jsonb_typeof(d) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 br=(d->>'branchId')::uuid; item=(d->>'itemId')::uuid;
 IF br IS NULL OR NOT tailo.v104_branch_allowed(a,b,br,p_action IN ('material_issue','material_adjust')) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
 q=lower(coalesce(d->>'search',''));off_v=coalesce((d->>'offset')::int,0);
 IF length(q)>200 OR off_v NOT BETWEEN 0 AND 1000000 THEN RAISE EXCEPTION 'invalid_search' USING ERRCODE='22023';END IF;
 IF p_action='material_garments' THEN
  RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (
   SELECT gt.item_id,gt.order_id,gt.order_number,gt.service_name,gt.family_name,gt.fabric,gt.status,gt.stage,gt.can_issue
    FROM tailo.garment_material_targets gt WHERE gt.boutique_id=b AND gt.branch_id=br
     AND (gt.can_issue OR EXISTS(SELECT 1 FROM tailo.garment_material_issues mi WHERE mi.boutique_id=b AND mi.item_id=gt.item_id))
     AND (strpos(lower(gt.order_number),q)>0 OR strpos(lower(gt.service_name),q)>0 OR strpos(lower(gt.family_name),q)>0)
    ORDER BY gt.can_issue DESC,gt.order_number,gt.item_id LIMIT 51 OFFSET off_v
   ) z);
 END IF;
 SELECT * INTO g FROM tailo.garment_material_targets x WHERE x.boutique_id=b AND x.branch_id=br AND x.item_id=item;
 IF NOT FOUND THEN RAISE EXCEPTION 'material_garment_access' USING ERRCODE='42501';END IF;
 IF p_action='material_detail' THEN
  RETURN jsonb_build_object('garment',to_jsonb(g)-'boutique_id','owner',own,'branchActive',tailo.v104_branch_allowed(a,b,br,true),
   'summary',(SELECT jsonb_build_object('count',count(*),'knownCost',CASE WHEN own THEN coalesce(sum(x.net_cost),0) ELSE NULL END,'uncosted',CASE WHEN own THEN count(*) FILTER(WHERE x.cost IS NULL AND x.qty>x.returned) ELSE NULL END)
    FROM tailo.garment_material_balances x WHERE x.boutique_id=b AND x.item_id=item),
   'issues',(SELECT coalesce(jsonb_agg(z ORDER BY z.at DESC,z.id),'[]') FROM (
     SELECT x.id,x.variant_id,x.sku,x.label,x.unit,x.qty,x.returned,x.wasted,x.at,x.reason,x.actor,
       u.display_name actor_name,
       CASE WHEN own THEN x.cost ELSE NULL END cost,CASE WHEN own THEN x.net_cost ELSE NULL END net_cost,
       CASE WHEN own THEN x.basis_qty ELSE NULL END basis_qty,CASE WHEN own THEN x.basis_amount ELSE NULL END basis_amount,
       (SELECT coalesce(jsonb_agg(y ORDER BY y.at DESC,y.id),'[]') FROM(
        SELECT e.id,e.kind,e.qty,e.reason,e.at,e.target_id,pu.display_name actor_name,CASE WHEN own THEN e.cost_delta ELSE NULL END cost_delta,
          (e.kind IN ('return','waste') AND NOT EXISTS(SELECT 1 FROM tailo.garment_material_events rev WHERE rev.boutique_id=b AND rev.target_id=e.id)) reversible
        FROM tailo.garment_material_events e JOIN tailo.platform_users pu ON pu.id=e.actor
        WHERE e.boutique_id=b AND e.issue_id=x.id ORDER BY e.at DESC,e.id LIMIT 100
       ) y) events
     FROM tailo.garment_material_balances x JOIN tailo.platform_users u ON u.id=x.actor
     WHERE x.boutique_id=b AND x.item_id=item ORDER BY x.at DESC,x.id LIMIT 51 OFFSET off_v
   ) z));
 END IF;
 mid=(d->>'id')::uuid;r=btrim(d->>'reason');
 IF mid IS NULL OR r IS NULL OR length(r) NOT BETWEEN 1 AND 500 OR d->'confirmed' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'material_confirmation_required' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.garment_material_issues WHERE boutique_id=b AND id=mid)
 OR EXISTS(SELECT 1 FROM tailo.garment_material_events WHERE boutique_id=b AND id=mid)
 OR EXISTS(SELECT 1 FROM tailo.shop_movements WHERE boutique_id=b AND id=mid) THEN RAISE EXCEPTION 'duplicate_material_event' USING ERRCODE='23505';END IF;
 IF p_action='material_issue' THEN
  IF NOT g.can_issue THEN RAISE EXCEPTION 'material_issue_not_allowed' USING ERRCODE='22023';END IF;
  IF d->>'ownership' IS DISTINCT FROM 'boutique' THEN RAISE EXCEPTION 'material_boutique_only' USING ERRCODE='22023';END IF;
  vid=(d->>'variantId')::uuid;n=(d->>'qty')::numeric;
  SELECT sv.* INTO v FROM tailo.shop_variants sv JOIN tailo.shop_products p ON p.boutique_id=sv.boutique_id AND p.id=sv.product_id JOIN tailo.shop_categories ca ON ca.boutique_id=p.boutique_id AND ca.id=p.category_id WHERE sv.boutique_id=b AND sv.id=vid AND sv.active AND p.active AND ca.active;
  IF NOT FOUND OR d->>'unit' IS DISTINCT FROM v.unit OR NOT tailo.v110_shop_qty(v.unit,n) THEN RAISE EXCEPTION 'invalid_material_qty' USING ERRCODE='22023';END IF;
  IF n>(tailo.v110_shop_balance(b,br,vid)->>'available')::numeric THEN RAISE EXCEPTION 'insufficient_stock' USING ERRCODE='22023';END IF;
  SELECT x.qty,x.amount INTO bq,ba FROM tailo.v126_purchase_basis(b,br,vid) x;
  IF bq IS NULL OR bq<=0 OR ba IS NULL OR ba<0 THEN bq=NULL;ba=NULL;c=NULL;ELSE c=round(n*ba/bq)::bigint;END IF;
  INSERT INTO tailo.garment_material_issues(boutique_id,id,order_id,item_id,branch_id,variant_id,sku,label,unit,qty,basis_qty,basis_amount,cost,reason,actor)
    VALUES(b,mid,g.order_id,item,br,vid,v.sku,v.label,v.unit,n,bq,ba,c,r,a);
  INSERT INTO tailo.shop_movements(boutique_id,id,branch_id,variant_id,kind,qty,reason,source_id,actor)
   VALUES(b,mid,br,vid,'consumption',-n,left('Garment issue '||g.order_number||': '||r,500),mid,a);
  k='issue';
 ELSIF p_action='material_adjust' THEN
  iid=(d->>'issueId')::uuid;k=d->>'kind';tgt=(d->>'targetId')::uuid;
  SELECT * INTO i FROM tailo.garment_material_balances WHERE boutique_id=b AND item_id=item AND branch_id=br AND id=iid;
  IF NOT FOUND THEN RAISE EXCEPTION 'material_issue_access' USING ERRCODE='42501';END IF;
  vid=i.variant_id;rq=i.returned;wq=i.wasted;after_r=rq;
  IF k IN ('return','waste') THEN
   n=(d->>'qty')::numeric;
   IF tgt IS NOT NULL OR NOT tailo.v110_shop_qty(i.unit,n) OR n>i.qty-rq-wq THEN RAISE EXCEPTION 'invalid_material_adjustment' USING ERRCODE='22023';END IF;
   IF k='return' THEN after_r=rq+n;END IF;
  ELSIF k IN ('reverse_return','reverse_waste') THEN
   IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
   SELECT * INTO t FROM tailo.garment_material_events WHERE boutique_id=b AND issue_id=iid AND id=tgt;
   IF NOT FOUND OR k<>('reverse_'||t.kind) OR EXISTS(SELECT 1 FROM tailo.garment_material_events WHERE boutique_id=b AND target_id=tgt) THEN RAISE EXCEPTION 'material_reversal_not_allowed' USING ERRCODE='22023';END IF;
   n=t.qty;
   IF k='reverse_return' THEN
    IF n>rq OR n>(tailo.v110_shop_balance(b,br,vid)->>'available')::numeric THEN RAISE EXCEPTION 'insufficient_stock' USING ERRCODE='22023';END IF;
    after_r=rq-n;
   ELSIF n>wq THEN RAISE EXCEPTION 'material_reversal_not_allowed' USING ERRCODE='22023';END IF;
  ELSE RAISE EXCEPTION 'invalid_material_adjustment' USING ERRCODE='22023';END IF;
  IF i.cost IS NULL THEN delta=NULL;
  ELSE delta=(round(i.cost*rq/i.qty)-round(i.cost*after_r/i.qty))::bigint;END IF;
  INSERT INTO tailo.garment_material_events(boutique_id,id,issue_id,kind,qty,cost_delta,target_id,reason,actor)
   VALUES(b,mid,iid,k,n,delta,tgt,r,a);
  IF k IN ('return','reverse_return') THEN
   INSERT INTO tailo.shop_movements(boutique_id,id,branch_id,variant_id,kind,qty,reason,source_id,actor)
    VALUES(b,mid,br,vid,CASE WHEN k='return' THEN 'adjust_in' ELSE 'consumption' END,CASE WHEN k='return' THEN n ELSE -n END,left('Garment '||k||' '||g.order_number||': '||r,500),mid,a);
  END IF;
 ELSE RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,item_id,action,details,actor)
 VALUES(b,g.order_id,item,'material_'||k,jsonb_build_object('quantity',n,'variantId',vid,'materialEventId',mid),a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details)
 VALUES(b,a,'stitching.material_'||k,'garment_material',mid,jsonb_build_object('orderId',g.order_id,'itemId',item,'variantId',vid,'quantity',n,'issueId',coalesce(iid,mid)));
 RETURN jsonb_build_object('ok',true,'id',mid);
END $$;

REVOKE ALL ON FUNCTION tailo.v126_material_access(uuid,uuid),tailo.v126_purchase_basis(uuid,uuid,uuid),tailo.v126_materials(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v126_materials(text,uuid,text,jsonb) TO tailo_boutique_runtime;

-- Reopening a cancelled order creates an editable draft; preserve material-linked
-- item identity by preventing that operation once actual material history exists.
ALTER FUNCTION tailo.v105_orders(text,uuid,text,jsonb) RENAME TO v105_orders_pre126_materials;
REVOKE ALL ON FUNCTION tailo.v105_orders_pre126_materials(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v105_orders(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;r jsonb; oid uuid;br uuid;
BEGIN
 IF p_action='reopen' THEN
  a=tailo.v103_require(p_token,p_boutique);PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;a=tailo.v103_require(p_token,p_boutique);
  oid=(p_data->>'orderId')::uuid;
  SELECT branch_id INTO br FROM tailo.stitching_orders WHERE boutique_id=p_boutique AND id=oid;
  IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_boutique,br,true) THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501';END IF;
  IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a AND status='active' AND membership_type='owner') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
  IF EXISTS(SELECT 1 FROM tailo.garment_material_issues WHERE boutique_id=p_boutique AND order_id=oid) THEN RAISE EXCEPTION 'material_history_blocks_reopen' USING ERRCODE='22023';END IF;
 END IF;
 r=tailo.v105_orders_pre126_materials(p_token,p_boutique,p_action,p_data);
 IF p_action='detail' THEN
  a=tailo.v103_require(p_token,p_boutique);oid=(p_data->>'orderId')::uuid;
  r=r||jsonb_build_object('materialAccess',tailo.v126_material_access(p_boutique,a),
    'hasMaterialHistory',EXISTS(SELECT 1 FROM tailo.garment_material_issues WHERE boutique_id=p_boutique AND order_id=oid));
 END IF;
 RETURN r;
END $$;
REVOKE ALL ON FUNCTION tailo.v105_orders(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v105_orders(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('030_garment_materials');
COMMIT;
