-- Tailo V107 pilot: catalogue, branch stock, reservations, manual sales and returns.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='009_learner_viewer_id') THEN RAISE EXCEPTION 'Migration 009 required';END IF;END $$;
CREATE TABLE tailo.shop_categories(
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id),id uuid NOT NULL,name text NOT NULL CHECK(length(trim(name)) BETWEEN 1 AND 120),name_kn text NOT NULL DEFAULT '' CHECK(length(name_kn)<=120),active boolean NOT NULL DEFAULT true,
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,name)
);
CREATE TABLE tailo.shop_products(
 boutique_id uuid NOT NULL,id uuid NOT NULL,category_id uuid NOT NULL,name text NOT NULL CHECK(length(trim(name)) BETWEEN 1 AND 200),name_kn text NOT NULL DEFAULT '' CHECK(length(name_kn)<=200),description text NOT NULL DEFAULT '' CHECK(length(description)<=2000),description_kn text NOT NULL DEFAULT '' CHECK(length(description_kn)<=2000),active boolean NOT NULL DEFAULT true,
 PRIMARY KEY(boutique_id,id),FOREIGN KEY(boutique_id,category_id) REFERENCES tailo.shop_categories(boutique_id,id)
);
CREATE TABLE tailo.shop_variants(
 boutique_id uuid NOT NULL,id uuid NOT NULL,product_id uuid NOT NULL,sku text NOT NULL CHECK(length(trim(sku)) BETWEEN 1 AND 80),label text NOT NULL CHECK(length(trim(label)) BETWEEN 1 AND 120),
 barcode text NOT NULL DEFAULT '' CHECK(length(barcode)<=80),attributes jsonb NOT NULL DEFAULT '{}' CHECK(jsonb_typeof(attributes)='object' AND octet_length(attributes::text)<=2000),
 unit text NOT NULL CHECK(unit IN ('piece','metre','set','kg','roll')),selling_price integer NOT NULL CHECK(selling_price BETWEEN 0 AND 100000000),purchase_price integer NOT NULL CHECK(purchase_price BETWEEN 0 AND 100000000),reorder_level numeric(15,3) NOT NULL CHECK(reorder_level>=0),active boolean NOT NULL DEFAULT true,
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,sku),FOREIGN KEY(boutique_id,product_id) REFERENCES tailo.shop_products(boutique_id,id),
 CHECK(unit IN ('metre','kg') OR reorder_level=trunc(reorder_level))
);
CREATE UNIQUE INDEX shop_barcode_unique ON tailo.shop_variants(boutique_id,barcode) WHERE barcode<>'';
CREATE TABLE tailo.shop_orders(
 boutique_id uuid NOT NULL,id uuid NOT NULL,branch_id uuid NOT NULL,code text NOT NULL,customer_name text NOT NULL CHECK(length(customer_name)<=200),customer_id uuid,kind text NOT NULL CHECK(kind IN ('walk_in','reservation','purchase_request')),state text NOT NULL CHECK(state IN ('reserved','paid','collected','cancelled','returned')),
 expires_at timestamptz NOT NULL,total bigint NOT NULL CHECK(total BETWEEN 0 AND 1000000000),created_by uuid NOT NULL REFERENCES tailo.platform_users(id),created_at timestamptz NOT NULL DEFAULT now(),updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,code),FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id),FOREIGN KEY(boutique_id,customer_id) REFERENCES tailo.customer_details(boutique_id,customer_id)
);
CREATE TABLE tailo.shop_order_lines(
 boutique_id uuid NOT NULL,order_id uuid NOT NULL,variant_id uuid NOT NULL,sku text NOT NULL,label text NOT NULL,unit text NOT NULL,qty numeric(15,3) NOT NULL CHECK(qty>0),unit_price integer NOT NULL CHECK(unit_price>=0),amount bigint NOT NULL CHECK(amount>=0),
 PRIMARY KEY(boutique_id,order_id,variant_id),FOREIGN KEY(boutique_id,order_id) REFERENCES tailo.shop_orders(boutique_id,id),FOREIGN KEY(boutique_id,variant_id) REFERENCES tailo.shop_variants(boutique_id,id)
);
CREATE TABLE tailo.shop_movements(
 boutique_id uuid NOT NULL,id uuid NOT NULL DEFAULT gen_random_uuid(),branch_id uuid NOT NULL,variant_id uuid NOT NULL,kind text NOT NULL CHECK(kind IN ('opening','receipt','adjust_in','adjust_out','damage','consumption','transfer_in','transfer_out','pickup','return')),
 qty numeric(15,3) NOT NULL CHECK(qty<>0),reason text NOT NULL CHECK(length(trim(reason)) BETWEEN 1 AND 500),source_id uuid,actor uuid NOT NULL REFERENCES tailo.platform_users(id),at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id),FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id),FOREIGN KEY(boutique_id,variant_id) REFERENCES tailo.shop_variants(boutique_id,id),
 CHECK((kind IN ('opening','receipt','adjust_in','transfer_in','return') AND qty>0) OR (kind IN ('adjust_out','damage','consumption','transfer_out','pickup') AND qty<0))
);
CREATE INDEX shop_move_lookup ON tailo.shop_movements(boutique_id,branch_id,variant_id);
CREATE UNIQUE INDEX shop_order_move_once ON tailo.shop_movements(boutique_id,source_id,variant_id,kind) WHERE kind IN ('pickup','return');
CREATE TABLE tailo.shop_payments(
 boutique_id uuid NOT NULL,order_id uuid NOT NULL,kind text NOT NULL CHECK(kind IN ('receipt','refund')),amount bigint NOT NULL CHECK(amount>=0),method text NOT NULL CHECK(method IN ('cash','upi','bank','other')),reference text NOT NULL CHECK(length(reference)<=500),actor uuid NOT NULL REFERENCES tailo.platform_users(id),at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,order_id,kind),FOREIGN KEY(boutique_id,order_id) REFERENCES tailo.shop_orders(boutique_id,id)
);
CREATE INDEX shop_order_branch ON tailo.shop_orders(boutique_id,branch_id,state,expires_at);
DO $$ DECLARE t text;BEGIN FOREACH t IN ARRAY ARRAY['shop_categories','shop_products','shop_variants','shop_orders','shop_order_lines','shop_movements','shop_payments'] LOOP EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC',t);END LOOP;END $$;
CREATE FUNCTION tailo.v110_shop_qty(p_unit text,p_qty numeric) RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce(p_qty>0 AND p_qty<=1000000 AND p_qty=round(p_qty,3) AND (p_unit IN ('metre','kg') OR p_qty=trunc(p_qty)),false)
$$;
CREATE FUNCTION tailo.v110_shop_balance(p_b uuid,p_branch uuid,p_variant uuid) RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 WITH physical AS (SELECT coalesce(sum(qty),0) n FROM tailo.shop_movements WHERE boutique_id=p_b AND branch_id=p_branch AND variant_id=p_variant),
 held AS (SELECT coalesce(sum(l.qty),0) n FROM tailo.shop_order_lines l JOIN tailo.shop_orders o ON o.boutique_id=l.boutique_id AND o.id=l.order_id WHERE o.boutique_id=p_b AND o.branch_id=p_branch AND l.variant_id=p_variant AND (o.state='paid' OR (o.state='reserved' AND o.expires_at>clock_timestamp())))
 SELECT jsonb_build_object('physical',physical.n,'held',held.n,'available',physical.n-held.n) FROM physical,held
$$;
CREATE FUNCTION tailo.v110_shop(p_token text,p_b uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE actor_id uuid; is_owner boolean; branch_id_v uuid; dest_id uuid; item_id uuid; order_id_v uuid; variant_row tailo.shop_variants%ROWTYPE; order_row tailo.shop_orders%ROWTYPE; qty_v numeric; movement_kind text; reason_v text; search_v text; offset_v int; amount_v bigint; total_v bigint:=0; line_v jsonb; lines_v jsonb; price_v int; order_kind text; hours_v int; reference_v text; method_v text; receipt_row tailo.shop_payments%ROWTYPE; customer_id_v uuid; customer_name_v text; name_v text; active_v boolean; source_v uuid;
BEGIN
 actor_id=tailo.v103_require(p_token,p_b);PERFORM 1 FROM tailo.boutiques WHERE id=p_b FOR UPDATE;actor_id=tailo.v103_require(p_token,p_b);
 SELECT membership_type='owner' INTO is_owner FROM tailo.boutique_memberships WHERE boutique_id=p_b AND user_id=actor_id AND status='active';
 IF NOT is_owner AND NOT EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=p_b AND mr.user_id=actor_id AND rp.permission_code='products.manage') THEN RAISE EXCEPTION 'products_permission_required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 search_v=lower(coalesce(p_data->>'search',''));offset_v=coalesce((p_data->>'offset')::int,0);
 IF length(search_v)>200 OR offset_v NOT BETWEEN 0 AND 1000000 THEN RAISE EXCEPTION 'invalid_search' USING ERRCODE='22023';END IF;
 IF p_action='setup' THEN RETURN jsonb_build_object('owner',is_owner,'branches',(SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT id,name,is_active FROM tailo.branches WHERE boutique_id=p_b AND tailo.v104_branch_allowed(actor_id,p_b,id,false) ORDER BY is_default DESC,name) x));END IF;
 IF p_action='categories' THEN RETURN (SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT id,name,name_kn,active FROM tailo.shop_categories WHERE boutique_id=p_b ORDER BY name LIMIT 500) x);END IF;
 IF p_action='products' THEN RETURN (SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT pr.id,pr.name,pr.name_kn,pr.description,pr.description_kn,pr.category_id,pr.active,ca.name category FROM tailo.shop_products pr JOIN tailo.shop_categories ca ON ca.boutique_id=pr.boutique_id AND ca.id=pr.category_id WHERE pr.boutique_id=p_b AND (strpos(lower(pr.name),search_v)>0 OR strpos(lower(ca.name),search_v)>0 OR strpos(lower(pr.name_kn),search_v)>0) ORDER BY pr.name,pr.id LIMIT 51 OFFSET offset_v) x);END IF;
 IF p_action='variants' THEN RETURN (SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT vr.id,vr.product_id,vr.sku,vr.label,vr.barcode,vr.attributes,vr.unit,vr.selling_price,CASE WHEN is_owner THEN vr.purchase_price ELSE NULL END purchase_price,vr.reorder_level,vr.active,pr.name product FROM tailo.shop_variants vr JOIN tailo.shop_products pr ON pr.boutique_id=vr.boutique_id AND pr.id=vr.product_id WHERE vr.boutique_id=p_b AND vr.product_id=(p_data->>'productId')::uuid ORDER BY vr.sku LIMIT 500) x);END IF;
 IF p_action IN ('category_save','product_save','variant_save') THEN
 IF NOT is_owner THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 item_id=(p_data->>'id')::uuid;active_v=(p_data->>'active')::boolean;
 IF item_id IS NULL OR active_v IS NULL THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 IF p_action='category_save' THEN
 INSERT INTO tailo.shop_categories VALUES(p_b,item_id,trim(p_data->>'name'),coalesce(p_data->>'nameKn',''),active_v) ON CONFLICT(boutique_id,id) DO UPDATE SET name=excluded.name,name_kn=excluded.name_kn,active=excluded.active;
 ELSIF p_action='product_save' THEN
 INSERT INTO tailo.shop_products VALUES(p_b,item_id,(p_data->>'categoryId')::uuid,trim(p_data->>'name'),coalesce(p_data->>'nameKn',''),coalesce(p_data->>'description',''),coalesce(p_data->>'descriptionKn',''),active_v) ON CONFLICT(boutique_id,id) DO UPDATE SET category_id=excluded.category_id,name=excluded.name,name_kn=excluded.name_kn,description=excluded.description,description_kn=excluded.description_kn,active=excluded.active;
 ELSE
 SELECT * INTO variant_row FROM tailo.shop_variants WHERE boutique_id=p_b AND id=item_id;
 IF FOUND AND (variant_row.product_id IS DISTINCT FROM (p_data->>'productId')::uuid OR variant_row.unit IS DISTINCT FROM p_data->>'unit') THEN RAISE EXCEPTION 'immutable_variant_unit' USING ERRCODE='22023';END IF;
 qty_v=(p_data->>'reorderLevel')::numeric;IF qty_v IS NULL OR qty_v<0 OR (qty_v>0 AND NOT tailo.v110_shop_qty(p_data->>'unit',qty_v)) THEN RAISE EXCEPTION 'invalid_quantity' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.shop_variants VALUES(p_b,item_id,(p_data->>'productId')::uuid,upper(trim(p_data->>'sku')),trim(p_data->>'label'),coalesce(trim(p_data->>'barcode'),''),coalesce(p_data->'attributes','{}'),p_data->>'unit',(p_data->>'sellingPrice')::int,(p_data->>'purchasePrice')::int,qty_v,active_v)
 ON CONFLICT(boutique_id,id) DO UPDATE SET sku=excluded.sku,label=excluded.label,barcode=excluded.barcode,attributes=excluded.attributes,selling_price=excluded.selling_price,purchase_price=excluded.purchase_price,reorder_level=excluded.reorder_level,active=excluded.active;
 END IF;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_b,actor_id,'shop.'||p_action,'catalogue',item_id);
 RETURN jsonb_build_object('id',item_id);
 END IF;
 branch_id_v=(p_data->>'branchId')::uuid;
 IF p_action IN ('stock','movements','move','transfer','orders','order_create','customers') THEN
 IF NOT tailo.v104_branch_allowed(actor_id,p_b,branch_id_v,p_action IN ('move','transfer','order_create')) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
 END IF;
 IF p_action='stock' THEN
 RETURN (SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT vr.id,vr.sku,vr.label,vr.unit,vr.selling_price,vr.reorder_level,vr.active AND pr.active AND ca.active active,pr.name product,tailo.v110_shop_balance(p_b,branch_id_v,vr.id) balance FROM tailo.shop_variants vr JOIN tailo.shop_products pr ON pr.boutique_id=vr.boutique_id AND pr.id=vr.product_id JOIN tailo.shop_categories ca ON ca.boutique_id=pr.boutique_id AND ca.id=pr.category_id WHERE vr.boutique_id=p_b AND (strpos(lower(pr.name),search_v)>0 OR strpos(lower(vr.sku),search_v)>0 OR strpos(lower(vr.label),search_v)>0 OR strpos(lower(vr.barcode),search_v)>0) ORDER BY pr.name,vr.sku LIMIT 51 OFFSET offset_v) x);
 END IF;
 IF p_action='movements' THEN RETURN (SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT mv.id,mv.kind,mv.qty,mv.reason,mv.at,mv.source_id,vr.sku,vr.label,vr.unit FROM tailo.shop_movements mv JOIN tailo.shop_variants vr ON vr.boutique_id=mv.boutique_id AND vr.id=mv.variant_id WHERE mv.boutique_id=p_b AND mv.branch_id=branch_id_v AND ((p_data->>'variantId') IS NULL OR mv.variant_id=(p_data->>'variantId')::uuid) ORDER BY mv.at DESC,mv.id LIMIT 101 OFFSET offset_v) x);END IF;
 IF p_action IN ('move','transfer') THEN
 item_id=(p_data->>'variantId')::uuid;source_v=(p_data->>'movementId')::uuid;qty_v=(p_data->>'qty')::numeric;reason_v=trim(p_data->>'reason');movement_kind=p_data->>'kind';
 SELECT * INTO variant_row FROM tailo.shop_variants WHERE boutique_id=p_b AND id=item_id;
 IF NOT FOUND OR NOT tailo.v110_shop_qty(variant_row.unit,qty_v) OR source_v IS NULL OR reason_v IS NULL OR length(reason_v) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'invalid_quantity' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.shop_movements WHERE boutique_id=p_b AND id=source_v) THEN RAISE EXCEPTION 'duplicate_movement' USING ERRCODE='23505';END IF;
 IF p_action='transfer' THEN
 dest_id=(p_data->>'destinationId')::uuid;
 IF dest_id=branch_id_v OR NOT tailo.v104_branch_allowed(actor_id,p_b,dest_id,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
 movement_kind='transfer_out';
 ELSE
 IF movement_kind NOT IN ('opening','receipt','adjust_in','adjust_out','damage','consumption') OR movement_kind IS NULL THEN RAISE EXCEPTION 'invalid_movement' USING ERRCODE='22023';END IF;
 IF movement_kind IN ('opening','adjust_in','adjust_out','damage','consumption') AND NOT is_owner THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF movement_kind='opening' AND EXISTS(SELECT 1 FROM tailo.shop_movements WHERE boutique_id=p_b AND branch_id=branch_id_v AND variant_id=item_id) THEN RAISE EXCEPTION 'opening_already_recorded' USING ERRCODE='22023';END IF;
 END IF;
 IF movement_kind IN ('adjust_out','damage','consumption','transfer_out') THEN
 IF qty_v>(tailo.v110_shop_balance(p_b,branch_id_v,item_id)->>'available')::numeric THEN RAISE EXCEPTION 'insufficient_stock' USING ERRCODE='22023';END IF;
 qty_v=-qty_v;
 END IF;
 INSERT INTO tailo.shop_movements(boutique_id,id,branch_id,variant_id,kind,qty,reason,source_id,actor) VALUES(p_b,source_v,branch_id_v,item_id,movement_kind,qty_v,reason_v,source_v,actor_id);
 IF p_action='transfer' THEN INSERT INTO tailo.shop_movements(boutique_id,branch_id,variant_id,kind,qty,reason,source_id,actor) VALUES(p_b,dest_id,item_id,'transfer_in',-qty_v,reason_v,source_v,actor_id);END IF;
 RETURN '{"ok":true}';
 END IF;
 IF p_action='customers' THEN RETURN (SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT cd.customer_id id,cd.name,cd.customer_code code FROM tailo.customer_details cd JOIN tailo.boutique_customers bc ON bc.boutique_id=cd.boutique_id AND bc.id=cd.customer_id WHERE cd.boutique_id=p_b AND cd.branch_id=branch_id_v AND bc.status='active' AND (strpos(lower(cd.name),search_v)>0 OR strpos(lower(cd.customer_code),search_v)>0 OR strpos(cd.phone,search_v)>0) ORDER BY cd.name LIMIT 50) x);END IF;
 IF p_action='orders' THEN RETURN (SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT o.id,o.code,o.kind,CASE WHEN o.state='reserved' AND o.expires_at<=clock_timestamp() THEN 'expired' ELSE o.state END state,o.total,o.customer_name,o.created_at,o.expires_at FROM tailo.shop_orders o WHERE o.boutique_id=p_b AND o.branch_id=branch_id_v AND (strpos(lower(o.code),search_v)>0 OR strpos(lower(o.customer_name),search_v)>0) ORDER BY o.created_at DESC,o.id LIMIT 51 OFFSET offset_v) x);END IF;
 order_id_v=(p_data->>'orderId')::uuid;
 IF p_action='order_create' THEN
 order_kind=p_data->>'kind';hours_v=(p_data->>'holdHours')::int;lines_v=p_data->'lines';customer_id_v=(p_data->>'customerId')::uuid;customer_name_v=coalesce(trim(p_data->>'customerName'),'Walk-in');
 IF order_id_v IS NULL OR order_kind NOT IN ('walk_in','reservation','purchase_request') OR order_kind IS NULL OR hours_v IS NULL OR hours_v NOT BETWEEN 1 AND 168 OR jsonb_typeof(lines_v) IS DISTINCT FROM 'array' OR jsonb_array_length(lines_v) NOT BETWEEN 1 AND 50 OR length(customer_name_v)>200 THEN RAISE EXCEPTION 'invalid_order' USING ERRCODE='22023';END IF;
 IF customer_id_v IS NOT NULL THEN SELECT cd.name INTO customer_name_v FROM tailo.customer_details cd JOIN tailo.boutique_customers bc ON bc.boutique_id=cd.boutique_id AND bc.id=cd.customer_id WHERE cd.boutique_id=p_b AND cd.branch_id=branch_id_v AND cd.customer_id=customer_id_v AND bc.status='active';IF NOT FOUND THEN RAISE EXCEPTION 'customer_access_required' USING ERRCODE='42501';END IF;END IF;
 IF EXISTS(SELECT 1 FROM tailo.shop_orders WHERE boutique_id=p_b AND id=order_id_v) THEN RAISE EXCEPTION 'duplicate_order' USING ERRCODE='23505';END IF;
 IF (SELECT count(DISTINCT x->>'variantId') FROM jsonb_array_elements(lines_v) x)<>jsonb_array_length(lines_v) THEN RAISE EXCEPTION 'duplicate_line' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.shop_orders(boutique_id,id,branch_id,code,customer_name,customer_id,kind,state,expires_at,total,created_by) VALUES(p_b,order_id_v,branch_id_v,'P-'||upper(left(replace(order_id_v::text,'-',''),12)),customer_name_v,customer_id_v,order_kind,'reserved',clock_timestamp()+make_interval(hours=>hours_v),0,actor_id);
 FOR line_v IN SELECT value FROM jsonb_array_elements(lines_v) LOOP
 item_id=(line_v->>'variantId')::uuid;qty_v=(line_v->>'qty')::numeric;price_v=(line_v->>'expectedPrice')::int;
 SELECT vr.* INTO variant_row FROM tailo.shop_variants vr JOIN tailo.shop_products pr ON pr.boutique_id=vr.boutique_id AND pr.id=vr.product_id JOIN tailo.shop_categories ca ON ca.boutique_id=pr.boutique_id AND ca.id=pr.category_id WHERE vr.boutique_id=p_b AND vr.id=item_id AND vr.active AND pr.active AND ca.active;
 IF NOT FOUND OR NOT tailo.v110_shop_qty(variant_row.unit,qty_v) THEN RAISE EXCEPTION 'invalid_quantity' USING ERRCODE='22023';END IF;
 IF price_v IS DISTINCT FROM variant_row.selling_price THEN RAISE EXCEPTION 'price_changed' USING ERRCODE='22023';END IF;
 IF qty_v>(tailo.v110_shop_balance(p_b,branch_id_v,item_id)->>'available')::numeric THEN RAISE EXCEPTION 'insufficient_stock' USING ERRCODE='22023';END IF;
 amount_v=round(qty_v*price_v)::bigint;total_v=total_v+amount_v;IF total_v>1000000000 THEN RAISE EXCEPTION 'invalid_order' USING ERRCODE='22023';END IF;
 SELECT name INTO name_v FROM tailo.shop_products WHERE boutique_id=p_b AND id=variant_row.product_id;
 INSERT INTO tailo.shop_order_lines VALUES(p_b,order_id_v,item_id,variant_row.sku,name_v||' · '||variant_row.label,variant_row.unit,qty_v,price_v,amount_v);
 END LOOP;
 UPDATE tailo.shop_orders SET total=total_v WHERE boutique_id=p_b AND id=order_id_v;
 RETURN jsonb_build_object('id',order_id_v);
 END IF;
 SELECT * INTO order_row FROM tailo.shop_orders WHERE boutique_id=p_b AND id=order_id_v;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(actor_id,p_b,order_row.branch_id,p_action<>'order_detail') THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501';END IF;
 IF p_action='order_detail' THEN RETURN jsonb_build_object('order',to_jsonb(order_row)||jsonb_build_object('state',CASE WHEN order_row.state='reserved' AND order_row.expires_at<=clock_timestamp() THEN 'expired' ELSE order_row.state END),'lines',(SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT sku,label,unit,qty,unit_price,amount,variant_id FROM tailo.shop_order_lines WHERE boutique_id=p_b AND order_id=order_id_v ORDER BY sku) x),'payments',(SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT kind,amount,method,reference,at FROM tailo.shop_payments WHERE boutique_id=p_b AND order_id=order_id_v ORDER BY at) x));END IF;
 IF p_action='pay' THEN
 IF order_row.state='paid' THEN RETURN '{"ok":true}';END IF;
 IF order_row.state<>'reserved' OR order_row.expires_at<=clock_timestamp() THEN RAISE EXCEPTION 'reservation_expired_or_closed' USING ERRCODE='22023';END IF;
 method_v=p_data->>'method';reference_v=coalesce(trim(p_data->>'reference'),'');amount_v=(p_data->>'amount')::bigint;
 IF amount_v IS DISTINCT FROM order_row.total OR method_v NOT IN ('cash','upi','bank','other') OR method_v IS NULL OR (method_v<>'cash' AND reference_v='') OR length(reference_v)>500 THEN RAISE EXCEPTION 'invalid_payment' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.shop_payments VALUES(p_b,order_id_v,'receipt',amount_v,method_v,reference_v,actor_id,now());
 UPDATE tailo.shop_orders SET state='paid',updated_at=now() WHERE boutique_id=p_b AND id=order_id_v;
 ELSIF p_action='pickup' THEN
 IF order_row.state='collected' THEN RETURN '{"ok":true}';END IF;
 IF order_row.state<>'paid' THEN RAISE EXCEPTION 'payment_required' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.shop_movements(boutique_id,branch_id,variant_id,kind,qty,reason,source_id,actor) SELECT p_b,order_row.branch_id,ol.variant_id,'pickup',-ol.qty,'Collected '||order_row.code,order_id_v,actor_id FROM tailo.shop_order_lines ol WHERE ol.boutique_id=p_b AND ol.order_id=order_id_v;
 UPDATE tailo.shop_orders SET state='collected',updated_at=now() WHERE boutique_id=p_b AND id=order_id_v;
 ELSIF p_action IN ('cancel','return') THEN
 IF order_row.state=(CASE WHEN p_action='cancel' THEN 'cancelled' ELSE 'returned' END) THEN RETURN '{"ok":true}';END IF;
 IF (p_action='cancel' AND order_row.state NOT IN ('reserved','paid')) OR (p_action='return' AND order_row.state<>'collected') THEN RAISE EXCEPTION 'invalid_order_state' USING ERRCODE='22023';END IF;
 reason_v=trim(p_data->>'reason');IF reason_v IS NULL OR length(reason_v) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'reason_required' USING ERRCODE='22023';END IF;
 IF order_row.state IN ('paid','collected') THEN
 IF NOT is_owner THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 method_v=p_data->>'method';reference_v=coalesce(trim(p_data->>'reference'),'');
 IF method_v NOT IN ('cash','upi','bank','other') OR method_v IS NULL OR length(reference_v) NOT BETWEEN 1 AND 500 OR (p_data->>'amount')::bigint IS DISTINCT FROM order_row.total THEN RAISE EXCEPTION 'invalid_payment' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.shop_payments VALUES(p_b,order_id_v,'refund',order_row.total,method_v,reference_v,actor_id,now());
 END IF;
 IF p_action='return' THEN INSERT INTO tailo.shop_movements(boutique_id,branch_id,variant_id,kind,qty,reason,source_id,actor) SELECT p_b,order_row.branch_id,ol.variant_id,'return',ol.qty,reason_v,order_id_v,actor_id FROM tailo.shop_order_lines ol WHERE ol.boutique_id=p_b AND ol.order_id=order_id_v;END IF;
 UPDATE tailo.shop_orders SET state=CASE WHEN p_action='cancel' THEN 'cancelled' ELSE 'returned' END,updated_at=now() WHERE boutique_id=p_b AND id=order_id_v;
 ELSE RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,reason) VALUES(p_b,actor_id,'shop.'||p_action,'shop_order',order_id_v,reason_v);
 RETURN '{"ok":true}';
END $$;
REVOKE ALL ON FUNCTION tailo.v110_shop_qty(text,numeric),tailo.v110_shop_balance(uuid,uuid,uuid),tailo.v110_shop(text,uuid,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tailo.v110_shop(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('010_products_inventory');
COMMIT;
