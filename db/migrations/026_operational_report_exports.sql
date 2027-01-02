-- V122: one authorization-checked, bounded query for full matching operational report exports.
BEGIN;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='025_custom_report_layouts') THEN RAISE EXCEPTION 'Migration 025 required';END IF;END $$;
CREATE OR REPLACE FUNCTION tailo.v120_reports(p_token text,p_b uuid,act text,d jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; own boolean; bid uuid; branches uuid[]; today date:=(now() AT TIME ZONE 'Asia/Kolkata')::date; d1 date; d2 date; off_v int; kind text; q text; low_only boolean; limit_v int; result_v jsonb;
BEGIN
 a=tailo.v103_require(p_token,p_b);
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_b AND user_id=a AND status='active';
 IF NOT coalesce(own,false) AND NOT EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=p_b AND mr.user_id=a AND rp.permission_code='reports.view') THEN RAISE EXCEPTION 'reports_permission_required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(d) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 IF act='setup' THEN
  RETURN jsonb_build_object('today',today,'branches',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name,is_active FROM tailo.branches WHERE boutique_id=p_b AND tailo.v104_branch_allowed(a,p_b,id,false) ORDER BY is_default DESC,name,id) z));
 END IF;
 IF act IS NULL OR act NOT IN ('report','export') THEN RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';END IF;
 bid=nullif(d->>'branchId','')::uuid;
 IF bid IS NOT NULL AND NOT tailo.v104_branch_allowed(a,p_b,bid,false) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
 SELECT coalesce(array_agg(id),'{}') INTO branches FROM tailo.branches WHERE boutique_id=p_b AND (bid IS NULL OR id=bid) AND tailo.v104_branch_allowed(a,p_b,id,false);
 kind=d->>'kind';off_v=coalesce((d->>'offset')::int,0);q=lower(coalesce(d->>'search',''));
 limit_v=CASE WHEN act='export' THEN 2001 ELSE 101 END;
 IF act='export' AND off_v<>0 THEN RAISE EXCEPTION 'invalid_export_offset' USING ERRCODE='22023';END IF;
 IF kind IS NULL OR kind NOT IN ('deadlines','fees','stock','repeat') OR off_v NOT BETWEEN 0 AND 1000000 OR length(q)>100 THEN RAISE EXCEPTION 'invalid_filter' USING ERRCODE='22023';END IF;
 IF kind IN ('deadlines','repeat') THEN
  d1=coalesce((d->>'from')::date,today-30);d2=coalesce((d->>'to')::date,CASE WHEN kind='deadlines' THEN today+30 ELSE today END);
  IF d1>d2 OR d2-d1>366 OR d1<date '2000-01-01' OR d2>(CASE WHEN kind='deadlines' THEN today+366 ELSE today END) THEN RAISE EXCEPTION 'invalid_dates' USING ERRCODE='22023';END IF;
 END IF;
 IF kind='deadlines' THEN
  result_v=(SELECT coalesce(jsonb_agg(z),'[]') FROM (
   SELECT b.name branch,i.due,count(*) garments,
    count(*) FILTER(WHERE NOT o.cancelled AND NOT o.confirmed) pending,
    count(*) FILTER(WHERE NOT o.cancelled AND o.confirmed AND NOT i.delivered AND NOT i.on_hold) in_progress,
    count(*) FILTER(WHERE NOT o.cancelled AND o.confirmed AND NOT i.delivered AND i.on_hold) held,
    count(*) FILTER(WHERE NOT o.cancelled AND i.delivered) delivered,
    count(*) FILTER(WHERE o.cancelled) cancelled,
    count(*) FILTER(WHERE NOT o.cancelled AND NOT i.delivered AND i.due<today) overdue
   FROM tailo.stitching_items i JOIN tailo.stitching_orders o ON o.boutique_id=i.boutique_id AND o.id=i.order_id
   JOIN tailo.branches b ON b.boutique_id=o.boutique_id AND b.id=o.branch_id
   WHERE i.boutique_id=p_b AND o.branch_id=ANY(branches) AND i.due BETWEEN d1 AND d2 AND strpos(lower(b.name),q)>0
   GROUP BY b.id,b.name,i.due ORDER BY i.due,b.name,b.id LIMIT limit_v OFFSET off_v) z);
 ELSIF kind='fees' THEN
  result_v=(SELECT coalesce(jsonb_agg(z),'[]') FROM (
   WITH eligible AS (SELECT e.* FROM tailo.training_enrollments e WHERE e.boutique_id=p_b AND e.branch_id=ANY(branches) AND e.state IN ('active','suspended')),
   payments AS (SELECT p.enrollment_id,sum(p.amount) paid FROM tailo.training_payments p JOIN eligible e ON e.id=p.enrollment_id WHERE p.boutique_id=p_b GROUP BY p.enrollment_id),
   installments AS (SELECT i.enrollment_id,sum(i.amount) due FROM tailo.training_installments i JOIN eligible e ON e.id=i.enrollment_id WHERE i.boutique_id=p_b AND i.due_date<=today GROUP BY i.enrollment_id)
   SELECT b.name branch,v.title course,v.version,count(*) enrollments,count(*) FILTER(WHERE e.state='suspended') suspended,
   sum(e.fee) fee,sum(coalesce(p.paid,0)) paid,sum(greatest(e.fee-coalesce(p.paid,0),0)) balance,
   sum(greatest(coalesce(i.due,0)-coalesce(p.paid,0),0)) due,
   count(*) FILTER(WHERE coalesce(i.due,0)>coalesce(p.paid,0)) due_enrollments
   FROM eligible e JOIN tailo.branches b ON b.boutique_id=p_b AND b.id=e.branch_id JOIN tailo.training_course_versions v ON v.boutique_id=p_b AND v.id=e.version_id
   LEFT JOIN payments p ON p.enrollment_id=e.id LEFT JOIN installments i ON i.enrollment_id=e.id
   WHERE strpos(lower(v.title),q)>0 OR strpos(lower(b.name),q)>0
   GROUP BY b.id,b.name,v.id,v.title,v.version ORDER BY b.name,b.id,v.title,v.version,v.id LIMIT limit_v OFFSET off_v) z);
 ELSIF kind='stock' THEN
  IF d?'lowOnly' AND jsonb_typeof(d->'lowOnly') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_filter' USING ERRCODE='22023';END IF;
  low_only=coalesce((d->>'lowOnly')::boolean,true);
  result_v=(SELECT coalesce(jsonb_agg(z),'[]') FROM (
   WITH physical AS (SELECT branch_id,variant_id,sum(qty) qty FROM tailo.shop_movements WHERE boutique_id=p_b AND branch_id=ANY(branches) GROUP BY branch_id,variant_id),
   holds AS (SELECT o.branch_id,l.variant_id,sum(l.qty) qty FROM tailo.shop_order_lines l JOIN tailo.shop_orders o ON o.boutique_id=l.boutique_id AND o.id=l.order_id
    WHERE o.boutique_id=p_b AND o.branch_id=ANY(branches) AND (o.state='paid' OR (o.state='reserved' AND o.expires_at>statement_timestamp())) GROUP BY o.branch_id,l.variant_id),
   balances AS (SELECT b.name branch,b.id branch_id,v.id variant_id,v.sku,p.name product,v.label,v.unit,v.reorder_level,
    coalesce(ph.qty,0) physical,coalesce(h.qty,0) held,coalesce(ph.qty,0)-coalesce(h.qty,0) available
    FROM tailo.branches b CROSS JOIN tailo.shop_variants v
    JOIN tailo.shop_products p ON p.boutique_id=v.boutique_id AND p.id=v.product_id AND p.active
    JOIN tailo.shop_categories c ON c.boutique_id=p.boutique_id AND c.id=p.category_id AND c.active
    LEFT JOIN physical ph ON ph.branch_id=b.id AND ph.variant_id=v.id LEFT JOIN holds h ON h.branch_id=b.id AND h.variant_id=v.id
    WHERE b.boutique_id=p_b AND b.id=ANY(branches) AND b.is_active AND v.boutique_id=p_b AND v.active
      AND (strpos(lower(v.sku),q)>0 OR strpos(lower(p.name),q)>0 OR strpos(lower(v.label),q)>0 OR strpos(lower(b.name),q)>0))
   SELECT branch,sku,product,label,unit,reorder_level,physical,held,available,available<=reorder_level low_stock FROM balances
   WHERE NOT low_only OR available<=reorder_level ORDER BY (available<=reorder_level) DESC,branch,branch_id,sku,variant_id LIMIT limit_v OFFSET off_v) z);
 ELSIF kind='repeat' THEN
  result_v=(SELECT coalesce(jsonb_agg(z),'[]') FROM (
   WITH transactions AS (
    SELECT o.branch_id,o.customer_id,'stitching' module FROM tailo.stitching_orders o WHERE o.boutique_id=p_b AND o.branch_id=ANY(branches) AND o.confirmed AND NOT o.cancelled
    AND o.created_at>=d1::timestamp AT TIME ZONE 'Asia/Kolkata' AND o.created_at<(d2+1)::timestamp AT TIME ZONE 'Asia/Kolkata'
    UNION ALL
    SELECT o.branch_id,o.customer_id,'shop' FROM tailo.shop_orders o WHERE o.boutique_id=p_b AND o.branch_id=ANY(branches) AND o.customer_id IS NOT NULL AND o.state='collected'
    AND o.created_at>=d1::timestamp AT TIME ZONE 'Asia/Kolkata' AND o.created_at<(d2+1)::timestamp AT TIME ZONE 'Asia/Kolkata'
   ), customers AS (SELECT branch_id,customer_id,count(*) orders,count(*) FILTER(WHERE module='stitching') stitching,count(*) FILTER(WHERE module='shop') shop FROM transactions GROUP BY branch_id,customer_id)
   SELECT b.name branch,count(c.customer_id) customers,count(c.customer_id) FILTER(WHERE c.orders>1) repeat_customers,
   coalesce(sum(c.orders),0) orders,coalesce(sum(c.stitching),0) stitching,coalesce(sum(c.shop),0) shop
   FROM tailo.branches b LEFT JOIN customers c ON c.branch_id=b.id WHERE b.boutique_id=p_b AND b.id=ANY(branches) AND strpos(lower(b.name),q)>0
   GROUP BY b.id,b.name ORDER BY b.name,b.id LIMIT limit_v OFFSET off_v) z);
 END IF;
 -- Do not return a partial result or an oversized response. The extra row detects overflow.
 IF act='export' AND (jsonb_array_length(result_v)>2000 OR octet_length(result_v::text)>4000000) THEN
  RAISE EXCEPTION 'report_export_limit' USING ERRCODE='54000';
 END IF;
 RETURN result_v;
END $$;
REVOKE ALL ON FUNCTION tailo.v120_reports(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v120_reports(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('026_operational_report_exports');
COMMIT;
