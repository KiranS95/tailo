-- V125: actual supplier purchase quantities separated from stock quantities.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='028_garment_cancellations') THEN RAISE EXCEPTION 'Migration 028 required';END IF;
END $$;

-- qty and unit remain the stock quantities. unit_cost is the exact price per
-- purchase_unit; legacy lines were purchased in their stock unit.
ALTER TABLE tailo.supplier_purchase_lines
 ADD COLUMN purchase_unit text,
 ADD COLUMN purchase_qty numeric(15,3);
UPDATE tailo.supplier_purchase_lines SET purchase_unit=unit,purchase_qty=qty;
ALTER TABLE tailo.supplier_purchase_lines
 ALTER COLUMN purchase_unit SET NOT NULL,
 ALTER COLUMN purchase_qty SET NOT NULL,
 ADD CONSTRAINT supplier_purchase_input_units CHECK(
  tailo.v110_shop_qty(unit,qty)
  AND tailo.v110_shop_qty(purchase_unit,purchase_qty)
  AND (
   (purchase_unit=unit AND purchase_qty=qty)
   OR (purchase_unit<>unit AND (purchase_unit IN ('box','pack','carton') OR (purchase_unit='roll' AND unit='metre')))
  )
  AND amount=round(purchase_qty*unit_cost)
 );

-- Reuse the authenticated, boutique-locked, atomic receipt transaction, existing
-- supplier balances and cumulative proportional return credits.
DO $patch$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v118_commerce(text,uuid,text,jsonb)'::regprocedure) INTO original;
 changed=replace(original,
 $$saleable_v boolean;cash_v jsonb;$$,
 $$purchase_unit_v text;purchase_qty_v numeric;converted_v boolean:=p_action='purchase_receive_converted';saleable_v boolean;cash_v jsonb;$$);
 IF changed=original THEN RAISE EXCEPTION 'Commerce declaration mismatch';END IF;
 original=changed;
 changed=replace(original,
 $$IF p_action='setup' THEN RETURN jsonb_build_object('today',today,$$,
 $$IF p_action='purchase_receive_converted' THEN p_action:='purchase_receive';END IF;
 IF p_action='setup' THEN RETURN jsonb_build_object('purchaseUnitConversion',true,'today',today,$$);
 IF changed=original THEN RAISE EXCEPTION 'Commerce setup mismatch';END IF;
 original=changed;
 changed=replace(original,
 $$amt=round(qty_v*cost_v)::bigint;total_v=total_v+amt;IF total_v>1000000000 THEN RAISE EXCEPTION 'invalid_purchase' USING ERRCODE='22023';END IF;
   INSERT INTO tailo.supplier_purchase_lines VALUES(p_b,x,sid,row_v.sku,row_v.label,row_v.unit,qty_v,cost_v,amt);$$,
 $$IF converted_v THEN
    purchase_unit_v=line_v->>'purchaseUnit';purchase_qty_v=(line_v->>'purchaseQty')::numeric;
    IF line_v->>'stockUnit' IS DISTINCT FROM row_v.unit OR purchase_unit_v IS NULL
      OR NOT tailo.v110_shop_qty(purchase_unit_v,purchase_qty_v)
      OR NOT (
       (purchase_unit_v=row_v.unit AND purchase_qty_v=qty_v)
       OR (purchase_unit_v<>row_v.unit AND (purchase_unit_v IN ('box','pack','carton') OR (purchase_unit_v='roll' AND row_v.unit='metre')))
      ) THEN RAISE EXCEPTION 'invalid_purchase_conversion' USING ERRCODE='22023';END IF;
   ELSE
    IF line_v ? 'purchaseUnit' OR line_v ? 'purchaseQty' OR line_v ? 'stockUnit' THEN RAISE EXCEPTION 'invalid_purchase_conversion' USING ERRCODE='22023';END IF;
    purchase_unit_v=row_v.unit;purchase_qty_v=qty_v;
   END IF;
   amt=round(purchase_qty_v*cost_v)::bigint;total_v=total_v+amt;IF total_v>1000000000 THEN RAISE EXCEPTION 'invalid_purchase' USING ERRCODE='22023';END IF;
   INSERT INTO tailo.supplier_purchase_lines(boutique_id,purchase_id,variant_id,sku,label,unit,qty,unit_cost,amount,purchase_unit,purchase_qty)
    VALUES(p_b,x,sid,row_v.sku,row_v.label,row_v.unit,qty_v,cost_v,amt,purchase_unit_v,purchase_qty_v);$$);
 IF changed=original THEN RAISE EXCEPTION 'Commerce receipt definition mismatch';END IF;
 EXECUTE changed;
END $patch$;
INSERT INTO tailo.schema_migrations(version) VALUES('029_purchase_unit_conversion');
COMMIT;
