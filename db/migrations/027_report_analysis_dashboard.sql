-- V123: saved presentation preferences and private dashboard settings; no cached report data.
BEGIN;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='026_operational_report_exports') THEN RAISE EXCEPTION 'Migration 026 required';END IF;END $$;
CREATE OR REPLACE FUNCTION tailo.v125_report_layouts(p_token text,p_b uuid,act text,d jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; x uuid; rev int; k text; n text; f jsonb; c jsonb; allowed text[]; bid uuid; q text;
 today_v date; d1 date; d2 date; low_v boolean; r tailo.report_layouts%ROWTYPE; s jsonb; sort_v text; dir_v text; group_v text; groups_allowed text[];
BEGIN
 -- Reuse report permission and current branch rules, never trust a saved filter as authorization.
 s=tailo.v120_reports(p_token,p_b,'setup','{}');a=tailo.v103_require(p_token,p_b);
 IF jsonb_typeof(d) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_layout' USING ERRCODE='22023';END IF;
 k=d->>'kind';
 IF k IS NULL OR k NOT IN ('deadlines','fees','stock','repeat') THEN RAISE EXCEPTION 'invalid_layout' USING ERRCODE='22023';END IF;
 IF act='layout_list' THEN
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id',l.id,'name',l.name,'kind',l.kind,'revision',l.revision,'filters',l.filters,'columns',l.columns) ORDER BY lower(l.name),l.id),'[]')
   FROM tailo.report_layouts l WHERE l.boutique_id=p_b AND l.user_id=a AND l.kind=k
   AND ((l.filters->>'branchId')='' OR tailo.v104_branch_allowed(a,p_b,nullif(l.filters->>'branchId','')::uuid,false)));
 END IF;
 IF act NOT IN ('layout_save','layout_delete') THEN RAISE EXCEPTION 'invalid_layout' USING ERRCODE='22023';END IF;
 -- Serialize bounded inserts and edits; recheck access after lock.
 PERFORM 1 FROM tailo.boutiques WHERE id=p_b FOR UPDATE;
 PERFORM tailo.v120_reports(p_token,p_b,'setup','{}');a=tailo.v103_require(p_token,p_b);
 x=(d->>'id')::uuid;rev=(d->>'revision')::int;
 IF x IS NULL OR rev IS NULL OR rev<0 THEN RAISE EXCEPTION 'invalid_layout' USING ERRCODE='22023';END IF;
 SELECT * INTO r FROM tailo.report_layouts WHERE boutique_id=p_b AND user_id=a AND id=x;
 IF FOUND THEN
  IF r.kind<>k OR r.revision<>rev THEN RAISE EXCEPTION 'layout_changed' USING ERRCODE='40001';END IF;
  bid=nullif(r.filters->>'branchId','')::uuid;
  IF bid IS NOT NULL AND NOT tailo.v104_branch_allowed(a,p_b,bid,false) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
 ELSIF rev<>0 OR act='layout_delete' THEN RAISE EXCEPTION 'layout_changed' USING ERRCODE='40001';
 END IF;
 IF act='layout_delete' THEN
  DELETE FROM tailo.report_layouts WHERE boutique_id=p_b AND user_id=a AND id=x;
  RETURN '{"ok":true}';
 END IF;
 -- Creating/updating preferences is not allowed when the subscription is expired.
 PERFORM tailo.v112_guard(p_token,p_b,NULL);
 n=btrim(d->>'name');f=d->'filters';c=d->'columns';
 IF jsonb_typeof(d->'name') IS DISTINCT FROM 'string' OR coalesce(length(n),0) NOT BETWEEN 1 AND 80
  OR jsonb_typeof(f) IS DISTINCT FROM 'object' OR jsonb_typeof(c) IS DISTINCT FROM 'array'
  THEN RAISE EXCEPTION 'invalid_layout' USING ERRCODE='22023';END IF;
 allowed=CASE k
  WHEN 'deadlines' THEN ARRAY['branch','due','garments','pending','in_progress','held','delivered','cancelled','overdue']
  WHEN 'fees' THEN ARRAY['branch','course','version','enrollments','suspended','fee','paid','balance','due','due_enrollments']
  WHEN 'stock' THEN ARRAY['branch','sku','product','label','unit','physical','held','available','reorder_level','low_stock']
  ELSE ARRAY['branch','customers','repeat_customers','orders','stitching','shop'] END;
 IF jsonb_array_length(c) NOT BETWEEN 1 AND cardinality(allowed)
 OR EXISTS(SELECT 1 FROM jsonb_array_elements(c) e WHERE jsonb_typeof(e)<>'string' OR NOT (e#>>'{}'=ANY(allowed)))
 OR (SELECT count(DISTINCT e) FROM jsonb_array_elements(c) e)<>jsonb_array_length(c)
 THEN RAISE EXCEPTION 'invalid_layout_columns' USING ERRCODE='22023';END IF;
 -- Old saved layouts omit these optional settings and retain default report ordering.
 IF (f?'sortKey' AND jsonb_typeof(f->'sortKey') IS DISTINCT FROM 'string')
 OR (f?'sortDirection' AND jsonb_typeof(f->'sortDirection') IS DISTINCT FROM 'string')
 OR (f?'groupKey' AND jsonb_typeof(f->'groupKey') IS DISTINCT FROM 'string') THEN RAISE EXCEPTION 'invalid_layout_order' USING ERRCODE='22023';END IF;
 sort_v=coalesce(f->>'sortKey','');dir_v=coalesce(f->>'sortDirection','asc');group_v=coalesce(f->>'groupKey','');
 groups_allowed=CASE k WHEN 'deadlines' THEN ARRAY['branch','due'] WHEN 'fees' THEN ARRAY['branch','course','version'] WHEN 'stock' THEN ARRAY['branch','product','unit','low_stock'] ELSE ARRAY['branch'] END;
 IF (sort_v<>'' AND NOT(c?sort_v)) OR dir_v NOT IN ('asc','desc')
 OR (group_v<>'' AND (NOT(group_v=ANY(groups_allowed)) OR NOT(c?group_v))) THEN RAISE EXCEPTION 'invalid_layout_order' USING ERRCODE='22023';END IF;
 IF jsonb_typeof(f->'branchId') IS DISTINCT FROM 'string' OR jsonb_typeof(f->'search') IS DISTINCT FROM 'string'
 OR length(f->>'search')>100 OR jsonb_typeof(f->'lowOnly') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_layout_filters' USING ERRCODE='22023';END IF;
 bid=nullif(f->>'branchId','')::uuid;q=f->>'search';low_v=(f->>'lowOnly')::boolean;
 IF bid IS NOT NULL AND NOT tailo.v104_branch_allowed(a,p_b,bid,false) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
 today_v=(now() AT TIME ZONE 'Asia/Kolkata')::date;
 IF k IN ('deadlines','repeat') THEN
  IF coalesce(f->>'from','')!~'^\d{4}-\d{2}-\d{2}$' OR coalesce(f->>'to','')!~'^\d{4}-\d{2}-\d{2}$' THEN RAISE EXCEPTION 'invalid_dates' USING ERRCODE='22023';END IF;
  d1=(f->>'from')::date;d2=(f->>'to')::date;
  IF d1>d2 OR d2-d1>366 OR d1<date '2000-01-01' OR d2>(CASE WHEN k='deadlines' THEN today_v+366 ELSE today_v END) THEN RAISE EXCEPTION 'invalid_dates' USING ERRCODE='22023';END IF;
 END IF;
 -- Rebuild the metadata; discard extraneous fields and never persist actual result data.
 f=jsonb_build_object('kind',k,'branchId',coalesce(bid::text,''),'search',q,'lowOnly',low_v,'from',coalesce(d1::text,''),'to',coalesce(d2::text,''),'sortKey',sort_v,'sortDirection',dir_v,'groupKey',group_v);
 IF rev=0 THEN
  IF r.id IS NOT NULL THEN RAISE EXCEPTION 'layout_changed' USING ERRCODE='40001';END IF;
  IF (SELECT count(*) FROM tailo.report_layouts WHERE boutique_id=p_b AND user_id=a)>=20 THEN RAISE EXCEPTION 'layout_limit' USING ERRCODE='22023';END IF;
  INSERT INTO tailo.report_layouts(boutique_id,user_id,id,name,kind,filters,columns) VALUES(p_b,a,x,n,k,f,c) RETURNING * INTO r;
 ELSE
  UPDATE tailo.report_layouts SET name=n,revision=revision+1,filters=f,columns=c WHERE boutique_id=p_b AND user_id=a AND id=x RETURNING * INTO r;
 END IF;
 RETURN jsonb_build_object('id',r.id,'name',r.name,'kind',r.kind,'revision',r.revision,'filters',r.filters,'columns',r.columns);
END $$;
REVOKE ALL ON FUNCTION tailo.v125_report_layouts(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v125_report_layouts(text,uuid,text,jsonb) TO tailo_boutique_runtime;

CREATE TABLE tailo.report_dashboards(
 boutique_id uuid NOT NULL,user_id uuid NOT NULL,revision int NOT NULL CHECK(revision>0),
 widgets jsonb NOT NULL CHECK(jsonb_typeof(widgets)='array' AND jsonb_array_length(widgets)<=8),
 PRIMARY KEY(boutique_id,user_id),
 FOREIGN KEY(boutique_id,user_id) REFERENCES tailo.boutique_memberships(boutique_id,user_id) ON DELETE CASCADE
);
ALTER TABLE tailo.report_dashboards ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE tailo.report_dashboards FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;

CREATE FUNCTION tailo.v127_dashboard(p_token text,p_b uuid,act text,d jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;s jsonb;current_v tailo.report_dashboards%ROWTYPE;rev int;items jsonb;w jsonb;clean jsonb:='[]';ids uuid[]:='{}';x uuid;m text;bid uuid;days_v int;today_v date;d1 date;d2 date;
 report_kind text;f jsonb;results jsonb;val numeric;
BEGIN
 IF jsonb_typeof(d) IS DISTINCT FROM 'object' OR act IS NULL OR act NOT IN ('dashboard_get','dashboard_save','dashboard_value') THEN RAISE EXCEPTION 'invalid_dashboard' USING ERRCODE='22023';END IF;
 s=tailo.v120_reports(p_token,p_b,'setup','{}');a=tailo.v103_require(p_token,p_b);today_v=(s->>'today')::date;
 IF act='dashboard_get' THEN
  SELECT * INTO current_v FROM tailo.report_dashboards WHERE boutique_id=p_b AND user_id=a;
  RETURN jsonb_build_object('revision',coalesce(current_v.revision,0),'widgets',coalesce(current_v.widgets,'[]'),'today',today_v,'branches',s->'branches');
 END IF;
 IF act='dashboard_value' THEN
  -- Compute only approved additive metrics from the same complete bounded report. No custom SQL.
  m=d->>'metric';bid=nullif(d->>'branchId','')::uuid;days_v=coalesce((d->>'days')::int,0);
  IF m IS NULL OR m NOT IN ('overdue','upcoming','fee_due','fee_balance','low_stock','orders')
   OR (CASE WHEN m IN ('overdue','upcoming','orders') THEN days_v NOT IN (7,30,90) ELSE days_v<>0 END) THEN RAISE EXCEPTION 'invalid_dashboard_metric' USING ERRCODE='22023';END IF;
  IF bid IS NOT NULL AND NOT tailo.v104_branch_allowed(a,p_b,bid,false) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
  report_kind=CASE WHEN m IN ('overdue','upcoming') THEN 'deadlines' WHEN m IN ('fee_due','fee_balance') THEN 'fees' WHEN m='low_stock' THEN 'stock' ELSE 'repeat' END;
  IF m IN ('overdue','orders') THEN d1=today_v-days_v+1;d2=today_v;
  ELSIF m='upcoming' THEN d1=today_v;d2=today_v+days_v-1;END IF;
  f=jsonb_build_object('kind',report_kind,'branchId',coalesce(bid::text,''),'search','','lowOnly',true);
  IF d1 IS NOT NULL THEN f=f||jsonb_build_object('from',d1,'to',d2);END IF;
  results=tailo.v120_reports(p_token,p_b,'export',f);
  IF m='low_stock' THEN val=jsonb_array_length(results);
  ELSE
   SELECT coalesce(sum(CASE m WHEN 'overdue' THEN (r->>'overdue')::numeric WHEN 'upcoming' THEN (r->>'pending')::numeric+(r->>'in_progress')::numeric+(r->>'held')::numeric
    WHEN 'fee_due' THEN (r->>'due')::numeric WHEN 'fee_balance' THEN (r->>'balance')::numeric ELSE (r->>'orders')::numeric END),0)
    INTO val FROM jsonb_array_elements(results) r;
  END IF;
  RETURN jsonb_build_object('value',val,'today',today_v,'from',d1,'to',d2);
 END IF;
 -- Save metadata only, with optimistic revision and a tenant-level lock for concurrent writes.
 PERFORM 1 FROM tailo.boutiques WHERE id=p_b FOR UPDATE;
 PERFORM tailo.v120_reports(p_token,p_b,'setup','{}');a=tailo.v103_require(p_token,p_b);
 PERFORM tailo.v112_guard(p_token,p_b,NULL);
 SELECT * INTO current_v FROM tailo.report_dashboards WHERE boutique_id=p_b AND user_id=a;
 rev=(d->>'revision')::int;
 IF rev IS NULL OR rev<>coalesce(current_v.revision,0) THEN RAISE EXCEPTION 'dashboard_changed' USING ERRCODE='40001';END IF;
 items=d->'widgets';
 IF jsonb_typeof(items) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'invalid_dashboard_widgets' USING ERRCODE='22023';END IF;
 IF jsonb_array_length(items)>8 THEN RAISE EXCEPTION 'dashboard_limit' USING ERRCODE='22023';END IF;
 FOR w IN SELECT value FROM jsonb_array_elements(items) LOOP
  IF jsonb_typeof(w) IS DISTINCT FROM 'object' OR jsonb_typeof(w->'id') IS DISTINCT FROM 'string'
   OR jsonb_typeof(w->'metric') IS DISTINCT FROM 'string' OR jsonb_typeof(w->'branchId') IS DISTINCT FROM 'string'
   OR jsonb_typeof(w->'days') IS DISTINCT FROM 'number' THEN RAISE EXCEPTION 'invalid_dashboard_widget' USING ERRCODE='22023';END IF;
  x=(w->>'id')::uuid;m=w->>'metric';bid=nullif(w->>'branchId','')::uuid;days_v=(w->>'days')::int;
  IF x=ANY(ids) OR m NOT IN ('overdue','upcoming','fee_due','fee_balance','low_stock','orders')
   OR (CASE WHEN m IN ('overdue','upcoming','orders') THEN days_v NOT IN (7,30,90) ELSE days_v<>0 END) THEN RAISE EXCEPTION 'invalid_dashboard_widget' USING ERRCODE='22023';END IF;
  IF bid IS NOT NULL AND NOT tailo.v104_branch_allowed(a,p_b,bid,false) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
  ids=array_append(ids,x);clean=clean||jsonb_build_array(jsonb_build_object('id',x,'metric',m,'branchId',coalesce(bid::text,''),'days',days_v));
 END LOOP;
 INSERT INTO tailo.report_dashboards(boutique_id,user_id,revision,widgets) VALUES(p_b,a,rev+1,clean)
 ON CONFLICT(boutique_id,user_id) DO UPDATE SET revision=excluded.revision,widgets=excluded.widgets;
 RETURN jsonb_build_object('revision',rev+1,'widgets',clean);
END $$;
REVOKE ALL ON FUNCTION tailo.v127_dashboard(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v127_dashboard(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('027_report_analysis_dashboard');
COMMIT;
