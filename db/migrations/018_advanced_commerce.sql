-- V114: supplier receipts and dues, line returns, cash reconciliation and non-tax bill settings.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='017_advanced_learning') THEN RAISE EXCEPTION 'Migration 017 required';END IF;END $$;
CREATE TABLE tailo.suppliers(
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id),id uuid NOT NULL,name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 200),
 phone text NOT NULL DEFAULT '' CHECK(length(phone)<=50),reference text NOT NULL DEFAULT '' CHECK(length(reference)<=200),active boolean NOT NULL DEFAULT true,
 PRIMARY KEY(boutique_id,id));
CREATE TABLE tailo.supplier_purchases(
 boutique_id uuid NOT NULL,id uuid NOT NULL,branch_id uuid NOT NULL,supplier_id uuid NOT NULL,supplier_name text NOT NULL,
 reference text NOT NULL CHECK(length(btrim(reference)) BETWEEN 1 AND 200),received_on date NOT NULL,due_on date NOT NULL,total bigint NOT NULL CHECK(total BETWEEN 0 AND 1000000000),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id),FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id),FOREIGN KEY(boutique_id,supplier_id) REFERENCES tailo.suppliers(boutique_id,id),
 UNIQUE(boutique_id,supplier_id,reference),CHECK(due_on>=received_on));
CREATE TABLE tailo.supplier_purchase_lines(
 boutique_id uuid NOT NULL,purchase_id uuid NOT NULL,variant_id uuid NOT NULL,sku text NOT NULL,label text NOT NULL,unit text NOT NULL,
 qty numeric(15,3) NOT NULL CHECK(qty>0),unit_cost integer NOT NULL CHECK(unit_cost BETWEEN 0 AND 100000000),amount bigint NOT NULL CHECK(amount>=0),
 PRIMARY KEY(boutique_id,purchase_id,variant_id),FOREIGN KEY(boutique_id,purchase_id) REFERENCES tailo.supplier_purchases(boutique_id,id),FOREIGN KEY(boutique_id,variant_id) REFERENCES tailo.shop_variants(boutique_id,id));
CREATE TABLE tailo.supplier_credits(
 boutique_id uuid NOT NULL,id uuid NOT NULL,purchase_id uuid NOT NULL,reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),total bigint NOT NULL CHECK(total>=0),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,id,purchase_id),FOREIGN KEY(boutique_id,purchase_id) REFERENCES tailo.supplier_purchases(boutique_id,id));
CREATE TABLE tailo.supplier_credit_lines(
 boutique_id uuid NOT NULL,credit_id uuid NOT NULL,purchase_id uuid NOT NULL,variant_id uuid NOT NULL,qty numeric(15,3) NOT NULL CHECK(qty>0),amount bigint NOT NULL CHECK(amount>=0),
 PRIMARY KEY(boutique_id,credit_id,variant_id),FOREIGN KEY(boutique_id,credit_id,purchase_id) REFERENCES tailo.supplier_credits(boutique_id,id,purchase_id),
 FOREIGN KEY(boutique_id,purchase_id,variant_id) REFERENCES tailo.supplier_purchase_lines(boutique_id,purchase_id,variant_id));
CREATE TABLE tailo.supplier_transactions(
 boutique_id uuid NOT NULL,id uuid NOT NULL,purchase_id uuid NOT NULL,credit_id uuid,amount bigint NOT NULL CHECK(amount<>0 AND abs(amount)<=1000000000),
 method text NOT NULL CHECK(method IN ('cash','upi','bank','other')),reference text NOT NULL CHECK(length(btrim(reference)) BETWEEN 1 AND 500),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id),FOREIGN KEY(boutique_id,purchase_id) REFERENCES tailo.supplier_purchases(boutique_id,id),
 FOREIGN KEY(boutique_id,credit_id,purchase_id) REFERENCES tailo.supplier_credits(boutique_id,id,purchase_id),UNIQUE(boutique_id,credit_id),
 CHECK((credit_id IS NULL AND amount<0) OR (credit_id IS NOT NULL AND amount>0)));
CREATE TABLE tailo.shop_returns(
 boutique_id uuid NOT NULL,id uuid NOT NULL,order_id uuid NOT NULL,reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 total bigint NOT NULL CHECK(total>=0),method text NOT NULL CHECK(method IN ('cash','upi','bank','other')),reference text NOT NULL CHECK(length(btrim(reference)) BETWEEN 1 AND 500),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,id,order_id),FOREIGN KEY(boutique_id,order_id) REFERENCES tailo.shop_orders(boutique_id,id));
CREATE TABLE tailo.shop_return_lines(
 boutique_id uuid NOT NULL,return_id uuid NOT NULL,order_id uuid NOT NULL,variant_id uuid NOT NULL,qty numeric(15,3) NOT NULL CHECK(qty>0),amount bigint NOT NULL CHECK(amount>=0),saleable boolean NOT NULL,
 PRIMARY KEY(boutique_id,return_id,variant_id),FOREIGN KEY(boutique_id,return_id,order_id) REFERENCES tailo.shop_returns(boutique_id,id,order_id),
 FOREIGN KEY(boutique_id,order_id,variant_id) REFERENCES tailo.shop_order_lines(boutique_id,order_id,variant_id));
CREATE INDEX shop_returns_order ON tailo.shop_returns(boutique_id,order_id);
CREATE INDEX supplier_purchases_branch ON tailo.supplier_purchases(boutique_id,branch_id,received_on);
CREATE INDEX supplier_transactions_purchase ON tailo.supplier_transactions(boutique_id,purchase_id);
CREATE INDEX supplier_credit_purchase ON tailo.supplier_credits(boutique_id,purchase_id);
CREATE TABLE tailo.cash_closings(
 boutique_id uuid NOT NULL,branch_id uuid NOT NULL,day date NOT NULL,revision int NOT NULL CHECK(revision>0),id uuid NOT NULL,
 opening bigint NOT NULL CHECK(opening BETWEEN 0 AND 1000000000),inflow bigint NOT NULL CHECK(inflow>=0),outflow bigint NOT NULL CHECK(outflow>=0),
 counted bigint NOT NULL CHECK(counted BETWEEN 0 AND 1000000000),entry_count bigint NOT NULL CHECK(entry_count>=0),ledger_signature text NOT NULL,
 reason text NOT NULL CHECK(length(reason)<=500),actor uuid NOT NULL REFERENCES tailo.platform_users(id),at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,branch_id,day,revision),UNIQUE(boutique_id,id),FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id));
CREATE TABLE tailo.bill_settings(
 boutique_id uuid PRIMARY KEY REFERENCES tailo.boutiques(id),prefix text NOT NULL CHECK(prefix ~ '^[A-Z0-9]{1,12}$'),series_scope text NOT NULL CHECK(series_scope IN ('tenant','branch')),
 address text NOT NULL CHECK(length(address)<=500),contact text NOT NULL CHECK(length(contact)<=200),footer text NOT NULL CHECK(length(footer)<=500),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),updated_at timestamptz NOT NULL DEFAULT now());
-- Keep historic bill serial allocation tenant-wide; branch code can be displayed as part of the number.
DO $$ DECLARE t text;BEGIN FOREACH t IN ARRAY ARRAY['suppliers','supplier_purchases','supplier_purchase_lines','supplier_credits','supplier_credit_lines','supplier_transactions','shop_returns','shop_return_lines','cash_closings','bill_settings'] LOOP EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC,tailo_boutique_runtime,tailo_admin_runtime',t);END LOOP;END $$;
CREATE VIEW tailo.supplier_balances AS SELECT p.*,
 coalesce((SELECT sum(c.total) FROM tailo.supplier_credits c WHERE c.boutique_id=p.boutique_id AND c.purchase_id=p.id),0)::bigint credited,
 coalesce((SELECT -sum(t.amount) FROM tailo.supplier_transactions t WHERE t.boutique_id=p.boutique_id AND t.purchase_id=p.id),0)::bigint paid
 FROM tailo.supplier_purchases p;
REVOKE ALL ON tailo.supplier_balances FROM PUBLIC,tailo_boutique_runtime,tailo_admin_runtime;
CREATE OR REPLACE VIEW tailo.finance_ledger AS
 SELECT p.boutique_id,o.branch_id,'stitching'::text source,p.id::text entry_id,o.id source_id,o.number document,o.customer_name party,
 p.amount::bigint amount,CASE WHEN p.amount>0 THEN 'collection' ELSE 'refund' END kind,p.method,p.reference,p.recorded_at at,(p.recorded_at AT TIME ZONE 'Asia/Kolkata')::date entry_date
 FROM tailo.stitching_payments p JOIN tailo.stitching_orders o ON o.boutique_id=p.boutique_id AND o.id=p.order_id
 UNION ALL
 SELECT p.boutique_id,e.branch_id,'course',p.id::text,e.id,'E-'||upper(replace(e.id::text,'-','')),s.name,p.amount::bigint,CASE WHEN p.amount>0 THEN 'collection' ELSE 'refund' END,p.method,p.reference,p.recorded_at,(p.recorded_at AT TIME ZONE 'Asia/Kolkata')::date
 FROM tailo.training_payments p JOIN tailo.training_enrollments e ON e.boutique_id=p.boutique_id AND e.id=p.enrollment_id JOIN tailo.training_students s ON s.boutique_id=e.boutique_id AND s.id=e.student_id
 UNION ALL
 SELECT p.boutique_id,o.branch_id,'shop',p.order_id::text||'-'||p.kind,o.id,o.code,o.customer_name,CASE WHEN p.kind='receipt' THEN p.amount ELSE -p.amount END,CASE WHEN p.kind='receipt' THEN 'collection' ELSE 'refund' END,p.method,p.reference,p.at,(p.at AT TIME ZONE 'Asia/Kolkata')::date
 FROM tailo.shop_payments p JOIN tailo.shop_orders o ON o.boutique_id=p.boutique_id AND o.id=p.order_id
 UNION ALL
 SELECT m.boutique_id,m.branch_id,'manual',m.id::text,m.id,m.category,m.description,CASE WHEN m.direction='income' THEN m.amount::bigint ELSE -m.amount::bigint END,
 CASE WHEN m.reversal_of IS NOT NULL THEN 'reversal' ELSE m.direction END,m.method,m.reference,m.created_at,m.entry_date FROM tailo.finance_entries m
 UNION ALL
 SELECT r.boutique_id,o.branch_id,'shop',r.id::text||'-return',o.id,o.code,o.customer_name,-r.total,'refund',r.method,r.reference,r.at,(r.at AT TIME ZONE 'Asia/Kolkata')::date
 FROM tailo.shop_returns r JOIN tailo.shop_orders o ON o.boutique_id=r.boutique_id AND o.id=r.order_id
 UNION ALL
 SELECT t.boutique_id,p.branch_id,'supplier',t.id::text,p.id,p.reference,p.supplier_name,t.amount,CASE WHEN t.amount<0 THEN 'supplier_payment' ELSE 'supplier_refund' END,t.method,t.reference,t.at,(t.at AT TIME ZONE 'Asia/Kolkata')::date
 FROM tailo.supplier_transactions t JOIN tailo.supplier_purchases p ON p.boutique_id=t.boutique_id AND p.id=t.purchase_id;
CREATE OR REPLACE VIEW tailo.finance_obligations AS
 SELECT o.boutique_id,o.branch_id,'stitching'::text source,o.id source_id,o.number document,o.customer_name party,o.total::bigint total,o.discount::bigint discount,
 coalesce((SELECT sum(p.amount) FROM tailo.stitching_payments p WHERE p.boutique_id=o.boutique_id AND p.order_id=o.id),0)::bigint paid,
 CASE WHEN o.cancelled THEN 'cancelled' WHEN o.confirmed THEN 'confirmed' ELSE 'pending' END state,o.created_at,
 (SELECT coalesce(jsonb_agg(jsonb_build_object('label',i.service_name,'qty',1,'amount',i.price) ORDER BY i.id),'[]') FROM tailo.stitching_items i WHERE i.boutique_id=o.boutique_id AND i.order_id=o.id) lines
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
-- Bill snapshot configuration and numbering, applied only at issue. No tax calculations.
CREATE FUNCTION tailo.v118_bill_snapshot() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE s tailo.bill_settings%ROWTYPE;code_v text;
BEGIN
 IF NEW.source='shop' THEN
  NEW.snapshot=jsonb_set(NEW.snapshot,'{total}',to_jsonb((SELECT total FROM tailo.shop_orders WHERE boutique_id=NEW.boutique_id AND id=NEW.source_id)));
 END IF;
 SELECT * INTO s FROM tailo.bill_settings WHERE boutique_id=NEW.boutique_id;
 IF FOUND THEN
  SELECT code INTO code_v FROM tailo.branches WHERE boutique_id=NEW.boutique_id AND id=NEW.branch_id;
  NEW.number=s.prefix||'-'||CASE WHEN s.series_scope='branch' THEN upper(code_v)||'-' ELSE '' END||NEW.series_year||'-'||lpad(NEW.serial::text,greatest(6,length(NEW.serial::text)),'0');
  NEW.snapshot=NEW.snapshot||jsonb_build_object('billing',jsonb_build_object('address',s.address,'contact',s.contact,'footer',s.footer));
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER v118_bill_snapshot BEFORE INSERT ON tailo.finance_bills FOR EACH ROW EXECUTE FUNCTION tailo.v118_bill_snapshot();
-- Extend filter allow-list, preserving the existing ledger permission and bill behavior.
DO $$ DECLARE def text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v111_finance_pre112(text,uuid,text,jsonb)'::regprocedure) INTO def;
 changed=replace(def,E'\'all\',\'stitching\',\'course\',\'shop\',\'manual\'',E'\'all\',\'stitching\',\'course\',\'shop\',\'manual\',\'supplier\'');
 IF changed=def THEN RAISE EXCEPTION 'Finance filter definition mismatch';END IF;
 def=changed;changed=replace(def,$body$'currentState',ob.state,'paid',ob.paid,'balance'$body$,$body$'currentState',ob.state,'currentTotal',ob.total,'paid',ob.paid,'balance'$body$);
 IF changed=def THEN RAISE EXCEPTION 'Finance bill definition mismatch';END IF;EXECUTE changed;
END $$;
CREATE FUNCTION tailo.v118_cash(p_b uuid,p_branch uuid,p_day date) RETURNS jsonb LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT jsonb_build_object('inflow',coalesce(sum(amount) FILTER(WHERE amount>0),0),'outflow',coalesce(-sum(amount) FILTER(WHERE amount<0),0),'entryCount',count(*),
 'signature',md5(coalesce(string_agg(source||':'||entry_id||':'||amount,',' ORDER BY source,entry_id),'')))
 FROM tailo.finance_ledger WHERE boutique_id=p_b AND branch_id=p_branch AND entry_date=p_day AND method='cash'
$$;
CREATE FUNCTION tailo.v118_commerce(p_token text,p_b uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;own boolean;bid uuid;x uuid;sup uuid;sid uuid;off_v integer;q text;today date:=clock_timestamp() AT TIME ZONE 'Asia/Kolkata';d date;due date;
 method_v text;ref_v text;reason_v text;qty_v numeric;prior_qty numeric;prior_amount bigint;amt bigint;total_v bigint:=0;cost_v integer;credit_v bigint;paid_v bigint;refund_v bigint;
 line_v jsonb;lines_v jsonb;row_v tailo.shop_variants%ROWTYPE;purchase_v tailo.supplier_balances%ROWTYPE;pl tailo.supplier_purchase_lines%ROWTYPE;sl tailo.shop_order_lines%ROWTYPE;order_v tailo.shop_orders%ROWTYPE;
 saleable_v boolean;cash_v jsonb;opening_v bigint;counted_v bigint;rev int;sign_v text;prefix_v text;scope_v text;result jsonb;
BEGIN
 a=tailo.v103_require(p_token,p_b);PERFORM 1 FROM tailo.boutiques WHERE id=p_b FOR UPDATE;a=tailo.v103_require(p_token,p_b);
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_b AND user_id=a AND status='active';
 IF own IS DISTINCT FROM true THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 bid=nullif(p_data->>'branchId','')::uuid;x=nullif(p_data->>'id','')::uuid;off_v=coalesce((p_data->>'offset')::int,0);q=lower(coalesce(p_data->>'search',''));
 IF off_v NOT BETWEEN 0 AND 1000000 OR length(q)>200 THEN RAISE EXCEPTION 'invalid_search' USING ERRCODE='22023';END IF;
 IF p_action='setup' THEN RETURN jsonb_build_object('today',today,'branches',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name,is_active FROM tailo.branches WHERE boutique_id=p_b ORDER BY is_default DESC,name) z),'billing',coalesce((SELECT to_jsonb(s)-'boutique_id'-'actor' FROM tailo.bill_settings s WHERE boutique_id=p_b),jsonb_build_object('prefix','INV','series_scope','tenant','address','','contact','','footer','')));END IF;
 IF p_action='supplier_list' THEN RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name,phone,reference,active FROM tailo.suppliers WHERE boutique_id=p_b AND (strpos(lower(name),q)>0 OR strpos(lower(reference),q)>0) ORDER BY name,id LIMIT 101 OFFSET off_v) z);END IF;
 IF p_action='supplier_save' THEN
 IF x IS NULL OR (p_data->>'active') IS NULL THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 IF NOT EXISTS(SELECT 1 FROM tailo.suppliers WHERE boutique_id=p_b AND id=x) THEN PERFORM tailo.v112_guard(p_token,p_b,'shop');END IF;
 INSERT INTO tailo.suppliers VALUES(p_b,x,btrim(p_data->>'name'),coalesce(btrim(p_data->>'phone'),''),coalesce(btrim(p_data->>'reference'),''),(p_data->>'active')::boolean)
 ON CONFLICT(boutique_id,id) DO UPDATE SET name=excluded.name,phone=excluded.phone,reference=excluded.reference,active=excluded.active;
 ELSIF p_action='billing_save' THEN
 prefix_v=upper(btrim(p_data->>'prefix'));scope_v=p_data->>'seriesScope';
 INSERT INTO tailo.bill_settings VALUES(p_b,prefix_v,scope_v,coalesce(btrim(p_data->>'address'),''),coalesce(btrim(p_data->>'contact'),''),coalesce(btrim(p_data->>'footer'),''),a,now())
 ON CONFLICT(boutique_id) DO UPDATE SET prefix=excluded.prefix,series_scope=excluded.series_scope,address=excluded.address,contact=excluded.contact,footer=excluded.footer,actor=a,updated_at=now();
 ELSIF p_action IN ('purchase_list','supplier_summary','cash_read','cash_close','purchase_receive') THEN
 IF NOT tailo.v104_branch_allowed(a,p_b,bid,p_action='purchase_receive') THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
 IF p_action='purchase_list' THEN RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,reference,supplier_name,received_on,due_on,total,credited,paid,total-credited-paid balance FROM tailo.supplier_balances WHERE boutique_id=p_b AND branch_id=bid AND (strpos(lower(supplier_name),q)>0 OR strpos(lower(reference),q)>0) ORDER BY received_on DESC,created_at DESC,id LIMIT 101 OFFSET off_v) z);END IF;
 IF p_action='supplier_summary' THEN RETURN (SELECT jsonb_build_object('purchases',coalesce(sum(total),0),'credits',coalesce(sum(credited),0),'paid',coalesce(sum(paid),0),'due',coalesce(sum(total-credited-paid),0),'overdue',coalesce(sum(total-credited-paid) FILTER(WHERE due_on<today),0),
 'bySupplier',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT supplier_id,(SELECT name FROM tailo.suppliers s WHERE s.boutique_id=p_b AND s.id=l.supplier_id) name,sum(total-credited-paid) due,coalesce(sum(total-credited-paid) FILTER(WHERE due_on<today),0) overdue FROM tailo.supplier_balances l WHERE boutique_id=p_b AND branch_id=bid GROUP BY supplier_id HAVING sum(total-credited-paid)>0 ORDER BY overdue DESC,due DESC,supplier_id LIMIT 100) z))
 FROM tailo.supplier_balances WHERE boutique_id=p_b AND branch_id=bid);END IF;
 IF p_action IN ('cash_read','cash_close') THEN
  d=(p_data->>'day')::date;IF d IS NULL OR d>today OR d<'2000-01-01' THEN RAISE EXCEPTION 'invalid_dates' USING ERRCODE='22023';END IF;
  cash_v=tailo.v118_cash(p_b,bid,d);
  IF p_action='cash_read' THEN RETURN cash_v||jsonb_build_object('revisions',(SELECT coalesce(jsonb_agg(z ORDER BY revision DESC),'[]') FROM (SELECT revision,id,opening,inflow,outflow,counted,opening+inflow-outflow expected,counted-opening-inflow+outflow difference,entry_count,ledger_signature,reason,at FROM tailo.cash_closings WHERE boutique_id=p_b AND branch_id=bid AND day=d ORDER BY revision DESC LIMIT 50) z));END IF;
  IF x IS NULL THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
  IF EXISTS(SELECT 1 FROM tailo.cash_closings WHERE boutique_id=p_b AND id=x) THEN RAISE EXCEPTION 'duplicate_transaction' USING ERRCODE='23505';END IF;
  opening_v=(p_data->>'opening')::bigint;counted_v=(p_data->>'counted')::bigint;reason_v=btrim(coalesce(p_data->>'reason',''));sign_v=p_data->>'signature';
  SELECT coalesce(max(revision),0)+1 INTO rev FROM tailo.cash_closings WHERE boutique_id=p_b AND branch_id=bid AND day=d;
  IF sign_v IS DISTINCT FROM cash_v->>'signature' OR (p_data->>'expectedRevision')::int IS DISTINCT FROM rev-1 THEN RAISE EXCEPTION 'cash_changed' USING ERRCODE='22023';END IF;
  IF opening_v IS NULL OR counted_v IS NULL OR opening_v NOT BETWEEN 0 AND 1000000000 OR counted_v NOT BETWEEN 0 AND 1000000000 OR length(reason_v)>500 OR ((rev>1 OR counted_v<>opening_v+(cash_v->>'inflow')::bigint-(cash_v->>'outflow')::bigint) AND length(reason_v)=0) THEN RAISE EXCEPTION 'cash_reason_required' USING ERRCODE='22023';END IF;
  INSERT INTO tailo.cash_closings VALUES(p_b,bid,d,rev,x,opening_v,(cash_v->>'inflow')::bigint,(cash_v->>'outflow')::bigint,counted_v,(cash_v->>'entryCount')::bigint,sign_v,reason_v,a,now());
 ELSE
  PERFORM tailo.v112_guard(p_token,p_b,'shop');PERFORM tailo.v112_guard(p_token,p_b,'finance');
  sup=(p_data->>'supplierId')::uuid;ref_v=btrim(p_data->>'reference');d=(p_data->>'receivedOn')::date;due=(p_data->>'dueOn')::date;lines_v=p_data->'lines';
  IF x IS NULL OR d IS NULL OR d<>today OR due IS NULL OR due<d OR due>d+730 OR ref_v IS NULL OR length(ref_v) NOT BETWEEN 1 AND 200 OR jsonb_typeof(lines_v) IS DISTINCT FROM 'array' OR jsonb_array_length(lines_v) NOT BETWEEN 1 AND 30 THEN RAISE EXCEPTION 'invalid_purchase' USING ERRCODE='22023';END IF;
  SELECT name INTO reason_v FROM tailo.suppliers WHERE boutique_id=p_b AND id=sup AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'supplier_access_required' USING ERRCODE='42501';END IF;
  INSERT INTO tailo.supplier_purchases(boutique_id,id,branch_id,supplier_id,supplier_name,reference,received_on,due_on,total,actor) VALUES(p_b,x,bid,sup,reason_v,ref_v,d,due,0,a);
  FOR line_v IN SELECT value FROM jsonb_array_elements(lines_v) LOOP
   sid=(line_v->>'variantId')::uuid;qty_v=(line_v->>'qty')::numeric;cost_v=(line_v->>'unitCost')::int;
   SELECT v.* INTO row_v FROM tailo.shop_variants v JOIN tailo.shop_products p ON p.boutique_id=v.boutique_id AND p.id=v.product_id JOIN tailo.shop_categories c ON c.boutique_id=p.boutique_id AND c.id=p.category_id WHERE v.boutique_id=p_b AND v.id=sid AND v.active AND p.active AND c.active;
   IF NOT FOUND OR NOT tailo.v110_shop_qty(row_v.unit,qty_v) OR cost_v IS NULL OR cost_v NOT BETWEEN 0 AND 100000000 THEN RAISE EXCEPTION 'invalid_purchase_line' USING ERRCODE='22023';END IF;
   amt=round(qty_v*cost_v)::bigint;total_v=total_v+amt;IF total_v>1000000000 THEN RAISE EXCEPTION 'invalid_purchase' USING ERRCODE='22023';END IF;
   INSERT INTO tailo.supplier_purchase_lines VALUES(p_b,x,sid,row_v.sku,row_v.label,row_v.unit,qty_v,cost_v,amt);
   INSERT INTO tailo.shop_movements(boutique_id,branch_id,variant_id,kind,qty,reason,source_id,actor) VALUES(p_b,bid,sid,'receipt',qty_v,'Supplier receipt '||ref_v,x,a);
  END LOOP;
  UPDATE tailo.supplier_purchases SET total=total_v WHERE boutique_id=p_b AND id=x;
 END IF;
 ELSIF p_action IN ('purchase_detail','supplier_pay','supplier_return') THEN
  SELECT * INTO purchase_v FROM tailo.supplier_balances WHERE boutique_id=p_b AND id=(p_data->>'purchaseId')::uuid;
  IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_b,purchase_v.branch_id,p_action<>'purchase_detail') THEN RAISE EXCEPTION 'purchase_access_required' USING ERRCODE='42501';END IF;
  bid=purchase_v.branch_id;
  IF p_action='purchase_detail' THEN RETURN jsonb_build_object('purchase',to_jsonb(purchase_v)||jsonb_build_object('balance',purchase_v.total-purchase_v.credited-purchase_v.paid),
  'lines',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT l.*,coalesce((SELECT sum(qty) FROM tailo.supplier_credit_lines c WHERE c.boutique_id=p_b AND c.purchase_id=l.purchase_id AND c.variant_id=l.variant_id),0) returned,coalesce((SELECT sum(amount) FROM tailo.supplier_credit_lines c WHERE c.boutique_id=p_b AND c.purchase_id=l.purchase_id AND c.variant_id=l.variant_id),0) credited FROM tailo.supplier_purchase_lines l WHERE l.boutique_id=p_b AND l.purchase_id=purchase_v.id ORDER BY sku) z),
  'payments',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,amount,method,reference,at FROM tailo.supplier_transactions WHERE boutique_id=p_b AND purchase_id=purchase_v.id ORDER BY at DESC,id LIMIT 200) z),
  'credits',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT c.id,c.reason,c.total,c.at,(SELECT coalesce(jsonb_agg(jsonb_build_object('sku',l.sku,'label',l.label,'qty',cl.qty,'unit',l.unit,'amount',cl.amount) ORDER BY l.sku),'[]') FROM tailo.supplier_credit_lines cl JOIN tailo.supplier_purchase_lines l ON l.boutique_id=cl.boutique_id AND l.purchase_id=cl.purchase_id AND l.variant_id=cl.variant_id WHERE cl.boutique_id=p_b AND cl.credit_id=c.id) lines FROM tailo.supplier_credits c WHERE c.boutique_id=p_b AND c.purchase_id=purchase_v.id ORDER BY c.at DESC,c.id LIMIT 100) z));END IF;
  IF x IS NULL THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
  method_v=p_data->>'method';ref_v=btrim(coalesce(p_data->>'reference',''));
  IF p_action='supplier_pay' THEN
   amt=(p_data->>'amount')::bigint;
   IF amt IS NULL OR amt<=0 OR amt>purchase_v.total-purchase_v.credited-purchase_v.paid OR method_v IS NULL OR method_v NOT IN ('cash','upi','bank','other') OR length(ref_v) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'invalid_supplier_payment' USING ERRCODE='22023';END IF;
   INSERT INTO tailo.supplier_transactions VALUES(p_b,x,purchase_v.id,NULL,-amt,method_v,ref_v,a,now());
  ELSE
   lines_v=p_data->'lines';reason_v=btrim(p_data->>'reason');
   IF reason_v IS NULL OR length(reason_v) NOT BETWEEN 1 AND 500 OR jsonb_typeof(lines_v) IS DISTINCT FROM 'array' OR jsonb_array_length(lines_v) NOT BETWEEN 1 AND 30 THEN RAISE EXCEPTION 'invalid_return' USING ERRCODE='22023';END IF;
   INSERT INTO tailo.supplier_credits VALUES(p_b,x,purchase_v.id,reason_v,0,a,now());
   FOR line_v IN SELECT value FROM jsonb_array_elements(lines_v) LOOP
    sid=(line_v->>'variantId')::uuid;qty_v=(line_v->>'qty')::numeric;
    SELECT * INTO pl FROM tailo.supplier_purchase_lines WHERE boutique_id=p_b AND purchase_id=purchase_v.id AND variant_id=sid;
    IF NOT FOUND OR NOT tailo.v110_shop_qty(pl.unit,qty_v) THEN RAISE EXCEPTION 'invalid_return' USING ERRCODE='22023';END IF;
    SELECT coalesce(sum(qty),0),coalesce(sum(amount),0) INTO prior_qty,prior_amount FROM tailo.supplier_credit_lines WHERE boutique_id=p_b AND purchase_id=purchase_v.id AND variant_id=sid;
    IF qty_v+prior_qty>pl.qty OR qty_v>(tailo.v110_shop_balance(p_b,bid,sid)->>'available')::numeric THEN RAISE EXCEPTION 'return_quantity_unavailable' USING ERRCODE='22023';END IF;
    amt=round(pl.amount*(prior_qty+qty_v)/pl.qty)::bigint-prior_amount;total_v=total_v+amt;
    INSERT INTO tailo.supplier_credit_lines VALUES(p_b,x,purchase_v.id,sid,qty_v,amt);
    INSERT INTO tailo.shop_movements(boutique_id,branch_id,variant_id,kind,qty,reason,source_id,actor) VALUES(p_b,bid,sid,'adjust_out',-qty_v,'Supplier return: '||left(reason_v,480),x,a);
   END LOOP;
   refund_v=greatest(0,purchase_v.paid-(purchase_v.total-purchase_v.credited-total_v));
   IF (p_data->>'expectedCredit')::bigint IS DISTINCT FROM total_v OR (p_data->>'refundAmount')::bigint IS DISTINCT FROM refund_v THEN RAISE EXCEPTION 'return_amount_changed' USING ERRCODE='22023';END IF;
   UPDATE tailo.supplier_credits SET total=total_v WHERE boutique_id=p_b AND id=x;
   IF refund_v>0 THEN
    IF method_v IS NULL OR method_v NOT IN ('cash','upi','bank','other') OR length(ref_v) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'invalid_supplier_payment' USING ERRCODE='22023';END IF;
    INSERT INTO tailo.supplier_transactions VALUES(p_b,gen_random_uuid(),purchase_v.id,x,refund_v,method_v,ref_v,a,now());
   END IF;
  END IF;
 ELSIF p_action='shop_return' THEN
  SELECT * INTO order_v FROM tailo.shop_orders WHERE boutique_id=p_b AND id=(p_data->>'orderId')::uuid;
  IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_b,order_v.branch_id,true) THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501';END IF;
  bid=order_v.branch_id;lines_v=p_data->'lines';reason_v=btrim(p_data->>'reason');method_v=p_data->>'method';ref_v=btrim(coalesce(p_data->>'reference',''));
  IF x IS NULL OR order_v.state<>'collected' OR reason_v IS NULL OR length(reason_v) NOT BETWEEN 1 AND 500 OR method_v IS NULL OR method_v NOT IN ('cash','upi','bank','other') OR length(ref_v) NOT BETWEEN 1 AND 500 OR jsonb_typeof(lines_v) IS DISTINCT FROM 'array' OR jsonb_array_length(lines_v) NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'invalid_return' USING ERRCODE='22023';END IF;
  INSERT INTO tailo.shop_returns VALUES(p_b,x,order_v.id,reason_v,0,method_v,ref_v,a,now());
  FOR line_v IN SELECT value FROM jsonb_array_elements(lines_v) LOOP
   sid=(line_v->>'variantId')::uuid;qty_v=(line_v->>'qty')::numeric;saleable_v=(line_v->>'saleable')::boolean;
   SELECT * INTO sl FROM tailo.shop_order_lines WHERE boutique_id=p_b AND order_id=order_v.id AND variant_id=sid;
   IF NOT FOUND OR NOT tailo.v110_shop_qty(sl.unit,qty_v) OR saleable_v IS NULL THEN RAISE EXCEPTION 'invalid_return' USING ERRCODE='22023';END IF;
   SELECT coalesce(sum(qty),0),coalesce(sum(amount),0) INTO prior_qty,prior_amount FROM tailo.shop_return_lines WHERE boutique_id=p_b AND order_id=order_v.id AND variant_id=sid;
   IF qty_v+prior_qty>sl.qty THEN RAISE EXCEPTION 'return_quantity_unavailable' USING ERRCODE='22023';END IF;
   amt=round(sl.amount*(prior_qty+qty_v)/sl.qty)::bigint-prior_amount;total_v=total_v+amt;
   INSERT INTO tailo.shop_return_lines VALUES(p_b,x,order_v.id,sid,qty_v,amt,saleable_v);
   IF saleable_v THEN INSERT INTO tailo.shop_movements(boutique_id,branch_id,variant_id,kind,qty,reason,source_id,actor) VALUES(p_b,bid,sid,'return',qty_v,'Customer return: '||left(reason_v,480),x,a);END IF;
  END LOOP;
  IF (p_data->>'expectedRefund')::bigint IS DISTINCT FROM total_v THEN RAISE EXCEPTION 'return_amount_changed' USING ERRCODE='22023';END IF;
  UPDATE tailo.shop_returns SET total=total_v WHERE boutique_id=p_b AND id=x;
  IF NOT EXISTS(SELECT 1 FROM tailo.shop_order_lines l WHERE l.boutique_id=p_b AND l.order_id=order_v.id AND l.qty>coalesce((SELECT sum(qty) FROM tailo.shop_return_lines r WHERE r.boutique_id=p_b AND r.order_id=order_v.id AND r.variant_id=l.variant_id),0)) THEN UPDATE tailo.shop_orders SET state='returned',updated_at=now() WHERE boutique_id=p_b AND id=order_v.id;END IF;
 ELSE RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_b,a,'commerce.'||p_action,'commerce',coalesce(x,p_b));
 RETURN jsonb_build_object('ok',true,'id',x,'total',total_v);
END $$;
-- Extend the existing authenticated shop detail and lock-protected return path.
DO $patch$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v110_shop_pre112(text,uuid,text,jsonb)'::regprocedure) INTO original;
 changed=replace(original,
 $$IF p_action='order_detail' THEN RETURN jsonb_build_object$$,
 $$IF p_action='return' AND EXISTS(SELECT 1 FROM tailo.shop_returns WHERE boutique_id=p_b AND order_id=order_id_v) THEN RAISE EXCEPTION 'use_line_return' USING ERRCODE='22023';END IF;
 IF p_action='order_detail' THEN RETURN jsonb_build_object$$);
 IF changed=original THEN RAISE EXCEPTION 'Shop detail definition mismatch';END IF;
 original=changed;
 changed=replace(original,
 $$SELECT sku,label,unit,qty,unit_price,amount,variant_id FROM tailo.shop_order_lines WHERE boutique_id=p_b AND order_id=order_id_v ORDER BY sku$$,
 $$SELECT l.sku,l.label,l.unit,l.qty,l.unit_price,l.amount,l.variant_id,
 CASE WHEN order_row.state='returned' AND NOT EXISTS(SELECT 1 FROM tailo.shop_returns WHERE boutique_id=p_b AND order_id=order_id_v) THEN l.qty ELSE coalesce((SELECT sum(r.qty) FROM tailo.shop_return_lines r WHERE r.boutique_id=p_b AND r.order_id=order_id_v AND r.variant_id=l.variant_id),0) END returned,
 CASE WHEN order_row.state='returned' AND NOT EXISTS(SELECT 1 FROM tailo.shop_returns WHERE boutique_id=p_b AND order_id=order_id_v) THEN l.amount ELSE coalesce((SELECT sum(r.amount) FROM tailo.shop_return_lines r WHERE r.boutique_id=p_b AND r.order_id=order_id_v AND r.variant_id=l.variant_id),0) END refunded
 FROM tailo.shop_order_lines l WHERE l.boutique_id=p_b AND l.order_id=order_id_v ORDER BY l.sku$$);
 IF changed=original THEN RAISE EXCEPTION 'Shop lines definition mismatch';END IF;
 original=changed;
 changed=replace(original,
 $$SELECT kind,amount,method,reference,at FROM tailo.shop_payments WHERE boutique_id=p_b AND order_id=order_id_v ORDER BY at$$,
 $$SELECT * FROM (SELECT kind,amount,method,reference,at,order_id::text||'-'||kind payment_id FROM tailo.shop_payments WHERE boutique_id=p_b AND order_id=order_id_v
 UNION ALL SELECT 'refund',total,method,reference,at,id::text FROM tailo.shop_returns WHERE boutique_id=p_b AND order_id=order_id_v) payments ORDER BY at,payment_id$$);
 IF changed=original THEN RAISE EXCEPTION 'Shop payment definition mismatch';END IF;
 original=changed;
 changed=replace(original,
 $$'payments',(SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT * FROM (SELECT kind,amount$$,
 $$'returns',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT r.id,r.reason,r.total,r.method,r.reference,r.at,(SELECT coalesce(jsonb_agg(jsonb_build_object('sku',l.sku,'label',l.label,'qty',rl.qty,'unit',l.unit,'amount',rl.amount,'saleable',rl.saleable) ORDER BY l.sku),'[]') FROM tailo.shop_return_lines rl JOIN tailo.shop_order_lines l ON l.boutique_id=rl.boutique_id AND l.order_id=rl.order_id AND l.variant_id=rl.variant_id WHERE rl.boutique_id=p_b AND rl.return_id=r.id) lines FROM tailo.shop_returns r WHERE r.boutique_id=p_b AND r.order_id=order_id_v ORDER BY r.at DESC,r.id LIMIT 100) z),
 'payments',(SELECT coalesce(jsonb_agg(x),'[]') FROM (SELECT * FROM (SELECT kind,amount$$);
 IF changed=original THEN RAISE EXCEPTION 'Shop return history definition mismatch';END IF;
 EXECUTE changed;
END $patch$;
-- Customer tracking uses the same refund totals and doesn't expose suppliers or internal reasons.
DO $patch$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v113_customer(text,text,text,jsonb)'::regprocedure) INTO original;
 changed=replace(original,
 $$SELECT o.id,o.code,o.total,CASE WHEN o.state='reserved'$$,
 $$SELECT o.id,o.code,o.total,coalesce((SELECT sum(return_row.total) FROM tailo.shop_returns return_row WHERE return_row.boutique_id=b AND return_row.order_id=o.id),0)::bigint refunded,CASE WHEN o.state='reserved'$$);
 IF changed=original THEN RAISE EXCEPTION 'Storefront order definition mismatch';END IF;
 original=changed;
 changed=replace(original,
 $$FROM tailo.shop_payments WHERE boutique_id=b AND order_id=o.id),0) paid,$$,
 $$FROM tailo.shop_payments WHERE boutique_id=b AND order_id=o.id),0)-coalesce((SELECT sum(return_row.total) FROM tailo.shop_returns return_row WHERE return_row.boutique_id=b AND return_row.order_id=o.id),0) paid,$$);
 IF changed=original THEN RAISE EXCEPTION 'Storefront payment definition mismatch';END IF;
 EXECUTE changed;
END $patch$;
REVOKE ALL ON FUNCTION tailo.v118_bill_snapshot(),tailo.v118_cash(uuid,uuid,date),tailo.v118_commerce(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v118_commerce(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('018_advanced_commerce');
COMMIT;
