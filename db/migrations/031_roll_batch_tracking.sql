-- V127: opt-in measured roll/batch subledger. The aggregate stock ledger remains authoritative.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='030_garment_materials') THEN RAISE EXCEPTION 'Migration 030 required';END IF;END $$;

CREATE TABLE tailo.roll_tracking(
 boutique_id uuid NOT NULL,branch_id uuid NOT NULL,variant_id uuid NOT NULL,
 mode text NOT NULL CHECK(mode IN ('off','roll','batch')),updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),
 PRIMARY KEY(boutique_id,branch_id,variant_id),
 FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id),
 FOREIGN KEY(boutique_id,variant_id) REFERENCES tailo.shop_variants(boutique_id,id)
);
CREATE TABLE tailo.stock_lots(
 boutique_id uuid NOT NULL,id uuid NOT NULL DEFAULT gen_random_uuid(),branch_id uuid NOT NULL,variant_id uuid NOT NULL,
 code text NOT NULL,label text NOT NULL CHECK(length(btrim(label)) BETWEEN 1 AND 120),batch_ref text NOT NULL DEFAULT '' CHECK(length(batch_ref)<=120),
 origin text NOT NULL CHECK(origin IN ('activation','opening','receipt','adjust_in','return','transfer_in')),
 initial_qty numeric(15,3) NOT NULL CHECK(initial_qty>0),initial_cost bigint CHECK(initial_cost>=0),
 receipt_id uuid,parent_id uuid,source_id uuid,actor uuid NOT NULL REFERENCES tailo.platform_users(id),at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,code),UNIQUE(boutique_id,id,branch_id,variant_id),
 FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id),
 FOREIGN KEY(boutique_id,variant_id) REFERENCES tailo.shop_variants(boutique_id,id),
 FOREIGN KEY(boutique_id,parent_id) REFERENCES tailo.stock_lots(boutique_id,id),
 FOREIGN KEY(boutique_id,receipt_id) REFERENCES tailo.supplier_purchases(boutique_id,id)
);
CREATE INDEX stock_lots_lookup ON tailo.stock_lots(boutique_id,branch_id,variant_id,at,id);
CREATE TABLE tailo.stock_lot_movements(
 boutique_id uuid NOT NULL,id uuid NOT NULL DEFAULT gen_random_uuid(),lot_id uuid NOT NULL,branch_id uuid NOT NULL,variant_id uuid NOT NULL,
 stock_movement_id uuid,qty numeric(15,3) NOT NULL CHECK(qty<>0),kind text NOT NULL,
 source_id uuid,actor uuid NOT NULL REFERENCES tailo.platform_users(id),at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,stock_movement_id,lot_id),
 FOREIGN KEY(boutique_id,lot_id,branch_id,variant_id) REFERENCES tailo.stock_lots(boutique_id,id,branch_id,variant_id),
 FOREIGN KEY(boutique_id,stock_movement_id) REFERENCES tailo.shop_movements(boutique_id,id),
 CHECK((kind='activation' AND stock_movement_id IS NULL AND qty>0) OR (kind<>'activation' AND stock_movement_id IS NOT NULL))
);
CREATE INDEX stock_lot_movements_lookup ON tailo.stock_lot_movements(boutique_id,lot_id,at,id);
CREATE INDEX stock_lot_movements_stock ON tailo.stock_lot_movements(boutique_id,stock_movement_id);
-- Transactional private instruction staging: inserted only by authenticated RPC wrappers,
-- consumed by the physical stock movement trigger; never committed with leftover rows.
CREATE TABLE tailo.roll_pending_plans(
 boutique_id uuid NOT NULL,source_id uuid NOT NULL,branch_id uuid NOT NULL,variant_id uuid NOT NULL,
 direction text NOT NULL CHECK(direction IN ('in','out')),rows jsonb NOT NULL,
 PRIMARY KEY(boutique_id,source_id,branch_id,variant_id,direction)
);
DO $$ DECLARE t text;BEGIN FOREACH t IN ARRAY ARRAY['roll_tracking','stock_lots','stock_lot_movements','roll_pending_plans'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime',t);
END LOOP;END $$;
CREATE VIEW tailo.stock_lot_balances AS
 SELECT l.*,coalesce(m.qty,0) remaining
 FROM tailo.stock_lots l LEFT JOIN LATERAL(SELECT sum(qty) qty FROM tailo.stock_lot_movements WHERE boutique_id=l.boutique_id AND lot_id=l.id) m ON true;
REVOKE ALL ON TABLE tailo.stock_lot_balances FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;

CREATE FUNCTION tailo.v127_mode(b uuid,br uuid,v uuid) RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce((SELECT mode FROM tailo.roll_tracking WHERE boutique_id=b AND branch_id=br AND variant_id=v),'off')
$$;
CREATE FUNCTION tailo.v127_roll_total(b uuid,br uuid,v uuid) RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce(sum(qty),0) FROM tailo.stock_lot_movements WHERE boutique_id=b AND branch_id=br AND variant_id=v
$$;

-- Validate measured stock lots before inserting any. Incoming receipt cost is an
-- immutable purchase snapshot, not valuation; for a billed roll each roll gets
-- the exact billed per-roll cost, otherwise allocate by quantity cumulatively.
CREATE FUNCTION tailo.v127_add_lots(b uuid,br uuid,v uuid,actor_v uuid,source_v uuid,move_v uuid,origin_v text,expected numeric,rows_v jsonb,mode_v text,derived boolean DEFAULT false) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE unit_v text; l jsonb;n numeric;total numeric:=0;prior numeric:=0;label_v text;batch_v text;rid uuid;parent_v uuid;rec uuid;pl tailo.supplier_purchase_lines%ROWTYPE;c bigint;
BEGIN
 SELECT unit INTO unit_v FROM tailo.shop_variants WHERE boutique_id=b AND id=v;
 IF NOT FOUND OR jsonb_typeof(rows_v) IS DISTINCT FROM 'array' OR jsonb_array_length(rows_v)>200 THEN RAISE EXCEPTION 'roll_invalid_rows' USING ERRCODE='22023';END IF;
 IF expected<0 OR (expected>0 AND jsonb_array_length(rows_v)=0) THEN RAISE EXCEPTION 'roll_quantity_mismatch' USING ERRCODE='22023';END IF;
 FOR l IN SELECT value FROM jsonb_array_elements(rows_v) LOOP
  n=(l->>'qty')::numeric;label_v=btrim(l->>'label');batch_v=coalesce(btrim(l->>'batch'),'');
  IF NOT tailo.v110_shop_qty(unit_v,n) OR label_v IS NULL OR length(label_v) NOT BETWEEN 1 AND 120 OR length(batch_v)>120 OR (NOT derived AND l ? 'parentId') THEN RAISE EXCEPTION 'roll_invalid_rows' USING ERRCODE='22023';END IF;
  total=total+n;
 END LOOP;
 IF total IS DISTINCT FROM expected THEN RAISE EXCEPTION 'roll_quantity_mismatch' USING ERRCODE='22023';END IF;
 IF origin_v='receipt' AND move_v IS DISTINCT FROM source_v THEN
  SELECT * INTO pl FROM tailo.supplier_purchase_lines WHERE boutique_id=b AND purchase_id=source_v AND variant_id=v;
  IF FOUND THEN
   rec=source_v;
   IF mode_v='roll' AND pl.purchase_unit='roll' AND jsonb_array_length(rows_v)<>pl.purchase_qty THEN RAISE EXCEPTION 'roll_count_mismatch' USING ERRCODE='22023';END IF;
  END IF;
 END IF;
 FOR l IN SELECT value FROM jsonb_array_elements(rows_v) LOOP
  n=(l->>'qty')::numeric;label_v=btrim(l->>'label');batch_v=coalesce(btrim(l->>'batch'),'');parent_v=NULL;c=NULL;
  IF derived THEN parent_v=(l->>'parentId')::uuid;END IF;
  IF rec IS NOT NULL THEN
   IF mode_v='roll' AND pl.purchase_unit='roll' THEN c=pl.unit_cost;
   ELSE c=(round(pl.amount*(prior+n)/pl.qty)-round(pl.amount*prior/pl.qty))::bigint;END IF;
  END IF;
  rid=gen_random_uuid();
  INSERT INTO tailo.stock_lots(boutique_id,id,branch_id,variant_id,code,label,batch_ref,origin,initial_qty,initial_cost,receipt_id,parent_id,source_id,actor)
   VALUES(b,rid,br,v,(CASE WHEN mode_v='roll' THEN 'R-' ELSE 'B-' END)||upper(left(replace(rid::text,'-',''),16)),label_v,batch_v,origin_v,n,c,rec,parent_v,source_v,actor_v);
  INSERT INTO tailo.stock_lot_movements(boutique_id,lot_id,branch_id,variant_id,stock_movement_id,qty,kind,source_id,actor)
   VALUES(b,rid,br,v,move_v,n,origin_v,source_v,actor_v);
  prior=prior+n;
 END LOOP;
END $$;

CREATE FUNCTION tailo.v127_remove_lots(b uuid,br uuid,v uuid,actor_v uuid,source_v uuid,move_v uuid,kind_v text,expected numeric,rows_v jsonb) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE unit_v text; l jsonb;n numeric;total numeric:=0;rid uuid;remain numeric;seen uuid[]:='{}';
BEGIN
 SELECT unit INTO unit_v FROM tailo.shop_variants WHERE boutique_id=b AND id=v;
 IF NOT FOUND OR jsonb_typeof(rows_v) IS DISTINCT FROM 'array' OR jsonb_array_length(rows_v) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'roll_invalid_rows' USING ERRCODE='22023';END IF;
 FOR l IN SELECT value FROM jsonb_array_elements(rows_v) LOOP
  n=(l->>'qty')::numeric;rid=(l->>'lotId')::uuid;
  IF rid IS NULL OR rid=ANY(seen) OR NOT tailo.v110_shop_qty(unit_v,n) THEN RAISE EXCEPTION 'roll_invalid_rows' USING ERRCODE='22023';END IF;
  seen=array_append(seen,rid);
  SELECT remaining INTO remain FROM tailo.stock_lot_balances WHERE boutique_id=b AND branch_id=br AND variant_id=v AND id=rid;
  IF NOT FOUND OR n>remain THEN RAISE EXCEPTION 'roll_insufficient' USING ERRCODE='22023';END IF;
  total=total+n;
 END LOOP;
 IF total IS DISTINCT FROM expected THEN RAISE EXCEPTION 'roll_quantity_mismatch' USING ERRCODE='22023';END IF;
 FOR l IN SELECT value FROM jsonb_array_elements(rows_v) LOOP
  INSERT INTO tailo.stock_lot_movements(boutique_id,lot_id,branch_id,variant_id,stock_movement_id,qty,kind,source_id,actor)
   VALUES(b,(l->>'lotId')::uuid,br,v,move_v,-(l->>'qty')::numeric,kind_v,source_v,actor_v);
 END LOOP;
END $$;

-- Sole gateway for physical quantity changes. Existing reservation and invoice
-- checks still run, aggregate and roll/bin ledger always agree on tracked SKUs.
CREATE FUNCTION tailo.v127_movement_rolls() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE mode_v text;rows_v jsonb;auto_v jsonb;physical numeric;prior_return uuid;dir text;
BEGIN
 -- All runtime stock actions already lock the boutique; enforce this here too.
 PERFORM 1 FROM tailo.boutiques WHERE id=NEW.boutique_id FOR UPDATE;
 mode_v=tailo.v127_mode(NEW.boutique_id,NEW.branch_id,NEW.variant_id);
 IF mode_v='off' THEN
  -- Turning tracking off at zero does not make a previously tracked remnant
  -- available again. Never reverse a tracked return against unrelated new stock.
  IF NEW.kind='consumption' AND EXISTS(
   SELECT 1 FROM tailo.garment_material_events e JOIN tailo.stock_lot_movements lm
    ON lm.boutique_id=e.boutique_id AND lm.stock_movement_id=e.target_id
   WHERE e.boutique_id=NEW.boutique_id AND e.id=NEW.id AND e.kind='reverse_return' AND lm.qty>0
  ) THEN RAISE EXCEPTION 'roll_insufficient' USING ERRCODE='22023';END IF;
  RETURN NEW;
 END IF;
 dir=CASE WHEN NEW.qty>0 THEN 'in' ELSE 'out' END;
 DELETE FROM tailo.roll_pending_plans WHERE boutique_id=NEW.boutique_id AND source_id=NEW.source_id AND branch_id=NEW.branch_id AND variant_id=NEW.variant_id AND direction=dir RETURNING rows INTO rows_v;
 -- Tracked-to-tracked transfer creates child tags from the exact outgoing rolls.
 IF NEW.kind='transfer_in' THEN
  SELECT jsonb_agg(jsonb_build_object('label',left(l.label||' / transfer',120),'batch',l.batch_ref,'qty',-lm.qty,'parentId',l.id) ORDER BY l.id)
  INTO auto_v FROM tailo.shop_movements m JOIN tailo.stock_lot_movements lm ON lm.boutique_id=m.boutique_id AND lm.stock_movement_id=m.id
   JOIN tailo.stock_lots l ON l.boutique_id=lm.boutique_id AND l.id=lm.lot_id
   WHERE m.boutique_id=NEW.boutique_id AND m.source_id=NEW.source_id AND m.variant_id=NEW.variant_id AND m.kind='transfer_out';
 END IF;
 -- Correct a tracked garment return from the original returned remnants only.
 IF NEW.kind='consumption' THEN
  SELECT target_id INTO prior_return FROM tailo.garment_material_events WHERE boutique_id=NEW.boutique_id AND id=NEW.id AND kind='reverse_return';
  IF prior_return IS NOT NULL THEN
   SELECT jsonb_agg(jsonb_build_object('lotId',lot_id,'qty',qty) ORDER BY lot_id) INTO auto_v
   FROM tailo.stock_lot_movements WHERE boutique_id=NEW.boutique_id AND stock_movement_id=prior_return AND qty>0;
  END IF;
 END IF;
 IF auto_v IS NOT NULL AND rows_v IS NOT NULL THEN RAISE EXCEPTION 'roll_auto_allocation' USING ERRCODE='22023';END IF;
 rows_v=coalesce(auto_v,rows_v);
 IF rows_v IS NULL THEN RAISE EXCEPTION 'roll_plan_required' USING ERRCODE='22023';END IF;
 IF NEW.qty>0 THEN
  PERFORM tailo.v127_add_lots(NEW.boutique_id,NEW.branch_id,NEW.variant_id,NEW.actor,NEW.source_id,NEW.id,NEW.kind,NEW.qty,rows_v,mode_v,auto_v IS NOT NULL);
 ELSE
  PERFORM tailo.v127_remove_lots(NEW.boutique_id,NEW.branch_id,NEW.variant_id,NEW.actor,NEW.source_id,NEW.id,NEW.kind,-NEW.qty,rows_v);
 END IF;
 SELECT coalesce(sum(qty),0) INTO physical FROM tailo.shop_movements WHERE boutique_id=NEW.boutique_id AND branch_id=NEW.branch_id AND variant_id=NEW.variant_id;
 IF physical<0 OR physical IS DISTINCT FROM tailo.v127_roll_total(NEW.boutique_id,NEW.branch_id,NEW.variant_id) THEN RAISE EXCEPTION 'roll_balance_mismatch' USING ERRCODE='22023';END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER stock_movement_roll_tracking AFTER INSERT ON tailo.shop_movements FOR EACH ROW EXECUTE FUNCTION tailo.v127_movement_rolls();

CREATE FUNCTION tailo.v127_stage_plans(tok text,b uuid,source_v uuid,plans jsonb) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;p jsonb;br uuid;v uuid;dir text;
BEGIN
 IF plans IS NULL OR plans='[]'::jsonb THEN RETURN false;END IF;
 IF source_v IS NULL OR jsonb_typeof(plans) IS DISTINCT FROM 'array' OR jsonb_array_length(plans) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'roll_invalid_plan' USING ERRCODE='22023';END IF;
 a=tailo.v103_require(tok,b);PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE;a=tailo.v103_require(tok,b);
 IF NOT tailo.v126_material_access(b,a) THEN RAISE EXCEPTION 'products_permission_required' USING ERRCODE='42501';END IF;
 FOR p IN SELECT value FROM jsonb_array_elements(plans) LOOP
  br=(p->>'branchId')::uuid;v=(p->>'variantId')::uuid;dir=p->>'direction';
  IF br IS NULL OR v IS NULL OR dir IS NULL OR dir NOT IN ('in','out') OR jsonb_typeof(p->'rows') IS DISTINCT FROM 'array' OR jsonb_array_length(p->'rows') NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'roll_invalid_plan' USING ERRCODE='22023';END IF;
  IF NOT tailo.v104_branch_allowed(a,b,br,true) OR NOT EXISTS(SELECT 1 FROM tailo.shop_variants WHERE boutique_id=b AND id=v) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
  IF tailo.v127_mode(b,br,v)='off' THEN RAISE EXCEPTION 'roll_tracking_changed' USING ERRCODE='22023';END IF;
  INSERT INTO tailo.roll_pending_plans VALUES(b,source_v,br,v,dir,p->'rows');
 END LOOP;
 RETURN true;
END $$;
CREATE FUNCTION tailo.v127_finish_plans(b uuid,source_v uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM tailo.roll_pending_plans WHERE boutique_id=b AND source_id=source_v) THEN RAISE EXCEPTION 'roll_unused_plan' USING ERRCODE='22023';END IF;
END $$;

CREATE FUNCTION tailo.v127_rolls(tok text,b uuid,action text,d jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;own boolean;br uuid;v uuid;mode_v text;requested text;physical numeric;off_v int;q text;row_v tailo.shop_variants%ROWTYPE;rid uuid;lot tailo.stock_lot_balances%ROWTYPE;
BEGIN
 a=tailo.v103_require(tok,b);PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE;a=tailo.v103_require(tok,b);
 IF NOT tailo.v126_material_access(b,a) THEN RAISE EXCEPTION 'products_permission_required' USING ERRCODE='42501';END IF;
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=b AND user_id=a AND status='active';
 br=(d->>'branchId')::uuid;v=(d->>'variantId')::uuid;
 IF br IS NULL OR NOT tailo.v104_branch_allowed(a,b,br,action='roll_configure') THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
 SELECT * INTO row_v FROM tailo.shop_variants WHERE boutique_id=b AND id=v;
 IF NOT FOUND THEN RAISE EXCEPTION 'roll_variant_required' USING ERRCODE='42501';END IF;
 mode_v=tailo.v127_mode(b,br,v);physical=(tailo.v110_shop_balance(b,br,v)->>'physical')::numeric;
 q=lower(coalesce(d->>'search',''));off_v=coalesce((d->>'offset')::int,0);
 IF length(q)>200 OR off_v NOT BETWEEN 0 AND 1000000 THEN RAISE EXCEPTION 'invalid_search' USING ERRCODE='22023';END IF;
 IF action='roll_status' THEN
  RETURN jsonb_build_object('mode',mode_v,'owner',own,'branchActive',tailo.v104_branch_allowed(a,b,br,true),'sku',row_v.sku,'unit',row_v.unit,'physical',physical,
   'tracked',tailo.v127_roll_total(b,br,v),
   'lots',(SELECT coalesce(jsonb_agg(z ORDER BY z.at DESC,z.id),'[]') FROM(
    SELECT l.id,l.code,l.label,l.batch_ref,l.origin,l.initial_qty,l.remaining,l.parent_id,l.source_id,l.at,
      CASE WHEN own THEN l.initial_cost ELSE NULL END initial_cost,CASE WHEN own THEN pp.reference ELSE NULL END receipt_ref
    FROM tailo.stock_lot_balances l LEFT JOIN tailo.supplier_purchases pp ON pp.boutique_id=l.boutique_id AND pp.id=l.receipt_id
    WHERE l.boutique_id=b AND l.branch_id=br AND l.variant_id=v
     AND (l.remaining>0 OR d->'includeClosed'='true'::jsonb)
     AND (strpos(lower(l.code),q)>0 OR strpos(lower(l.label),q)>0 OR strpos(lower(l.batch_ref),q)>0)
    ORDER BY l.at DESC,l.id LIMIT 51 OFFSET off_v
   ) z));
 ELSIF action='roll_history' THEN
  rid=(d->>'lotId')::uuid;
  SELECT * INTO lot FROM tailo.stock_lot_balances WHERE boutique_id=b AND branch_id=br AND variant_id=v AND id=rid;
  IF NOT FOUND THEN RAISE EXCEPTION 'roll_variant_required' USING ERRCODE='42501';END IF;
  RETURN jsonb_build_object('lot',to_jsonb(lot)-'boutique_id'-'initial_cost'-'receipt_id',
   'events',(SELECT coalesce(jsonb_agg(z ORDER BY z.at DESC,z.id),'[]') FROM(
      SELECT lm.id,lm.qty,lm.kind,lm.source_id,lm.at,u.display_name actor_name,m.reason
      FROM tailo.stock_lot_movements lm LEFT JOIN tailo.shop_movements m ON m.boutique_id=lm.boutique_id AND m.id=lm.stock_movement_id JOIN tailo.platform_users u ON u.id=lm.actor
      WHERE lm.boutique_id=b AND lm.lot_id=rid ORDER BY lm.at DESC,lm.id LIMIT 101 OFFSET off_v
   ) z));
 ELSIF action='roll_configure' THEN
  IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
  requested=d->>'mode';rid=(d->>'id')::uuid;
  IF requested IS NULL OR requested NOT IN ('off','roll','batch') OR rid IS NULL OR d->'confirmed' IS DISTINCT FROM 'true'::jsonb OR (requested='roll' AND row_v.unit<>'metre') THEN RAISE EXCEPTION 'roll_invalid_mode' USING ERRCODE='22023';END IF;
  IF mode_v=requested OR (mode_v<>'off' AND requested<>'off') THEN RAISE EXCEPTION 'roll_tracking_changed' USING ERRCODE='22023';END IF;
  IF requested='off' THEN
   IF physical<>0 OR tailo.v127_roll_total(b,br,v)<>0 THEN RAISE EXCEPTION 'roll_disable_nonempty' USING ERRCODE='22023';END IF;
  ELSE
   PERFORM tailo.v112_guard(tok,b,'shop');
   IF NOT row_v.active OR physical<0 OR tailo.v127_roll_total(b,br,v)<>0 THEN RAISE EXCEPTION 'roll_balance_mismatch' USING ERRCODE='22023';END IF;
   PERFORM tailo.v127_add_lots(b,br,v,a,rid,NULL,'activation',physical,d->'rows',requested);
   IF tailo.v127_roll_total(b,br,v) IS DISTINCT FROM physical THEN RAISE EXCEPTION 'roll_balance_mismatch' USING ERRCODE='22023';END IF;
  END IF;
  INSERT INTO tailo.roll_tracking(boutique_id,branch_id,variant_id,mode,actor) VALUES(b,br,v,requested,a)
   ON CONFLICT(boutique_id,branch_id,variant_id) DO UPDATE SET mode=excluded.mode,actor=excluded.actor,updated_at=clock_timestamp();
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details)
   VALUES(b,a,'inventory.roll_tracking','stock_variant',v,jsonb_build_object('branchId',br,'mode',requested,'quantity',physical,'configurationId',rid));
  RETURN '{"ok":true}';
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;

-- Preserve existing RPCs and their access rules. Only stage allocations for
-- actions which can actually create a physical movement.
ALTER FUNCTION tailo.v110_shop(text,uuid,text,jsonb) RENAME TO v110_shop_pre127;
REVOKE ALL ON FUNCTION tailo.v110_shop_pre127(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v110_shop(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE src uuid;r jsonb;staged boolean;
BEGIN
 IF p_action IN ('roll_status','roll_history','roll_configure') THEN RETURN tailo.v127_rolls(p_token,p_boutique,p_action,p_data);END IF;
 src=CASE WHEN p_action IN ('move','transfer') THEN (p_data->>'movementId')::uuid WHEN p_action IN ('pickup','return') THEN (p_data->>'orderId')::uuid END;
 staged=tailo.v127_stage_plans(p_token,p_boutique,src,p_data->'rollPlans');
 r=tailo.v110_shop_pre127(p_token,p_boutique,p_action,p_data);
 IF staged THEN PERFORM tailo.v127_finish_plans(p_boutique,src);END IF;
 RETURN r;
END $$;
ALTER FUNCTION tailo.v118_commerce(text,uuid,text,jsonb) RENAME TO v118_commerce_pre127;
REVOKE ALL ON FUNCTION tailo.v118_commerce_pre127(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v118_commerce(p_token text,p_b uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE src uuid;r jsonb;staged boolean;
BEGIN
 IF p_action IN ('purchase_receive','purchase_receive_converted','supplier_return','shop_return') THEN src=(p_data->>'id')::uuid;END IF;
 staged=tailo.v127_stage_plans(p_token,p_b,src,p_data->'rollPlans');
 r=tailo.v118_commerce_pre127(p_token,p_b,p_action,p_data);
 IF staged THEN PERFORM tailo.v127_finish_plans(p_b,src);END IF;
 RETURN r;
END $$;
CREATE FUNCTION tailo.v127_move_detail(b uuid,mid uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce(jsonb_agg(jsonb_build_object('code',l.code,'label',l.label,'qty',m.qty) ORDER BY l.code),'[]') FROM tailo.stock_lot_movements m JOIN tailo.stock_lots l ON l.boutique_id=m.boutique_id AND l.id=m.lot_id WHERE m.boutique_id=b AND m.stock_movement_id=mid
$$;
ALTER FUNCTION tailo.v126_materials(text,uuid,text,jsonb) RENAME TO v126_materials_pre127;
REVOKE ALL ON FUNCTION tailo.v126_materials_pre127(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v126_materials(p_token text,b uuid,p_action text,d jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE src uuid;r jsonb;staged boolean;
BEGIN
 IF p_action IN ('material_issue','material_adjust') THEN src=(d->>'id')::uuid;END IF;
 staged=tailo.v127_stage_plans(p_token,b,src,d->'rollPlans');
 r=tailo.v126_materials_pre127(p_token,b,p_action,d);
 IF staged THEN PERFORM tailo.v127_finish_plans(b,src);END IF;
 IF p_action='material_detail' THEN
  r=jsonb_set(r,'{issues}',(SELECT coalesce(jsonb_agg(x.value||jsonb_build_object('rollAllocations',tailo.v127_move_detail(b,(x.value->>'id')::uuid),'events',
    (SELECT coalesce(jsonb_agg(y.value||jsonb_build_object('rollAllocations',tailo.v127_move_detail(b,(y.value->>'id')::uuid)) ORDER BY y.n),'[]') FROM jsonb_array_elements(x.value->'events') WITH ORDINALITY y(value,n))) ORDER BY x.n),'[]')
    FROM jsonb_array_elements(r->'issues') WITH ORDINALITY x(value,n)));
 END IF;
 RETURN r;
END $$;

REVOKE ALL ON FUNCTION tailo.v127_mode(uuid,uuid,uuid),tailo.v127_roll_total(uuid,uuid,uuid),tailo.v127_add_lots(uuid,uuid,uuid,uuid,uuid,uuid,text,numeric,jsonb,text,boolean),tailo.v127_remove_lots(uuid,uuid,uuid,uuid,uuid,uuid,text,numeric,jsonb),tailo.v127_movement_rolls(),tailo.v127_stage_plans(text,uuid,uuid,jsonb),tailo.v127_finish_plans(uuid,uuid),tailo.v127_rolls(text,uuid,text,jsonb),tailo.v127_move_detail(uuid,uuid),tailo.v110_shop(text,uuid,text,jsonb),tailo.v118_commerce(text,uuid,text,jsonb),tailo.v126_materials(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v110_shop(text,uuid,text,jsonb),tailo.v118_commerce(text,uuid,text,jsonb),tailo.v126_materials(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('031_roll_batch_tracking');
COMMIT;
