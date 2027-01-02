-- V129: confirmed order / final garment cancellation with agreed charge,
-- immutable original bill and one aggregate credit note for the final closure.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='032_stitching_credit_notes') THEN RAISE EXCEPTION 'Migration 032 required';END IF;END $$;

CREATE TABLE tailo.stitching_order_closures(
 boutique_id uuid NOT NULL,id uuid NOT NULL,order_id uuid NOT NULL,branch_id uuid NOT NULL,
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),mode text NOT NULL CHECK(mode IN ('before_start','before_delivery')),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),agreed boolean NOT NULL CHECK(agreed),
 fingerprint text NOT NULL,items_snapshot jsonb NOT NULL CHECK(jsonb_typeof(items_snapshot)='array' AND jsonb_array_length(items_snapshot)>0),
 gross integer NOT NULL CHECK(gross>=0),discount integer NOT NULL CHECK(discount BETWEEN 0 AND gross),
 previous_charges integer NOT NULL CHECK(previous_charges>=0),
 retained_charge integer NOT NULL CHECK(retained_charge>=0 AND retained_charge<=gross-discount),
 old_total integer NOT NULL CHECK(old_total=gross-discount+previous_charges),
 new_total integer NOT NULL CHECK(new_total=previous_charges+retained_charge),
 paid bigint NOT NULL CHECK(paid>=0),billed boolean NOT NULL,at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,order_id),
 FOREIGN KEY(boutique_id,order_id) REFERENCES tailo.stitching_orders(boutique_id,id),
 FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id)
);
ALTER TABLE tailo.stitching_order_closures ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE tailo.stitching_order_closures FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
ALTER TABLE tailo.stitching_credit_notes ALTER COLUMN cancellation_id DROP NOT NULL;
ALTER TABLE tailo.stitching_credit_notes ADD COLUMN closure_id uuid;
ALTER TABLE tailo.stitching_credit_notes ADD FOREIGN KEY(boutique_id,closure_id) REFERENCES tailo.stitching_order_closures(boutique_id,id);
ALTER TABLE tailo.stitching_credit_notes ADD UNIQUE(boutique_id,closure_id);
ALTER TABLE tailo.stitching_credit_notes ADD CHECK((cancellation_id IS NULL) <> (closure_id IS NULL));

CREATE FUNCTION tailo.v133_has_closure(b uuid,o uuid) RETURNS boolean LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT EXISTS(SELECT 1 FROM tailo.stitching_order_closures WHERE boutique_id=b AND order_id=o)
$$;
CREATE FUNCTION tailo.v133_closure_quote(b uuid,o uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT q.doc||jsonb_build_object('eligible',ord.confirmed AND NOT ord.cancelled AND br.is_active
  AND coalesce((q.doc->>'billReconciled')::boolean,false) AND q.doc->>'mode'<>'disabled'
  AND lines.n>0 AND lines.all_allowed
  AND ord.discount<=lines.gross AND ord.total=lines.gross-ord.discount+(q.doc->>'retainedCharges')::bigint,
  'version',encode(sha256(convert_to(jsonb_build_object('quote',q.doc,'order',tailo.v121_draft_version(b,o))::text,'UTF8')),'hex'),
  'remainingGross',lines.gross,'remainingDiscount',ord.discount,'remainingValue',lines.gross-ord.discount,'count',lines.n,
  'protectedGarments',NOT lines.all_allowed)
 FROM tailo.stitching_orders ord JOIN tailo.branches br ON br.boutique_id=ord.boutique_id AND br.id=ord.branch_id
 CROSS JOIN LATERAL (SELECT tailo.v128_cancel_quote(b,o) doc) q
 CROSS JOIN LATERAL (SELECT count(*) n,coalesce(sum(i.price),0) gross,
 coalesce(bool_and(NOT i.delivered AND (i.stage=0 OR q.doc->>'mode'='before_delivery')),false) all_allowed
 FROM tailo.stitching_items i WHERE i.boutique_id=b AND i.order_id=o) lines
 WHERE ord.boutique_id=b AND ord.id=o
$$;

-- Preserve existing note format and sequence; exactly one closure credit for
-- the remaining net garment value less the newly agreed charge.
CREATE FUNCTION tailo.v133_issue_closure_credit(b uuid,cid uuid) RETURNS jsonb
 LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE c tailo.stitching_order_closures%ROWTYPE; f tailo.finance_bills%ROWTYPE;
 ord tailo.stitching_orders%ROWTYPE; n tailo.stitching_credit_notes%ROWTYPE; yr int; seq bigint;delta int;snap jsonb;
BEGIN
 SELECT * INTO STRICT c FROM tailo.stitching_order_closures WHERE boutique_id=b AND id=cid;
 SELECT * INTO STRICT ord FROM tailo.stitching_orders WHERE boutique_id=b AND id=c.order_id;
 SELECT * INTO STRICT f FROM tailo.finance_bills WHERE boutique_id=b AND source='stitching' AND source_id=c.order_id;
 IF f.branch_id<>c.branch_id OR (f.snapshot->>'total')::bigint-tailo.v132_credit_total(b,c.order_id) IS DISTINCT FROM c.old_total::bigint
 OR c.paid>(f.snapshot->>'total')::bigint OR ord.total<>c.new_total OR NOT ord.cancelled THEN RAISE EXCEPTION 'bill_credit_mismatch' USING ERRCODE='22023';END IF;
 delta=c.old_total-c.new_total;yr=extract(year FROM tailo.v112_today())::int;
 SELECT coalesce(max(serial),0)+1 INTO seq FROM tailo.stitching_credit_notes WHERE boutique_id=b AND series_year=yr;
 snap=jsonb_build_object('boutique',f.snapshot->>'boutique','branch',f.snapshot->>'branch','billing',f.snapshot->'billing','party',f.snapshot->>'party',
 'document',f.snapshot->>'document','billNumber',f.number,'billIssuedAt',f.issued_at,'garment',CASE WHEN jsonb_array_length(c.items_snapshot)=1 THEN 'Final garment' ELSE 'Complete order' END,'wearer',jsonb_array_length(c.items_snapshot)||' garment(s)',
 'originalPrice',c.gross,'discountShare',c.discount,'retainedCharge',c.retained_charge,'credit',delta,'previousTotal',c.old_total,'revisedTotal',c.new_total,
 'kind','order_closure','reason',c.reason,'previousCharges',c.previous_charges,
 'garments',(SELECT jsonb_agg(jsonb_build_object('service',i->>'service_name','wearer',i->>'family_name','price',(i->>'price')::int)) FROM jsonb_array_elements(c.items_snapshot) i));
 INSERT INTO tailo.stitching_credit_notes(boutique_id,branch_id,order_id,bill_id,closure_id,number,series_year,serial,amount,snapshot,actor)
 VALUES(b,c.branch_id,c.order_id,f.id,c.id,'CN-ST-'||yr||'-'||lpad(seq::text,greatest(6,length(seq::text)),'0'),yr,seq,delta,snap,c.actor) RETURNING * INTO n;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details)
 VALUES(b,c.actor,'finance.stitching_credit_note','stitching_credit_note',n.id,jsonb_build_object('closureId',c.id,'billId',f.id,'creditAmount',delta));
 RETURN jsonb_build_object('id',n.id,'number',n.number,'amount',n.amount);
END $$;
-- Keep old V128 credit document shape byte-for-byte for existing garment notes.
CREATE OR REPLACE FUNCTION tailo.v132_credit_documents(b uuid,o uuid) RETURNS jsonb
 LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',n.id,'number',n.number,'amount',n.amount,'issuedAt',n.issued_at,'snapshot',n.snapshot,'cancellationId',n.cancellation_id)||
 CASE WHEN n.closure_id IS NOT NULL THEN jsonb_build_object('closureId',n.closure_id) ELSE '{}'::jsonb END ORDER BY n.issued_at,n.id),'[]')
 FROM tailo.stitching_credit_notes n WHERE n.boutique_id=b AND n.order_id=o
$$;

CREATE FUNCTION tailo.v133_close_order(p_token text,b uuid,d jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;oid uuid;cid uuid;why text;fp text;fee int;old_fees int;new_total int;paid bigint;quote jsonb;note jsonb;ord tailo.stitching_orders%ROWTYPE;prior tailo.stitching_order_closures%ROWTYPE;
BEGIN
 a=tailo.v103_require(p_token,b);PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE;a=tailo.v103_require(p_token,b);
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=b AND user_id=a AND status='active' AND membership_type='owner') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(d) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 oid=(d->>'orderId')::uuid;cid=(d->>'closureId')::uuid;why=btrim(coalesce(d->>'reason',''));
 SELECT * INTO ord FROM tailo.stitching_orders WHERE boutique_id=b AND id=oid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,b,ord.branch_id,true) THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501';END IF;
 IF cid IS NULL OR length(why) NOT BETWEEN 1 AND 500 OR d->'customerAgreed' IS DISTINCT FROM 'true'::jsonb OR jsonb_typeof(d->'retainedCharge') IS DISTINCT FROM 'number' OR (d->>'retainedCharge') !~ '^[0-9]{1,10}$' THEN RAISE EXCEPTION 'invalid_item_cancellation' USING ERRCODE='22023';END IF;
 fee=(d->>'retainedCharge')::int;fp=encode(sha256(convert_to(d::text,'UTF8')),'hex');
 SELECT * INTO prior FROM tailo.stitching_order_closures WHERE boutique_id=b AND id=cid;
 IF FOUND THEN
  IF prior.actor<>a OR prior.order_id<>oid OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'cancellation_conflict' USING ERRCODE='22023';END IF;
  RETURN jsonb_build_object('ok',true,'replayed',true,'newTotal',prior.new_total,'creditNote',(SELECT jsonb_build_object('id',n.id,'number',n.number,'amount',n.amount) FROM tailo.stitching_credit_notes n WHERE n.boutique_id=b AND n.closure_id=cid));
 END IF;
 quote=tailo.v133_closure_quote(b,oid);
 IF quote->>'version' IS DISTINCT FROM d->>'version' THEN RAISE EXCEPTION 'cancellation_changed' USING ERRCODE='22023';END IF;
 IF coalesce((quote->>'eligible')::boolean,false) IS NOT TRUE THEN RAISE EXCEPTION 'order_closure_not_allowed' USING ERRCODE='22023';END IF;
 IF fee NOT BETWEEN 0 AND (quote->>'remainingValue')::bigint THEN RAISE EXCEPTION 'invalid_cancellation_charge' USING ERRCODE='22023';END IF;
 old_fees=(quote->>'retainedCharges')::int;new_total=old_fees+fee;
 SELECT coalesce(sum(amount),0) INTO paid FROM tailo.stitching_payments WHERE boutique_id=b AND order_id=oid;
 IF NOT (quote->>'billed')::boolean AND paid>new_total THEN RAISE EXCEPTION 'cancellation_refund_required' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.stitching_order_closures(boutique_id,id,order_id,branch_id,actor,mode,reason,agreed,fingerprint,items_snapshot,gross,discount,previous_charges,retained_charge,old_total,new_total,paid,billed)
 SELECT b,cid,oid,ord.branch_id,a,quote->>'mode',why,true,fp,jsonb_agg(to_jsonb(i) ORDER BY i.id),sum(i.price)::int,ord.discount,old_fees,fee,ord.total,new_total,paid,(quote->>'billed')::boolean
 FROM tailo.stitching_items i WHERE i.boutique_id=b AND i.order_id=oid;
 -- Remaining lines stay attached for measurements, design and physical material
 -- history. The cancelled flag releases capacity and prevents any new work.
 UPDATE tailo.stitching_orders SET cancelled=true,hold_until=NULL,total=new_total,discount=0 WHERE boutique_id=b AND id=oid;
 IF (quote->>'billed')::boolean THEN note=tailo.v133_issue_closure_credit(b,cid);END IF;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(b,oid,'cancelled',jsonb_build_object('closureId',cid,'reason',why,'oldTotal',ord.total,'newTotal',new_total,'previousCharges',old_fees,'retainedCharge',fee,'creditNote',note,'refundPending',greatest(paid-new_total,0),'customerAgreed',true),a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(b,a,'stitching.order_closed','stitching_order',oid,jsonb_build_object('closureId',cid,'retainedCharge',fee,'newTotal',new_total));
 -- Existing order-update trigger sends a cancellation notice, not a refund.
 RETURN jsonb_build_object('ok',true,'newTotal',new_total,'creditNote',note,'refundPending',greatest(paid-new_total,0));
END $$;

-- A financially closed order accepts only actual settlement toward zero
-- balance; not reopening, arbitrary payments, or starting work again.
CREATE FUNCTION tailo.v133_closure_payment(p_token text,b uuid,d jsonb) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;oid uuid;pid uuid;ord tailo.stitching_orders%ROWTYPE;old tailo.stitching_payments%ROWTYPE;paid bigint;diff bigint;amt int;ref text;method_v text;
BEGIN
 a=tailo.v103_require(p_token,b);PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE;a=tailo.v103_require(p_token,b);
 oid=(d->>'orderId')::uuid;
 SELECT * INTO ord FROM tailo.stitching_orders WHERE boutique_id=b AND id=oid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,b,ord.branch_id,true) THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=b AND user_id=a AND status='active' AND membership_type='owner') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF NOT tailo.v133_has_closure(b,oid) THEN RETURN NULL;END IF;
 IF NOT ord.cancelled THEN RAISE EXCEPTION 'order_closure_not_allowed' USING ERRCODE='22023';END IF;
 pid=(d->>'paymentId')::uuid;amt=(d->>'amount')::int;ref=coalesce(d->>'reference','');method_v=d->>'method';
 SELECT * INTO old FROM tailo.stitching_payments WHERE boutique_id=b AND id=pid;
 IF FOUND THEN
  IF old.order_id=oid AND old.amount=amt AND old.method=method_v AND old.reference=ref THEN RETURN '{"ok":true,"replayed":true}';END IF;
  RAISE EXCEPTION 'closure_payment_changed' USING ERRCODE='22023';
 END IF;
 SELECT coalesce(sum(amount),0) INTO paid FROM tailo.stitching_payments WHERE boutique_id=b AND order_id=oid;
 diff=ord.total-paid;
 IF diff=0 THEN RAISE EXCEPTION 'closure_payment_changed' USING ERRCODE='22023';END IF;
 IF pid IS NULL OR amt IS NULL OR amt=0 OR (diff>0 AND (amt<0 OR amt>diff OR d->'receiptConfirmed' IS DISTINCT FROM 'true'::jsonb)) OR
 (diff<0 AND (amt>0 OR amt<diff OR d->'refundConfirmed' IS DISTINCT FROM 'true'::jsonb))
 OR method_v IS NULL OR method_v NOT IN ('cash','upi') OR length(ref)>200 OR length(btrim(ref)) NOT BETWEEN 1 AND 200 THEN
 RAISE EXCEPTION 'closure_payment_invalid' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.stitching_payments(boutique_id,id,order_id,amount,method,reference,actor) VALUES(b,pid,oid,amt,method_v,ref,a);
 INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(b,oid,CASE WHEN amt>0 THEN 'payment' ELSE 'refund' END,jsonb_build_object('amount',amt,'closureSettlement',true,'balanceDue',greatest(diff-amt,0),'refundPending',greatest(amt-diff,0)),a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(b,a,'finance.stitching_closure_settlement','stitching_order',oid,jsonb_build_object('paymentId',pid,'amount',amt));
 RETURN jsonb_build_object('ok',true,'balanceDue',greatest(diff-amt,0),'refundPending',greatest(amt-diff,0));
END $$;

ALTER FUNCTION tailo.v105_orders(text,uuid,text,jsonb) RENAME TO v105_orders_pre133;
REVOKE ALL ON FUNCTION tailo.v105_orders_pre133(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v105_orders(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;oid uuid;a uuid;bid uuid;own boolean;c jsonb;
BEGIN
 IF p_action='close_cancel' THEN RETURN tailo.v133_close_order(p_token,p_boutique,p_data);END IF;
 IF p_action='payment' THEN r=tailo.v133_closure_payment(p_token,p_boutique,p_data);IF r IS NOT NULL THEN RETURN r;END IF;END IF;
 IF p_action='reopen' THEN
  a=tailo.v103_require(p_token,p_boutique);PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;a=tailo.v103_require(p_token,p_boutique);
  oid=(p_data->>'orderId')::uuid;SELECT branch_id INTO bid FROM tailo.stitching_orders WHERE boutique_id=p_boutique AND id=oid;
  IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501';END IF;
  IF tailo.v133_has_closure(p_boutique,oid) THEN RAISE EXCEPTION 'closure_reopen_not_allowed' USING ERRCODE='22023';END IF;
 END IF;
 r=tailo.v105_orders_pre133(p_token,p_boutique,p_action,p_data);
 IF p_action='detail' THEN
  oid=(p_data->>'orderId')::uuid;a=tailo.v103_require(p_token,p_boutique);
  SELECT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a AND status='active' AND membership_type='owner') INTO own;
  SELECT jsonb_build_object('id',c.id,'reason',c.reason,'count',jsonb_array_length(c.items_snapshot),'billed',c.billed,'at',c.at,'oldTotal',c.old_total,'newTotal',c.new_total,'previousCharges',c.previous_charges,'retainedCharge',c.retained_charge,'discount',c.discount,
   'creditNumber',CASE WHEN own THEN (SELECT n.number FROM tailo.stitching_credit_notes n WHERE n.boutique_id=c.boutique_id AND n.closure_id=c.id) END)
   INTO c FROM tailo.stitching_order_closures c WHERE c.boutique_id=p_boutique AND c.order_id=oid;
  r=r||jsonb_build_object('closure',c,'closureQuote',CASE WHEN own AND c IS NULL THEN tailo.v133_closure_quote(p_boutique,oid) ELSE NULL END);
 ELSIF p_action='list' THEN
  r=(SELECT coalesce(jsonb_agg(x.value||jsonb_build_object('financialClosure',tailo.v133_has_closure(p_boutique,(x.value->>'id')::uuid)) ORDER BY x.n),'[]') FROM jsonb_array_elements(r) WITH ORDINALITY x(value,n));
 END IF;
 RETURN r;
END $$;

CREATE OR REPLACE VIEW tailo.finance_obligations AS
 SELECT o.boutique_id,o.branch_id,'stitching'::text source,o.id source_id,o.number document,o.customer_name party,o.total::bigint total,o.discount::bigint discount,
 coalesce((SELECT sum(p.amount) FROM tailo.stitching_payments p WHERE p.boutique_id=o.boutique_id AND p.order_id=o.id),0)::bigint paid,
 CASE WHEN o.cancelled THEN 'cancelled' WHEN o.confirmed THEN 'confirmed' ELSE 'pending' END state,o.created_at,
 (CASE WHEN cl.id IS NOT NULL THEN CASE WHEN cl.retained_charge>0 THEN jsonb_build_array(jsonb_build_object('label','Final cancellation charge','qty',1,'amount',cl.retained_charge)) ELSE '[]'::jsonb END ELSE (SELECT coalesce(jsonb_agg(jsonb_build_object('label',i.service_name,'qty',1,'amount',i.price) ORDER BY i.id),'[]') FROM tailo.stitching_items i WHERE i.boutique_id=o.boutique_id AND i.order_id=o.id) END) || (SELECT coalesce(jsonb_agg(jsonb_build_object('label','Cancellation charge — '||(c.item_snapshot->>'service_name'),'qty',1,'amount',c.retained_charge) ORDER BY c.at,c.id),'[]') FROM tailo.stitching_item_cancellations c WHERE c.boutique_id=o.boutique_id AND c.order_id=o.id AND c.retained_charge>0) lines
 FROM tailo.stitching_orders o LEFT JOIN tailo.stitching_order_closures cl ON cl.boutique_id=o.boutique_id AND cl.order_id=o.id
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
-- Keep status cancelled, but do not hide legitimate charge balances or
-- prevent billing a positive agreed charge on a previously unbilled closure.
DO $$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v111_finance_pre112(text,uuid,text,jsonb)'::regprocedure) INTO original;
 changed=replace(original,$a$state IN ('confirmed','active','suspended') AND$a$,$b$(state IN ('confirmed','active','suspended') OR (source='stitching' AND state='cancelled' AND tailo.v133_has_closure(boutique_id,source_id))) AND$b$);
 IF changed=original THEN RAISE EXCEPTION 'Finance closure summary definition mismatch';END IF;original=changed;
 changed=replace(original,$a$(o.total>o.paid AND o.state IN ('confirmed','active','suspended','pending','reserved'))$a$,$b$(o.total>o.paid AND (o.state IN ('confirmed','active','suspended','pending','reserved') OR (o.source='stitching' AND o.state='cancelled' AND tailo.v133_has_closure(o.boutique_id,o.source_id))))$b$);
 IF changed=original THEN RAISE EXCEPTION 'Finance closure outstanding definition mismatch';END IF;original=changed;
 changed=replace(original,$a$IF ob.state NOT IN ('confirmed','active','suspended','paid','collected') THEN$a$,$b$IF ob.state NOT IN ('confirmed','active','suspended','paid','collected') AND NOT (src='stitching' AND ob.state='cancelled' AND ob.total>0 AND tailo.v133_has_closure(p_b,x)) THEN$b$);
 IF changed=original THEN RAISE EXCEPTION 'Finance closure bill eligibility definition mismatch';END IF;original=changed;
 changed=replace(original,$a$CASE WHEN ob.state IN ('cancelled','returned','expired') THEN 0 ELSE greatest(ob.total-ob.paid,0) END$a$,$b$CASE WHEN ob.state IN ('cancelled','returned','expired') AND NOT (src='stitching' AND tailo.v133_has_closure(p_b,x)) THEN 0 ELSE greatest(ob.total-ob.paid,0) END$b$);
 IF changed=original THEN RAISE EXCEPTION 'Finance closure bill balance definition mismatch';END IF;
 EXECUTE changed;
END $$;
ALTER FUNCTION tailo.v111_finance(text,uuid,text,jsonb) RENAME TO v111_finance_pre133;
REVOKE ALL ON FUNCTION tailo.v111_finance_pre133(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v111_finance(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;
BEGIN
 r=tailo.v111_finance_pre133(p_token,p_boutique,p_action,p_data);
 IF p_action='obligations' THEN
  r=(SELECT coalesce(jsonb_agg(x.value||jsonb_build_object('financialClosure',x.value->>'source'='stitching' AND tailo.v133_has_closure(p_boutique,(x.value->>'source_id')::uuid)) ORDER BY x.n),'[]') FROM jsonb_array_elements(r) WITH ORDINALITY x(value,n));
 END IF;
 RETURN r;
END $$;
-- The storefront already displays order cancellation and prior archived items.
-- Add a scoped boolean for correct balances on legacy versus financial closure.
DO $$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v113_customer(text,text,text,jsonb)'::regprocedure) INTO original;
 changed=replace(original,$a$o.cancelled,o.hold_until,o.created_at$a$,$b$o.cancelled,tailo.v133_has_closure(b,o.id) financial_closure,o.hold_until,o.created_at$b$);
 IF changed=original THEN RAISE EXCEPTION 'Customer closure definition mismatch';END IF;EXECUTE changed;
END $$;
REVOKE ALL ON FUNCTION tailo.v133_has_closure(uuid,uuid),tailo.v133_closure_quote(uuid,uuid),tailo.v133_issue_closure_credit(uuid,uuid),tailo.v133_close_order(text,uuid,jsonb),tailo.v133_closure_payment(text,uuid,jsonb),tailo.v132_credit_documents(uuid,uuid),tailo.v105_orders(text,uuid,text,jsonb),tailo.v111_finance(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v105_orders(text,uuid,text,jsonb),tailo.v111_finance(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('033_stitching_order_closure');
COMMIT;
