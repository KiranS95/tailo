-- V108: common cash ledger and non-tax billing. Existing payment rows are authoritative.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='010_products_inventory') THEN RAISE EXCEPTION 'Migration 010 required'; END IF; END $$;
CREATE TABLE tailo.finance_entries(
 boutique_id uuid NOT NULL,id uuid NOT NULL,branch_id uuid NOT NULL,
 direction text NOT NULL CHECK(direction IN ('income','expense')),amount integer NOT NULL CHECK(amount BETWEEN 1 AND 100000000),
 category text NOT NULL CHECK(length(btrim(category)) BETWEEN 1 AND 100),description text NOT NULL CHECK(length(btrim(description)) BETWEEN 1 AND 500),
 method text NOT NULL CHECK(method IN ('cash','upi','bank','other')),reference text NOT NULL CHECK(length(reference)<=200),
 entry_date date NOT NULL,reversal_of uuid,actor uuid NOT NULL REFERENCES tailo.platform_users(id),created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id),FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id),
 FOREIGN KEY(boutique_id,reversal_of) REFERENCES tailo.finance_entries(boutique_id,id),UNIQUE(boutique_id,reversal_of)
);
CREATE TABLE tailo.finance_bills(
 boutique_id uuid NOT NULL,id uuid NOT NULL DEFAULT gen_random_uuid(),branch_id uuid NOT NULL,source text NOT NULL CHECK(source IN ('stitching','course','shop')),source_id uuid NOT NULL,
 number text NOT NULL,series_year int NOT NULL,serial bigint NOT NULL,
 snapshot jsonb NOT NULL CHECK(jsonb_typeof(snapshot)='object'),issued_at timestamptz NOT NULL DEFAULT now(),actor uuid NOT NULL REFERENCES tailo.platform_users(id),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,source,source_id),UNIQUE(boutique_id,number),UNIQUE(boutique_id,series_year,serial),
 FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id)
);
ALTER TABLE tailo.finance_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE tailo.finance_bills ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON tailo.finance_entries,tailo.finance_bills FROM PUBLIC;
CREATE INDEX finance_entry_date ON tailo.finance_entries(boutique_id,branch_id,entry_date);
-- Internal projections only, never granted to runtime. Amount is a signed cash movement.
CREATE VIEW tailo.finance_ledger AS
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
 CASE WHEN m.reversal_of IS NOT NULL THEN 'reversal' ELSE m.direction END,m.method,m.reference,m.created_at,m.entry_date FROM tailo.finance_entries m;
REVOKE ALL ON tailo.finance_ledger FROM PUBLIC;
CREATE VIEW tailo.finance_obligations AS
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
 SELECT o.boutique_id,o.branch_id,'shop',o.id,o.code,o.customer_name,o.total,0::bigint,
 coalesce((SELECT sum(CASE WHEN p.kind='receipt' THEN p.amount ELSE -p.amount END) FROM tailo.shop_payments p WHERE p.boutique_id=o.boutique_id AND p.order_id=o.id),0)::bigint,
 CASE WHEN o.state='reserved' AND o.expires_at<=clock_timestamp() THEN 'expired' ELSE o.state END,o.created_at,
 (SELECT coalesce(jsonb_agg(jsonb_build_object('label',l.label,'qty',l.qty,'unit',l.unit,'amount',l.amount) ORDER BY l.sku),'[]') FROM tailo.shop_order_lines l WHERE l.boutique_id=o.boutique_id AND l.order_id=o.id)
 FROM tailo.shop_orders o;
REVOKE ALL ON tailo.finance_obligations FROM PUBLIC;
CREATE FUNCTION tailo.v111_finance(p_token text,p_b uuid,p_action text,p_data jsonb) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; own boolean; fin boolean; rep boolean; branches uuid[]; bid uuid; d1 date; d2 date; today date:=(now() AT TIME ZONE 'Asia/Kolkata')::date; src text; method_v text; off_v int; x uuid; amount_v int; direction_v text; category_v text; desc_v text; ref_v text; e tailo.finance_entries%ROWTYPE; ob record; bill tailo.finance_bills%ROWTYPE; serial_v bigint; yr int; number_v text; snap jsonb; q text;
BEGIN
 a=tailo.v103_require(p_token,p_b);
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023'; END IF;
 IF p_action IN ('entry','reverse','bill_issue') THEN PERFORM 1 FROM tailo.boutiques WHERE id=p_b FOR UPDATE; a=tailo.v103_require(p_token,p_b); END IF;
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_b AND user_id=a AND status='active';
 SELECT own OR EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=p_b AND mr.user_id=a AND rp.permission_code='finance.view'),
 own OR EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=p_b AND mr.user_id=a AND rp.permission_code='reports.view') INTO fin,rep;
 IF NOT(fin OR rep) THEN RAISE EXCEPTION 'finance_permission_required' USING ERRCODE='42501'; END IF;
 IF p_action='setup' THEN RETURN jsonb_build_object('owner',own,'finance',fin,'reports',rep,'today',today,'branches',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name,is_active FROM tailo.branches WHERE boutique_id=p_b AND tailo.v104_branch_allowed(a,p_b,id,false) ORDER BY is_default DESC,name) z)); END IF;
 IF p_action<>'summary' AND NOT fin THEN RAISE EXCEPTION 'finance_permission_required' USING ERRCODE='42501'; END IF;
 IF p_action IN ('entry','reverse','bill_issue') AND NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
 bid=nullif(p_data->>'branchId','')::uuid;
 IF bid IS NOT NULL AND NOT tailo.v104_branch_allowed(a,p_b,bid,false) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 SELECT coalesce(array_agg(id),'{}') INTO branches FROM tailo.branches WHERE boutique_id=p_b AND (bid IS NULL OR id=bid) AND tailo.v104_branch_allowed(a,p_b,id,false);
 d1=coalesce((p_data->>'from')::date,date_trunc('month',today)::date); d2=coalesce((p_data->>'to')::date,today);
 IF d1>d2 OR d2-d1>366 OR d1<'2000-01-01' OR d2>today THEN RAISE EXCEPTION 'invalid_dates' USING ERRCODE='22023'; END IF;
 src=coalesce(p_data->>'source','all');method_v=coalesce(p_data->>'methodFilter','all');q=lower(coalesce(p_data->>'search',''));off_v=coalesce((p_data->>'offset')::int,0);
 IF src NOT IN ('all','stitching','course','shop','manual') OR method_v NOT IN ('all','cash','upi','bank','other') OR off_v NOT BETWEEN 0 AND 1000000 OR length(q)>200 THEN RAISE EXCEPTION 'invalid_filter' USING ERRCODE='22023';END IF;
 IF p_action='summary' THEN
 RETURN (WITH l AS (SELECT * FROM tailo.finance_ledger WHERE boutique_id=p_b AND branch_id=ANY(branches) AND entry_date BETWEEN d1 AND d2 AND (src='all' OR source=src) AND (method_v='all' OR method=method_v))
 SELECT jsonb_build_object('inflow',coalesce(sum(amount) FILTER(WHERE amount>0),0),'outflow',coalesce(-sum(amount) FILTER(WHERE amount<0),0),'net',coalesce(sum(amount),0),'collections',coalesce(sum(amount) FILTER(WHERE kind='collection'),0),'refunds',coalesce(-sum(amount) FILTER(WHERE kind='refund'),0),
 'bySource',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT source,coalesce(sum(amount) FILTER(WHERE amount>0),0) inflow,coalesce(-sum(amount) FILTER(WHERE amount<0),0) outflow,sum(amount) net FROM l GROUP BY source ORDER BY source) z),
 'byMethod',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT method,coalesce(sum(amount) FILTER(WHERE amount>0),0) inflow,coalesce(-sum(amount) FILTER(WHERE amount<0),0) outflow,sum(amount) net FROM l GROUP BY method ORDER BY method) z),
 'byBranch',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT b.name,coalesce(sum(l.amount) FILTER(WHERE l.amount>0),0) inflow,coalesce(-sum(l.amount) FILTER(WHERE l.amount<0),0) outflow,coalesce(sum(l.amount),0) net FROM l JOIN tailo.branches b ON b.boutique_id=p_b AND b.id=l.branch_id GROUP BY b.id,b.name ORDER BY b.name) z),
 'balance',(SELECT coalesce(sum(greatest(total-paid,0)),0) FROM tailo.finance_obligations WHERE boutique_id=p_b AND branch_id=ANY(branches) AND state IN ('confirmed','active','suspended') AND (src='all' OR source=src)),
 'pending',(SELECT coalesce(sum(greatest(total-paid,0)),0) FROM tailo.finance_obligations WHERE boutique_id=p_b AND branch_id=ANY(branches) AND state IN ('pending','reserved') AND (src='all' OR source=src))) FROM l);
 END IF;
 IF p_action='ledger' THEN RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT l.*,b.name branch,(SELECT reversal_of FROM tailo.finance_entries m WHERE l.source='manual' AND m.boutique_id=p_b AND m.id=l.source_id) reversal_of,EXISTS(SELECT 1 FROM tailo.finance_entries m WHERE l.source='manual' AND m.boutique_id=p_b AND m.reversal_of=l.source_id) reversed FROM tailo.finance_ledger l JOIN tailo.branches b ON b.boutique_id=l.boutique_id AND b.id=l.branch_id WHERE l.boutique_id=p_b AND l.branch_id=ANY(branches) AND l.entry_date BETWEEN d1 AND d2 AND (src='all' OR l.source=src) AND (method_v='all' OR l.method=method_v) AND (strpos(lower(l.document),q)>0 OR strpos(lower(l.party),q)>0 OR strpos(lower(l.reference),q)>0) ORDER BY l.entry_date DESC,l.at DESC,l.source,l.entry_id LIMIT 101 OFFSET off_v) z); END IF;
 IF p_action='obligations' THEN RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT o.source,o.source_id,o.document,o.party,o.total,o.paid,o.state,o.created_at,b.name branch,f.number bill_number FROM tailo.finance_obligations o JOIN tailo.branches b ON b.boutique_id=o.boutique_id AND b.id=o.branch_id LEFT JOIN tailo.finance_bills f ON f.boutique_id=o.boutique_id AND f.source=o.source AND f.source_id=o.source_id WHERE o.boutique_id=p_b AND o.branch_id=ANY(branches) AND (src='all' OR o.source=src) AND ((p_data->>'outstanding') IS DISTINCT FROM 'true' OR (o.total>o.paid AND o.state IN ('confirmed','active','suspended','pending','reserved'))) AND (strpos(lower(o.party),q)>0 OR strpos(lower(o.document),q)>0 OR strpos(lower(coalesce(f.number,'')),q)>0) ORDER BY o.created_at DESC,o.source,o.source_id LIMIT 101 OFFSET off_v) z); END IF;
 IF p_action='entry' THEN
 x=(p_data->>'id')::uuid;amount_v=(p_data->>'amount')::int;direction_v=p_data->>'direction';category_v=btrim(p_data->>'category');desc_v=btrim(p_data->>'description');ref_v=btrim(coalesce(p_data->>'reference',''));method_v=p_data->>'method';d1=(p_data->>'entryDate')::date;
 IF NOT tailo.v104_branch_allowed(a,p_b,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 IF x IS NULL OR d1 IS NULL OR d1>today OR d1<'2000-01-01' OR method_v IS NULL OR (method_v<>'cash' AND ref_v='') THEN RAISE EXCEPTION 'invalid_entry' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.finance_entries m WHERE m.boutique_id=p_b AND m.id=x AND m.branch_id=bid AND m.amount=amount_v AND m.direction=direction_v AND m.category=category_v AND m.description=desc_v AND m.method=method_v AND m.reference=ref_v AND m.entry_date=d1 AND m.reversal_of IS NULL) THEN RETURN '{"ok":true}'; END IF;
 INSERT INTO tailo.finance_entries(boutique_id,id,branch_id,direction,amount,category,description,method,reference,entry_date,actor) VALUES(p_b,x,bid,direction_v,amount_v,category_v,desc_v,method_v,ref_v,d1,a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_b,a,'finance.entry','finance_entry',x);
 RETURN '{"ok":true}';
 END IF;
 IF p_action='reverse' THEN
 SELECT * INTO e FROM tailo.finance_entries WHERE boutique_id=p_b AND id=(p_data->>'entryId')::uuid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_b,e.branch_id,true) THEN RAISE EXCEPTION 'entry_access_required' USING ERRCODE='42501';END IF;
 IF e.reversal_of IS NOT NULL THEN RAISE EXCEPTION 'invalid_reversal' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.finance_entries WHERE boutique_id=p_b AND reversal_of=e.id) THEN RETURN '{"ok":true}'; END IF;
 desc_v=btrim(p_data->>'reason');IF desc_v IS NULL OR length(desc_v) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'reason_required' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.finance_entries(boutique_id,id,branch_id,direction,amount,category,description,method,reference,entry_date,reversal_of,actor) VALUES(p_b,gen_random_uuid(),e.branch_id,CASE WHEN e.direction='income' THEN 'expense' ELSE 'income' END,e.amount,e.category,desc_v,e.method,e.reference,today,e.id,a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,reason) VALUES(p_b,a,'finance.reverse','finance_entry',e.id,desc_v);
 RETURN '{"ok":true}';
 END IF;
 IF p_action='receipt' THEN
 SELECT l.*,b.name branch,bu.name boutique INTO ob FROM tailo.finance_ledger l JOIN tailo.branches b ON b.boutique_id=l.boutique_id AND b.id=l.branch_id JOIN tailo.boutiques bu ON bu.id=l.boutique_id WHERE l.boutique_id=p_b AND l.source=src AND l.entry_id=p_data->>'entryId' AND l.branch_id=ANY(branches);
 IF NOT FOUND THEN RAISE EXCEPTION 'entry_access_required' USING ERRCODE='42501';END IF;
 RETURN to_jsonb(ob)||jsonb_build_object('bill_number',(SELECT f.number FROM tailo.finance_bills f WHERE f.boutique_id=p_b AND f.source=src AND f.source_id=ob.source_id));
 END IF;
 IF p_action IN ('bill_issue','bill_read') THEN
 x=(p_data->>'sourceId')::uuid;
 SELECT * INTO ob FROM tailo.finance_obligations WHERE boutique_id=p_b AND source=src AND source_id=x AND branch_id=ANY(branches);
 IF NOT FOUND THEN RAISE EXCEPTION 'document_access_required' USING ERRCODE='42501';END IF;
 SELECT * INTO bill FROM tailo.finance_bills WHERE boutique_id=p_b AND source=src AND source_id=x;
 IF NOT FOUND THEN
 IF p_action='bill_read' THEN RAISE EXCEPTION 'bill_not_issued' USING ERRCODE='22023';END IF;
 IF NOT tailo.v104_branch_allowed(a,p_b,ob.branch_id,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
 IF ob.state NOT IN ('confirmed','active','suspended','paid','collected') THEN RAISE EXCEPTION 'bill_not_eligible' USING ERRCODE='22023';END IF;
 yr=extract(year FROM today)::int;SELECT coalesce(max(serial),0)+1 INTO serial_v FROM tailo.finance_bills WHERE boutique_id=p_b AND series_year=yr;
 number_v='INV-'||yr||'-'||lpad(serial_v::text,greatest(6,length(serial_v::text)),'0');
 snap=jsonb_build_object('boutique',(SELECT name FROM tailo.boutiques WHERE id=p_b),'branch',(SELECT name FROM tailo.branches WHERE boutique_id=p_b AND id=ob.branch_id),'party',ob.party,'document',ob.document,'lines',ob.lines,'total',ob.total,'discount',ob.discount);
 INSERT INTO tailo.finance_bills(boutique_id,branch_id,source,source_id,number,series_year,serial,snapshot,actor) VALUES(p_b,ob.branch_id,src,x,number_v,yr,serial_v,snap,a) RETURNING * INTO bill;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_b,a,'finance.bill_issue','finance_bill',bill.id);
 END IF;
 RETURN jsonb_build_object('number',bill.number,'issuedAt',bill.issued_at,'snapshot',bill.snapshot,'currentState',ob.state,'paid',ob.paid,'balance',CASE WHEN ob.state IN ('cancelled','returned','expired') THEN 0 ELSE greatest(ob.total-ob.paid,0) END);
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
REVOKE ALL ON FUNCTION tailo.v111_finance(text,uuid,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tailo.v111_finance(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('011_finance_billing_reports');
COMMIT;
