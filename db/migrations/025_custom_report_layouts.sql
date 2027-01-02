-- V121: private, bounded report layout preferences; no stored result rows or SQL.
BEGIN;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='024_product_catalogue_media') THEN RAISE EXCEPTION 'Migration 024 required';END IF;END $$;
CREATE TABLE tailo.report_layouts(
 boutique_id uuid NOT NULL,user_id uuid NOT NULL,id uuid NOT NULL DEFAULT gen_random_uuid(),
 name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 80),
 kind text NOT NULL CHECK(kind IN ('deadlines','fees','stock','repeat')),
 revision int NOT NULL DEFAULT 1 CHECK(revision>0),
 filters jsonb NOT NULL,columns jsonb NOT NULL,
 PRIMARY KEY(boutique_id,user_id,id),
 FOREIGN KEY(boutique_id,user_id) REFERENCES tailo.boutique_memberships(boutique_id,user_id) ON DELETE CASCADE
);
CREATE UNIQUE INDEX report_layout_name ON tailo.report_layouts(boutique_id,user_id,lower(name));
ALTER TABLE tailo.report_layouts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE tailo.report_layouts FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v125_report_layouts(p_token text,p_b uuid,act text,d jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; x uuid; rev int; k text; n text; f jsonb; c jsonb; allowed text[]; bid uuid; q text;
 today_v date; d1 date; d2 date; low_v boolean; r tailo.report_layouts%ROWTYPE; s jsonb;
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
 f=jsonb_build_object('kind',k,'branchId',coalesce(bid::text,''),'search',q,'lowOnly',low_v,'from',coalesce(d1::text,''),'to',coalesce(d2::text,''));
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
INSERT INTO tailo.schema_migrations(version) VALUES('025_custom_report_layouts');
COMMIT;
