-- V128: post-bill individual garment cancellation; immutable commercial credit
-- notes, separate actual payment/refund ledger, explicit refund pending.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='031_roll_batch_tracking') THEN RAISE EXCEPTION 'Migration 031 required';END IF;END $$;

CREATE TABLE tailo.stitching_credit_notes(
 boutique_id uuid NOT NULL,id uuid NOT NULL DEFAULT gen_random_uuid(),branch_id uuid NOT NULL,order_id uuid NOT NULL,
 bill_id uuid NOT NULL,cancellation_id uuid NOT NULL,number text NOT NULL,series_year int NOT NULL,serial bigint NOT NULL CHECK(serial>0),
 amount integer NOT NULL CHECK(amount>=0),snapshot jsonb NOT NULL CHECK(jsonb_typeof(snapshot)='object'),
 issued_at timestamptz NOT NULL DEFAULT clock_timestamp(),actor uuid NOT NULL REFERENCES tailo.platform_users(id),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,cancellation_id),UNIQUE(boutique_id,number),UNIQUE(boutique_id,series_year,serial),
 FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id),
 FOREIGN KEY(boutique_id,order_id) REFERENCES tailo.stitching_orders(boutique_id,id),
 FOREIGN KEY(boutique_id,bill_id) REFERENCES tailo.finance_bills(boutique_id,id),
 FOREIGN KEY(boutique_id,cancellation_id) REFERENCES tailo.stitching_item_cancellations(boutique_id,id)
);
CREATE INDEX stitch_credit_note_order ON tailo.stitching_credit_notes(boutique_id,order_id,issued_at,id);
CREATE INDEX stitch_credit_note_period ON tailo.stitching_credit_notes(boutique_id,branch_id,issued_at,id);
ALTER TABLE tailo.stitching_credit_notes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE tailo.stitching_credit_notes FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
-- Existing archives retain their previous paid value. Post-bill cancellation may
-- leave actual payments above the revised obligation, until a real refund is paid.
-- The operation below bounds the paid snapshot by the original bill.
DO $$ DECLARE c text;n int;BEGIN
 SELECT count(*),min(conname) INTO n,c FROM pg_constraint
 WHERE conrelid='tailo.stitching_item_cancellations'::regclass AND contype='c'
 AND pg_get_constraintdef(oid) LIKE '%paid%' AND pg_get_constraintdef(oid) LIKE '%new_total%';
 IF n<>1 THEN RAISE EXCEPTION 'Cancellation paid constraint mismatch';END IF;
 EXECUTE format('ALTER TABLE tailo.stitching_item_cancellations DROP CONSTRAINT %I',c);
END $$;
ALTER TABLE tailo.stitching_item_cancellations ADD CONSTRAINT stitching_item_cancellations_paid_check CHECK(paid>=0);

CREATE FUNCTION tailo.v132_credit_total(b uuid,o uuid) RETURNS bigint
 LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce(sum(amount),0) FROM tailo.stitching_credit_notes WHERE boutique_id=b AND order_id=o
$$;
CREATE FUNCTION tailo.v132_credit_documents(b uuid,o uuid) RETURNS jsonb
 LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',n.id,'number',n.number,'amount',n.amount,'issuedAt',n.issued_at,'snapshot',n.snapshot,'cancellationId',n.cancellation_id) ORDER BY n.issued_at,n.id),'[]')
 FROM tailo.stitching_credit_notes n WHERE n.boutique_id=b AND n.order_id=o
$$;
-- Only called inside the authenticated, boutique-locked cancellation transaction.
-- Credit note is issued from the archived cancellation and existing bill, never a
-- second guessed invoice or a cash ledger event.
CREATE FUNCTION tailo.v132_issue_credit(b uuid,cid uuid) RETURNS jsonb
 LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE c tailo.stitching_item_cancellations%ROWTYPE;f tailo.finance_bills%ROWTYPE;ord tailo.stitching_orders%ROWTYPE;
 yr int;seq bigint;number_v text;snap jsonb;n tailo.stitching_credit_notes%ROWTYPE;delta int;
BEGIN
 SELECT * INTO STRICT c FROM tailo.stitching_item_cancellations WHERE boutique_id=b AND id=cid;
 SELECT * INTO STRICT ord FROM tailo.stitching_orders WHERE boutique_id=b AND id=c.order_id;
 SELECT * INTO f FROM tailo.finance_bills WHERE boutique_id=b AND source='stitching' AND source_id=c.order_id;
 IF NOT FOUND THEN RETURN NULL;END IF;
 IF f.branch_id<>ord.branch_id OR (f.snapshot->>'total')::bigint-tailo.v132_credit_total(b,c.order_id) IS DISTINCT FROM c.old_total::bigint
 OR c.paid>(f.snapshot->>'total')::bigint OR ord.total<>c.new_total THEN RAISE EXCEPTION 'bill_credit_mismatch' USING ERRCODE='22023';END IF;
 delta=c.old_total-c.new_total;
 yr=extract(year FROM tailo.v112_today())::int;
 SELECT coalesce(max(serial),0)+1 INTO seq FROM tailo.stitching_credit_notes WHERE boutique_id=b AND series_year=yr;
 number_v='CN-ST-'||yr||'-'||lpad(seq::text,greatest(6,length(seq::text)),'0');
 snap=jsonb_build_object('boutique',f.snapshot->>'boutique','branch',f.snapshot->>'branch','billing',f.snapshot->'billing',
 'party',f.snapshot->>'party','document',f.snapshot->>'document','billNumber',f.number,'billIssuedAt',f.issued_at,
 'garment',c.item_snapshot->>'service_name','wearer',c.item_snapshot->>'family_name','originalPrice',(c.item_snapshot->>'price')::int,
 'discountShare',c.discount_share,'retainedCharge',c.retained_charge,'credit',delta,'previousTotal',c.old_total,'revisedTotal',c.new_total);
 INSERT INTO tailo.stitching_credit_notes(boutique_id,branch_id,order_id,bill_id,cancellation_id,number,series_year,serial,amount,snapshot,actor)
 VALUES(b,ord.branch_id,ord.id,f.id,c.id,number_v,yr,seq,delta,snap,c.actor) RETURNING * INTO n;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details)
 VALUES(b,c.actor,'finance.stitching_credit_note','stitching_credit_note',n.id,jsonb_build_object('cancellationId',c.id,'billId',f.id,'creditAmount',delta));
 RETURN jsonb_build_object('id',n.id,'number',n.number,'amount',n.amount);
END $$;

CREATE OR REPLACE FUNCTION tailo.v128_cancel_quote(b uuid,o uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT jsonb_build_object('mode',tailo.v128_cancel_mode(b,ord.branch_id),
 'version',encode(sha256(convert_to(jsonb_build_object('orderVersion',tailo.v121_draft_version(b,o),'paid',p.paid,'billed',p.billed,'mode',tailo.v128_cancel_mode(b,ord.branch_id),'fees',agg.fees,'cancelledCount',agg.cnt)::text,'UTF8')),'hex'),
 'billed',p.billed,'billNumber',p.bill_number,'creditNotes',p.credit_total,'refundPending',greatest(p.paid-ord.total,0),'billReconciled',NOT p.billed OR p.bill_total-p.credit_total=ord.total,'eligible',ord.confirmed AND NOT ord.cancelled AND (NOT p.billed OR p.bill_total-p.credit_total=ord.total) AND agg.num>1 AND br.is_active AND tailo.v128_cancel_mode(b,ord.branch_id)<>'disabled' AND ord.total=agg.gross-ord.discount+agg.fees AND ord.discount<=agg.gross,
 'retainedCharges',agg.fees,
 'items',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',i.id,'allowed',NOT i.delivered AND (i.stage=0 OR tailo.v128_cancel_mode(b,ord.branch_id)='before_delivery'),'discountShare',CASE WHEN agg.gross=0 THEN 0 ELSE round(ord.discount::numeric*i.price/agg.gross)::int END,'netValue',i.price-CASE WHEN agg.gross=0 THEN 0 ELSE round(ord.discount::numeric*i.price/agg.gross)::int END) ORDER BY i.id),'[]') FROM tailo.stitching_items i WHERE i.boutique_id=b AND i.order_id=o))
 FROM tailo.stitching_orders ord JOIN tailo.branches br ON br.boutique_id=ord.boutique_id AND br.id=ord.branch_id
 CROSS JOIN LATERAL(SELECT coalesce((SELECT sum(amount) FROM tailo.stitching_payments WHERE boutique_id=b AND order_id=o),0) paid,EXISTS(SELECT 1 FROM tailo.finance_bills WHERE boutique_id=b AND source='stitching' AND source_id=o) billed,(SELECT number FROM tailo.finance_bills WHERE boutique_id=b AND source='stitching' AND source_id=o) bill_number,(SELECT (snapshot->>'total')::bigint FROM tailo.finance_bills WHERE boutique_id=b AND source='stitching' AND source_id=o) bill_total,tailo.v132_credit_total(b,o) credit_total)p
 CROSS JOIN LATERAL(SELECT count(*) num,coalesce(sum(price),0) gross,(SELECT coalesce(sum(retained_charge),0) FROM tailo.stitching_item_cancellations WHERE boutique_id=b AND order_id=o) fees,(SELECT count(*) FROM tailo.stitching_item_cancellations WHERE boutique_id=b AND order_id=o) cnt FROM tailo.stitching_items WHERE boutique_id=b AND order_id=o)agg
 WHERE ord.boutique_id=b AND ord.id=o
$$;
CREATE OR REPLACE FUNCTION tailo.v128_cancel_item(p_token text,b uuid,d jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;oid uuid;iid uuid;cid uuid;why text;fp text;fee int;share int;net_value int;new_total int;paid int;quote jsonb;line_quote jsonb;note jsonb;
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
  RETURN jsonb_build_object('ok',true,'replayed',true,'newTotal',previous.new_total,'creditNote',(SELECT jsonb_build_object('id',n.id,'number',n.number,'amount',n.amount) FROM tailo.stitching_credit_notes n WHERE n.boutique_id=b AND n.cancellation_id=cid));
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
 IF paid>new_total AND NOT (quote->>'billed')::boolean THEN RAISE EXCEPTION 'cancellation_refund_required' USING ERRCODE='22023';END IF;
 -- Active line removal releases capacity and excludes this garment from every existing active workflow/report.
 -- The identical item snapshot is permanently retained first, along with its financial reconciliation.
 INSERT INTO tailo.stitching_item_cancellations(boutique_id,order_id,id,item_id,actor,mode,reason,agreed,fingerprint,item_snapshot,discount_share,retained_charge,old_total,new_total,old_discount,new_discount,paid)
 VALUES(b,oid,cid,iid,a,quote->>'mode',why,true,fp,to_jsonb(item),share,fee,ord.total,new_total,ord.discount,ord.discount-share,paid);
 DELETE FROM tailo.stitching_items WHERE boutique_id=b AND order_id=oid AND id=iid;
 UPDATE tailo.stitching_orders SET total=new_total,discount=ord.discount-share WHERE boutique_id=b AND id=oid;
 IF (quote->>'billed')::boolean THEN note=tailo.v132_issue_credit(b,cid);END IF;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,item_id,action,details,actor)
 VALUES(b,oid,iid,'item_cancelled',jsonb_build_object('reason',why,'service',item.service_name,'stage',item.stage,'oldTotal',ord.total,'newTotal',new_total,'discountShare',share,'retainedCharge',fee,'customerAgreed',true,'creditNote',note,'refundPending',greatest(paid-new_total,0)),a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(b,a,'stitching.item_cancelled','stitching_order',oid);
 PERFORM tailo.v119_customer_notice(b,ord.customer_id,'stitch_item_cancelled','stitching',oid);
 RETURN jsonb_build_object('ok',true,'newTotal',new_total,'creditNote',note,'refundPending',greatest(paid-new_total,0));
END $$;

-- When overpaid after a credit note, permit only actual partial or full
-- settlement of the outstanding overpayment; ordinary pre-bill payment and
-- refund behavior is unchanged. No extra finance entry or automatic transfer.
CREATE FUNCTION tailo.v132_pending_refund(p_token text,b uuid,d jsonb) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;oid uuid;pid uuid;ord tailo.stitching_orders%ROWTYPE;old tailo.stitching_payments%ROWTYPE;
 paid bigint;amt int;ref text;method_v text;
BEGIN
 a=tailo.v103_require(p_token,b);PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE;a=tailo.v103_require(p_token,b);
 oid=(d->>'orderId')::uuid;
 SELECT * INTO ord FROM tailo.stitching_orders WHERE boutique_id=b AND id=oid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,b,ord.branch_id,true) THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501';END IF;
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=b AND user_id=a AND status='active' AND membership_type='owner') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF ord.cancelled THEN RETURN NULL;END IF;
 SELECT coalesce(sum(amount),0) INTO paid FROM tailo.stitching_payments WHERE boutique_id=b AND order_id=oid;
 -- A replay of a prior actual settlement, after the pending balance was reduced
 -- or cleared, remains idempotent even if the order subsequently changed.
 pid=(d->>'paymentId')::uuid;amt=(d->>'amount')::int;ref=coalesce(d->>'reference','');method_v=d->>'method';
 SELECT * INTO old FROM tailo.stitching_payments WHERE boutique_id=b AND id=pid;
 IF FOUND AND old.order_id=oid AND old.amount=amt AND old.method=method_v AND old.reference=ref THEN RETURN '{"ok":true,"replayed":true}';END IF;
 IF paid<=ord.total OR NOT EXISTS(SELECT 1 FROM tailo.stitching_credit_notes WHERE boutique_id=b AND order_id=oid) THEN
  -- A stale refund-confirmation form cannot silently become an ordinary refund
  -- after another session has already settled the same pending credit.
  IF d?'refundConfirmed' THEN RAISE EXCEPTION 'credit_refund_changed' USING ERRCODE='22023';END IF;
  RETURN NULL;
 END IF;
 IF pid IS NULL OR amt IS NULL OR amt>=0 OR -(amt::bigint)>paid-ord.total OR method_v IS NULL OR method_v NOT IN ('cash','upi')
 OR length(btrim(ref)) NOT BETWEEN 1 AND 200 OR length(ref)>200 OR d->'refundConfirmed' IS DISTINCT FROM 'true'::jsonb THEN
  RAISE EXCEPTION 'credit_refund_pending' USING ERRCODE='22023';
 END IF;
 INSERT INTO tailo.stitching_payments(boutique_id,id,order_id,amount,method,reference,actor)
 VALUES(b,pid,oid,amt,method_v,ref,a);
 INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(b,oid,'refund',jsonb_build_object('amount',amt,'creditSettlement',true,'refundPending',paid+amt-ord.total),a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details)
 VALUES(b,a,'finance.stitching_credit_refund','stitching_order',oid,jsonb_build_object('paymentId',pid,'amount',-amt,'refundPending',paid+amt-ord.total));
 RETURN jsonb_build_object('ok',true,'refundPending',paid+amt-ord.total);
END $$;

ALTER FUNCTION tailo.v105_orders(text,uuid,text,jsonb) RENAME TO v105_orders_pre132;
REVOKE ALL ON FUNCTION tailo.v105_orders_pre132(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v105_orders(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;oid uuid;
BEGIN
 IF p_action='payment' THEN
  r=tailo.v132_pending_refund(p_token,p_boutique,p_data);
  IF r IS NOT NULL THEN RETURN r;END IF;
 END IF;
 r=tailo.v105_orders_pre132(p_token,p_boutique,p_action,p_data);
 IF p_action='detail' AND r->'itemCancellation' IS NOT NULL AND r->'itemCancellation'<>'null'::jsonb THEN
  oid=(p_data->>'orderId')::uuid;
  r=r||jsonb_build_object('creditNotes',tailo.v132_credit_documents(p_boutique,oid),'refundPending',greatest((r->>'paid')::bigint-(r->'order'->>'total')::bigint,0));
 END IF;
 RETURN r;
END $$;

-- Scoped billing activity, separate from money received. Each original bill and
-- credit note is counted once by its own issue date, not the order date.
CREATE FUNCTION tailo.v132_billing_summary(b uuid,branches uuid[],d1 date,d2 date,method_v text) RETURNS jsonb
 LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 WITH bills AS (SELECT f.* FROM tailo.finance_bills f WHERE f.boutique_id=b AND f.branch_id=ANY(branches) AND f.source='stitching'),
 gross AS (SELECT coalesce(sum((f.snapshot->>'total')::bigint),0) n FROM bills f WHERE (f.issued_at AT TIME ZONE 'Asia/Kolkata')::date BETWEEN d1 AND d2),
 credits AS (SELECT coalesce(sum(c.amount),0) n FROM tailo.stitching_credit_notes c WHERE c.boutique_id=b AND c.branch_id=ANY(branches) AND (c.issued_at AT TIME ZONE 'Asia/Kolkata')::date BETWEEN d1 AND d2),
 payments AS (SELECT coalesce(sum(l.amount) FILTER(WHERE l.amount>0),0) receipts,coalesce(-sum(l.amount) FILTER(WHERE l.amount<0),0) refunds FROM tailo.finance_ledger l WHERE l.boutique_id=b AND l.branch_id=ANY(branches) AND l.source='stitching' AND l.entry_date BETWEEN d1 AND d2 AND (method_v='all' OR l.method=method_v)),
 pending AS (SELECT coalesce(sum(greatest(o.paid-o.total,0)),0) n FROM tailo.finance_obligations o WHERE o.boutique_id=b AND o.branch_id=ANY(branches) AND o.source='stitching' AND EXISTS(SELECT 1 FROM tailo.stitching_credit_notes c WHERE c.boutique_id=b AND c.order_id=o.source_id))
 SELECT jsonb_build_object('grossBilling',gross.n,'creditNotes',credits.n,'netBilling',gross.n-credits.n,'collections',payments.receipts,'refunds',payments.refunds,'netCollections',payments.receipts-payments.refunds,'refundPending',pending.n)
 FROM gross,credits,payments,pending
$$;

-- Allow outstanding register to include money owed TO the customer. Keep all
-- other obligation calculations and permission rules as originally defined.
DO $$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v111_finance_pre112(text,uuid,text,jsonb)'::regprocedure) INTO original;
 changed=replace(original,$a$(o.total>o.paid AND o.state IN ('confirmed','active','suspended','pending','reserved'))$a$,$b$((o.total>o.paid AND o.state IN ('confirmed','active','suspended','pending','reserved')) OR (o.source='stitching' AND o.paid>o.total AND EXISTS(SELECT 1 FROM tailo.stitching_credit_notes n WHERE n.boutique_id=o.boutique_id AND n.order_id=o.source_id)))$b$);
 IF changed=original THEN RAISE EXCEPTION 'Obligation filter definition mismatch';END IF;
 EXECUTE changed;
END $$;

ALTER FUNCTION tailo.v111_finance(text,uuid,text,jsonb) RENAME TO v111_finance_pre132;
REVOKE ALL ON FUNCTION tailo.v111_finance_pre132(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v111_finance(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;a uuid;own boolean;fin boolean;rep boolean;branches uuid[];bid uuid;src text;method_v text;
 d1 date;d2 date;today date:=(now() AT TIME ZONE 'Asia/Kolkata')::date;q text;off_v int;oid uuid;
BEGIN
 IF p_action='credit_notes' THEN
  -- Run the established summary authorization and validation first. Reports-only
  -- users may see aggregate figures, not customer-specific credit documents.
  PERFORM tailo.v111_finance_pre132(p_token,p_boutique,'summary',p_data);
 ELSE
  r=tailo.v111_finance_pre132(p_token,p_boutique,p_action,p_data);
 END IF;
 IF p_action NOT IN ('summary','credit_notes','bill_issue','bill_read','obligations') THEN RETURN r;END IF;
 src=coalesce(p_data->>'source','all');
 IF p_action IN ('bill_read','bill_issue') THEN
  IF src='stitching' THEN
   oid=(p_data->>'sourceId')::uuid;
   r=r||jsonb_build_object('creditNotes',tailo.v132_credit_documents(p_boutique,oid),'refundPending',greatest((r->>'paid')::bigint-(r->>'currentTotal')::bigint,0));
  END IF;
  RETURN r;
 END IF;
 IF p_action='obligations' THEN
  RETURN (SELECT coalesce(jsonb_agg(x.value||CASE WHEN x.value->>'source'='stitching' THEN jsonb_build_object('creditAmount',tailo.v132_credit_total(p_boutique,(x.value->>'source_id')::uuid),'refundPending',greatest((x.value->>'paid')::bigint-(x.value->>'total')::bigint,0)) ELSE '{}'::jsonb END ORDER BY x.n),'[]') FROM jsonb_array_elements(r) WITH ORDINALITY x(value,n));
 END IF;
 a=tailo.v103_require(p_token,p_boutique);
 bid=nullif(p_data->>'branchId','')::uuid;
 SELECT coalesce(array_agg(id),'{}') INTO branches FROM tailo.branches WHERE boutique_id=p_boutique AND (bid IS NULL OR id=bid) AND tailo.v104_branch_allowed(a,p_boutique,id,false);
 d1=coalesce((p_data->>'from')::date,date_trunc('month',today)::date);d2=coalesce((p_data->>'to')::date,today);
 method_v=coalesce(p_data->>'methodFilter','all');
 IF p_action='summary' THEN
  RETURN CASE WHEN src IN ('all','stitching') THEN r||jsonb_build_object('stitchingBilling',tailo.v132_billing_summary(p_boutique,branches,d1,d2,method_v)) ELSE r END;
 END IF;
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a AND status='active';
 fin=own OR EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=p_boutique AND mr.user_id=a AND rp.permission_code='finance.view');
 IF NOT coalesce(fin,false) THEN RAISE EXCEPTION 'finance_permission_required' USING ERRCODE='42501';END IF;
 IF src NOT IN ('all','stitching') THEN RETURN '[]';END IF;
 q=lower(coalesce(p_data->>'search',''));off_v=coalesce((p_data->>'offset')::int,0);
 RETURN (SELECT coalesce(jsonb_agg(z ORDER BY z."issuedAt" DESC,z.id),'[]') FROM (
  SELECT n.id,n.number,n.amount,n.issued_at "issuedAt",n.snapshot,n.order_id
  FROM tailo.stitching_credit_notes n
  WHERE n.boutique_id=p_boutique AND n.branch_id=ANY(branches) AND (n.issued_at AT TIME ZONE 'Asia/Kolkata')::date BETWEEN d1 AND d2
    AND (strpos(lower(n.number),q)>0 OR strpos(lower(n.snapshot->>'billNumber'),q)>0 OR strpos(lower(n.snapshot->>'document'),q)>0 OR strpos(lower(n.snapshot->>'party'),q)>0 OR strpos(lower(n.snapshot->>'garment'),q)>0)
  ORDER BY n.issued_at DESC,n.id LIMIT 101 OFFSET off_v) z);
END $$;

REVOKE ALL ON FUNCTION tailo.v132_credit_total(uuid,uuid),tailo.v132_credit_documents(uuid,uuid),tailo.v132_issue_credit(uuid,uuid),tailo.v132_pending_refund(text,uuid,jsonb),tailo.v132_billing_summary(uuid,uuid[],date,date,text),tailo.v128_cancel_quote(uuid,uuid),tailo.v128_cancel_item(text,uuid,jsonb),tailo.v105_orders(text,uuid,text,jsonb),tailo.v111_finance(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v105_orders(text,uuid,text,jsonb),tailo.v111_finance(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('032_stitching_credit_notes');
COMMIT;
