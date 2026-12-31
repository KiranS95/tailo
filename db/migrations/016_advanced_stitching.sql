-- V112 advanced stitching. Additive data; the pre-existing subscription wrapper remains the entry point.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='015_boutique_operations') THEN RAISE EXCEPTION 'Migration 015 required'; END IF; END $$;
CREATE TABLE tailo.stitching_design_images(
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id), id uuid NOT NULL,
 jpeg text NOT NULL CHECK(length(jpeg) BETWEEN 16 AND 40000),
 created_by uuid NOT NULL REFERENCES tailo.platform_users(id),created_at timestamptz NOT NULL DEFAULT now(),PRIMARY KEY(boutique_id,id)
);
CREATE TABLE tailo.stitching_design_versions(
 boutique_id uuid NOT NULL,service_id uuid NOT NULL,version integer NOT NULL CHECK(version>0),
 enabled boolean NOT NULL,parts jsonb NOT NULL CHECK(jsonb_typeof(parts)='array'),
 created_by uuid NOT NULL REFERENCES tailo.platform_users(id),created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,service_id,version),FOREIGN KEY(boutique_id,service_id) REFERENCES tailo.stitching_services(boutique_id,id)
);
CREATE TABLE tailo.stitching_calendars(
 boutique_id uuid NOT NULL,branch_id uuid NOT NULL,
 weekdays integer[] NOT NULL DEFAULT ARRAY[1,2,3,4,5,6,7] CHECK(cardinality(weekdays) BETWEEN 1 AND 7 AND weekdays <@ ARRAY[1,2,3,4,5,6,7]),
 hold_hours integer NOT NULL DEFAULT 0 CHECK(hold_hours BETWEEN 0 AND 720),
 category_limits jsonb NOT NULL DEFAULT '{}' CHECK(jsonb_typeof(category_limits)='object'),
 revision integer NOT NULL CHECK(revision>0),
 PRIMARY KEY(boutique_id,branch_id),FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id)
);
CREATE TABLE tailo.stitching_calendar_blocks(
 boutique_id uuid NOT NULL,branch_id uuid NOT NULL,day date NOT NULL,
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 200),actor uuid NOT NULL REFERENCES tailo.platform_users(id),
 PRIMARY KEY(boutique_id,branch_id,day),FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id)
);
ALTER TABLE tailo.stitching_orders ADD COLUMN hold_until timestamptz;
ALTER TABLE tailo.stitching_items ADD COLUMN design_snapshot jsonb,
 ADD COLUMN material_charge integer NOT NULL DEFAULT 0 CHECK(material_charge BETWEEN 0 AND 100000000),
 ADD COLUMN assigned_tailor uuid REFERENCES tailo.platform_users(id),
 ADD COLUMN assigned_tailor_name text,
 ADD COLUMN on_hold boolean NOT NULL DEFAULT false,
 ADD COLUMN revision integer NOT NULL DEFAULT 0 CHECK(revision>=0);
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['stitching_design_images','stitching_design_versions','stitching_calendars','stitching_calendar_blocks'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime',t);
END LOOP; END $$;
CREATE INDEX stitching_hold_idx ON tailo.stitching_orders(boutique_id,branch_id,hold_until) WHERE NOT confirmed AND NOT cancelled AND hold_until IS NOT NULL;
-- The latest version alone is selectable; all historical versions and image IDs remain immutable.
CREATE FUNCTION tailo.v116_design(p_b uuid,p_service uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce((SELECT jsonb_build_object('serviceId',service_id,'version',version,'enabled',enabled,'parts',parts) FROM tailo.stitching_design_versions WHERE boutique_id=p_b AND service_id=p_service ORDER BY version DESC LIMIT 1),jsonb_build_object('serviceId',p_service,'version',0,'enabled',false,'parts','[]'::jsonb))
$$;
CREATE FUNCTION tailo.v116_validate_design(p_b uuid,parts jsonb,enabled boolean) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE p jsonb;opt jsonb;pid uuid;oid uuid;image uuid;part_ids uuid[]:='{}';option_ids uuid[]:='{}';c int;
BEGIN
 IF enabled IS NULL OR jsonb_typeof(parts) IS DISTINCT FROM 'array' OR jsonb_array_length(parts)>8 OR (enabled AND jsonb_array_length(parts)<1) THEN RAISE EXCEPTION 'invalid_design_config' USING ERRCODE='22023';END IF;
 FOR p IN SELECT value FROM jsonb_array_elements(parts) LOOP
  pid=(p->>'id')::uuid;
  IF pid IS NULL OR pid=ANY(part_ids) OR coalesce(length(btrim(p->>'name')),0) NOT BETWEEN 1 AND 80 OR jsonb_typeof(p->'required') IS DISTINCT FROM 'boolean' OR jsonb_typeof(p->'options') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'invalid_design_config' USING ERRCODE='22023';END IF;
  part_ids=array_append(part_ids,pid);c=jsonb_array_length(p->'options');
  IF c NOT BETWEEN 1 AND 8 THEN RAISE EXCEPTION 'invalid_design_config' USING ERRCODE='22023';END IF;
  FOR opt IN SELECT value FROM jsonb_array_elements(p->'options') LOOP
   oid=(opt->>'id')::uuid;image=nullif(opt->>'imageId','')::uuid;
   IF oid IS NULL OR oid=ANY(option_ids) OR coalesce(length(btrim(opt->>'name')),0) NOT BETWEEN 1 AND 100 OR jsonb_typeof(opt->'price') IS DISTINCT FROM 'number' OR coalesce((opt->>'price')::int,-1) NOT BETWEEN 0 AND 100000000 THEN RAISE EXCEPTION 'invalid_design_config' USING ERRCODE='22023';END IF;
   IF image IS NOT NULL AND NOT EXISTS(SELECT 1 FROM tailo.stitching_design_images WHERE boutique_id=p_b AND id=image) THEN RAISE EXCEPTION 'image_access_required' USING ERRCODE='42501';END IF;
   option_ids=array_append(option_ids,oid);
  END LOOP;
 END LOOP;
END $$;
CREATE FUNCTION tailo.v116_design_quote(p_b uuid,p_service uuid,p_sel jsonb,p_version integer) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE cfg jsonb;part jsonb;opt jsonb;selected jsonb:='[]';ids int:=0;opts int;extra bigint:=0;val text;
BEGIN
 cfg=tailo.v116_design(p_b,p_service);
 IF NOT (cfg->>'enabled')::boolean THEN
  IF p_sel IS DISTINCT FROM '{}'::jsonb OR (p_version IS NOT NULL AND p_version<>(cfg->>'version')::int) THEN RAISE EXCEPTION 'design_changed' USING ERRCODE='22023';END IF;
  RETURN NULL;
 END IF;
 IF p_version IS DISTINCT FROM (cfg->>'version')::int THEN RAISE EXCEPTION 'design_changed' USING ERRCODE='22023';END IF;
 IF jsonb_typeof(p_sel) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'design_selection_required' USING ERRCODE='22023';END IF;
 FOR part IN SELECT value FROM jsonb_array_elements(cfg->'parts') LOOP
  val=p_sel->>(part->>'id');
  IF val IS NULL OR val='' THEN
   IF (part->>'required')::boolean THEN RAISE EXCEPTION 'design_selection_required' USING ERRCODE='22023';END IF;
   IF p_sel?(part->>'id') THEN RAISE EXCEPTION 'invalid_design_option' USING ERRCODE='22023';END IF;
   CONTINUE;
  END IF;
  SELECT value INTO opt FROM jsonb_array_elements(part->'options') WHERE value->>'id'=val;
  IF NOT FOUND THEN RAISE EXCEPTION 'invalid_design_option' USING ERRCODE='22023';END IF;
  extra=extra+(opt->>'price')::int;ids=ids+1;
  selected=selected||jsonb_build_array(jsonb_build_object('partId',part->>'id','part',part->>'name','optionId',opt->>'id','option',opt->>'name','price',(opt->>'price')::int,'imageId',opt->>'imageId'));
 END LOOP;
 SELECT count(*) INTO opts FROM jsonb_object_keys(p_sel);
 IF opts<>ids OR extra>100000000 THEN RAISE EXCEPTION 'invalid_design_option' USING ERRCODE='22023';END IF;
 RETURN jsonb_build_object('version',(cfg->>'version')::int,'options',selected,'extra',extra);
END $$;
CREATE FUNCTION tailo.v116_calendar(p_b uuid,p_branch uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce((SELECT jsonb_build_object('weekdays',weekdays,'holdHours',hold_hours,'categoryLimits',category_limits,'revision',revision) FROM tailo.stitching_calendars WHERE boutique_id=p_b AND branch_id=p_branch),'{"weekdays":[1,2,3,4,5,6,7],"holdHours":0,"categoryLimits":{},"revision":0}'::jsonb)
$$;
-- Shared availability calculation: current branch policy, current reservations incl delivered, not cancelled.
CREATE FUNCTION tailo.v116_capacity(p_b uuid,p_branch uuid,p_day date,p_category text,p_points int,p_exclude uuid DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE p jsonb;cal jsonb;used bigint;lim int;units int;closed boolean;why text;
BEGIN
 SELECT policy INTO p FROM tailo.stitching_settings WHERE boutique_id=p_b AND branch_id=p_branch;
 p=coalesce(p,tailo.v105_default());cal=tailo.v116_calendar(p_b,p_branch);
 SELECT reason INTO why FROM tailo.stitching_calendar_blocks WHERE boutique_id=p_b AND branch_id=p_branch AND day=p_day;
 closed=why IS NOT NULL OR NOT (cal->'weekdays' @> jsonb_build_array(extract(isodow from p_day)::int));
 IF closed AND why IS NULL THEN why='Non-working day';END IF;
 lim=CASE WHEN p->>'capacityMode'='category' THEN coalesce((cal->'categoryLimits'->>p_category)::int,(p->>'capacityLimit')::int) ELSE (p->>'capacityLimit')::int END;
 units=CASE WHEN p->>'capacityMode'='points' THEN p_points ELSE 1 END;
 SELECT coalesce(sum(CASE WHEN p->>'capacityMode'='points' THEN i.points ELSE 1 END),0) INTO used FROM tailo.stitching_items i JOIN tailo.stitching_orders o ON o.boutique_id=i.boutique_id AND o.id=i.order_id
 WHERE i.boutique_id=p_b AND o.branch_id=p_branch AND NOT o.cancelled AND i.due=p_day AND (p_exclude IS NULL OR i.id<>p_exclude) AND (p->>'capacityMode'<>'category' OR i.category=p_category);
 RETURN jsonb_build_object('day',p_day,'mode',p->>'capacityMode','used',used,'limit',lim,'units',units,'closed',closed,'reason',why,'available',NOT closed AND used+units<=lim,'leadDays',(p->>'leadDays')::int);
END $$;
CREATE FUNCTION tailo.v116_reserve(p_b uuid,p_branch uuid,p_day date,p_category text,p_points int,p_exclude uuid,p_owner boolean,p_override text) RETURNS jsonb LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE cap jsonb;today date:=(now() AT TIME ZONE 'Asia/Kolkata')::date;
BEGIN
 cap=tailo.v116_capacity(p_b,p_branch,p_day,p_category,p_points,p_exclude);
 IF p_day IS NULL OR p_day<today+(cap->>'leadDays')::int OR p_day>today+730 THEN RAISE EXCEPTION 'invalid_due_date' USING ERRCODE='22023';END IF;
 IF length(coalesce(btrim(p_override),''))>500 THEN RAISE EXCEPTION 'invalid_override' USING ERRCODE='22023';END IF;
 IF coalesce(btrim(p_override),'')<>'' AND NOT p_owner THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF NOT (cap->>'available')::boolean THEN
  IF NOT p_owner OR coalesce(length(btrim(p_override)),0)=0 THEN
   IF (cap->>'closed')::boolean THEN RAISE EXCEPTION 'calendar_closed' USING ERRCODE='22023';ELSE RAISE EXCEPTION 'capacity_exceeded' USING ERRCODE='22023';END IF;
  END IF;
  RETURN cap||jsonb_build_object('override',btrim(p_override));
 END IF;
 RETURN cap;
END $$;
-- Lazy expiry on successful authorized order/calendar operations. No background cost and no expiry of existing legacy orders.
CREATE FUNCTION tailo.v116_expire(p_b uuid,a uuid) RETURNS integer LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r record;n int:=0;
BEGIN
 FOR r IN UPDATE tailo.stitching_orders o SET cancelled=true
  WHERE o.boutique_id=p_b AND NOT o.cancelled AND NOT o.confirmed AND o.hold_until<=clock_timestamp()
  AND tailo.v104_branch_allowed(a,p_b,o.branch_id,true)
  AND NOT EXISTS(SELECT 1 FROM tailo.stitching_payments WHERE boutique_id=p_b AND order_id=o.id)
  AND NOT EXISTS(SELECT 1 FROM tailo.finance_bills WHERE boutique_id=p_b AND source='stitching' AND source_id=o.id)
  AND NOT EXISTS(SELECT 1 FROM tailo.stitching_items WHERE boutique_id=p_b AND order_id=o.id AND (stage<>0 OR delivered))
  RETURNING o.id,o.hold_until LOOP
   INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(p_b,r.id,'hold_expired',jsonb_build_object('holdUntil',r.hold_until),a);
   n=n+1;
 END LOOP; RETURN n;
END $$;
CREATE FUNCTION tailo.v116_tailors(p_b uuid,p_branch uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce(jsonb_agg(z ORDER BY z.name,z.id),'[]') FROM (
  SELECT u.id,u.display_name name FROM tailo.platform_users u JOIN tailo.boutique_memberships m ON m.user_id=u.id AND m.boutique_id=p_b
  WHERE u.status='active' AND m.status='active' AND tailo.v104_branch_allowed(u.id,p_b,p_branch,true) AND
   (m.membership_type='owner' OR EXISTS(SELECT 1 FROM tailo.membership_roles r JOIN tailo.role_permissions rp ON rp.boutique_id=r.boutique_id AND rp.role_id=r.role_id WHERE r.boutique_id=p_b AND r.user_id=u.id AND rp.permission_code='orders.manage'))
 ) z
$$;
CREATE OR REPLACE FUNCTION tailo.v105_orders_pre112(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; own boolean; bid uuid; cid uuid; oid uuid; iid uuid; mid uuid; fid uuid; sid uuid; payid uuid; p jsonb; x jsonb; s tailo.stitching_services%ROWTYPE; o tailo.stitching_orders%ROWTYPE; i tailo.stitching_items%ROWTYPE; c tailo.customer_details%ROWTYPE; f tailo.customer_family%ROWTYPE; total_price bigint:=0; disc integer; price_v integer; paid integer; amt integer; due_v date; st integer; used integer; q text; offset_v integer; result jsonb; cfg jsonb; cap jsonb; ds jsonb; cal jsonb; mat int; hold_hours int; iid_new uuid; rv int; rec_item record; day1 date; day2 date; days int[]; category_limits jsonb; reason_v text; new_state boolean; tailor_id uuid; tailor_name text; new_total bigint; today date:=(now() at time zone 'Asia/Kolkata')::date;
BEGIN
 a=tailo.v103_require(p_token,p_boutique);
 -- Tenant lock serializes reservations, permissions, master updates and transactions.
 PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;
 a=tailo.v103_require(p_token,p_boutique);
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a;
 IF NOT own AND NOT EXISTS(SELECT 1 FROM tailo.membership_roles r JOIN tailo.role_permissions rp ON rp.boutique_id=r.boutique_id AND rp.role_id=r.role_id WHERE r.boutique_id=p_boutique AND r.user_id=a AND rp.permission_code='orders.manage') THEN RAISE EXCEPTION 'order_permission_required' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023'; END IF;

 IF p_action IN ('list','detail','create','calendar_data','board','availability','expire_holds','confirm','payment','cancel','advance','reschedule','reopen','hold_item','assign_tailor','revise_quote','readiness') THEN
  used=tailo.v116_expire(p_boutique,a);
  IF p_action='expire_holds' THEN RETURN jsonb_build_object('expired',used);END IF;
 END IF;
 IF p_action='design_get' THEN
  sid=(p_data->>'serviceId')::uuid;
  IF NOT EXISTS(SELECT 1 FROM tailo.stitching_services WHERE boutique_id=p_boutique AND id=sid) THEN RAISE EXCEPTION 'service_access_required' USING ERRCODE='42501';END IF;
  RETURN tailo.v116_design(p_boutique,sid);
 END IF;
 IF p_action='design_image' THEN
  iid=(p_data->>'imageId')::uuid;
  SELECT jsonb_build_object('image',jpeg) INTO result FROM tailo.stitching_design_images WHERE boutique_id=p_boutique AND id=iid;
  IF NOT FOUND THEN RAISE EXCEPTION 'image_access_required' USING ERRCODE='42501';END IF;
  RETURN result;
 END IF;
 IF p_action='design_image_save' THEN
  IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
  PERFORM tailo.v112_guard(p_token,p_boutique,'stitching');
  iid=(p_data->>'imageId')::uuid;q=p_data->>'image';
  IF iid IS NULL OR coalesce(length(q),0) NOT BETWEEN 16 AND 40000 OR q!~'^[A-Za-z0-9+/]+={0,2}$' OR left(q,4)<>'/9j/' OR length(q)%4<>0 THEN RAISE EXCEPTION 'invalid_image' USING ERRCODE='22023'; END IF;
  IF right(encode(decode(q,'base64'),'hex'),4)<>'ffd9' THEN RAISE EXCEPTION 'invalid_image' USING ERRCODE='22023';END IF;
  IF EXISTS(SELECT 1 FROM tailo.stitching_design_images WHERE boutique_id=p_boutique AND id=iid AND jpeg=q) THEN RETURN jsonb_build_object('id',iid);END IF;
  IF (SELECT count(*) FROM tailo.stitching_design_images WHERE boutique_id=p_boutique)>=500 THEN RAISE EXCEPTION 'image_limit' USING ERRCODE='22023';END IF;
  INSERT INTO tailo.stitching_design_images(boutique_id,id,jpeg,created_by) VALUES(p_boutique,iid,q,a);RETURN jsonb_build_object('id',iid);
 END IF;
 IF p_action='design_save' THEN
  IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
  PERFORM tailo.v112_guard(p_token,p_boutique,'stitching');
  sid=(p_data->>'serviceId')::uuid;
  SELECT * INTO s FROM tailo.stitching_services WHERE boutique_id=p_boutique AND id=sid;
  IF NOT FOUND THEN RAISE EXCEPTION 'service_access_required' USING ERRCODE='42501';END IF;
  cfg=tailo.v116_design(p_boutique,sid);
  IF (p_data->>'version')::int IS DISTINCT FROM (cfg->>'version')::int THEN RAISE EXCEPTION 'design_changed' USING ERRCODE='22023';END IF;
  IF jsonb_typeof(p_data->'enabled') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_design_config' USING ERRCODE='22023';END IF;
  new_state=(p_data->>'enabled')::boolean;
  IF new_state AND s.price_mode='quote' THEN RAISE EXCEPTION 'design_quote_conflict' USING ERRCODE='22023';END IF;
  PERFORM tailo.v116_validate_design(p_boutique,p_data->'parts',new_state);
  INSERT INTO tailo.stitching_design_versions(boutique_id,service_id,version,enabled,parts,created_by) VALUES(p_boutique,sid,(cfg->>'version')::int+1,new_state,p_data->'parts',a);
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_boutique,a,'stitching.design_version','stitching_service',sid,jsonb_build_object('version',(cfg->>'version')::int+1,'enabled',new_state));
  RETURN tailo.v116_design(p_boutique,sid);
 END IF;
 IF p_action IN ('calendar_data','calendar_save','calendar_block','calendar_unblock','board','availability','tailors') THEN
  bid=(p_data->>'branchId')::uuid;
  IF NOT tailo.v104_branch_allowed(a,p_boutique,bid,p_action IN ('calendar_save','calendar_block','calendar_unblock')) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
  IF p_action='tailors' THEN RETURN tailo.v116_tailors(p_boutique,bid);END IF;
  cal=tailo.v116_calendar(p_boutique,bid);
  IF p_action IN ('calendar_save','calendar_block','calendar_unblock') AND NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
  IF p_action='calendar_save' THEN
   IF (p_data->>'revision')::int IS DISTINCT FROM (cal->>'revision')::int THEN RAISE EXCEPTION 'calendar_changed' USING ERRCODE='22023';END IF;
   IF jsonb_typeof(p_data->'weekdays') IS DISTINCT FROM 'array' OR jsonb_typeof(p_data->'categoryLimits') IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_calendar' USING ERRCODE='22023';END IF;
   SELECT array_agg(DISTINCT value::int ORDER BY value::int) INTO days FROM jsonb_array_elements_text(p_data->'weekdays');
   hold_hours=(p_data->>'holdHours')::int;category_limits=p_data->'categoryLimits';
   IF days IS NULL OR NOT days <@ ARRAY[1,2,3,4,5,6,7] OR hold_hours IS NULL OR hold_hours NOT BETWEEN 0 AND 720 OR (SELECT count(*) FROM jsonb_object_keys(category_limits))>100 OR EXISTS(SELECT 1 FROM jsonb_each(category_limits) z WHERE length(btrim(z.key)) NOT BETWEEN 1 AND 100 OR jsonb_typeof(z.value)<>'number' OR (z.value#>>'{}')::int NOT BETWEEN 1 AND 100000) THEN RAISE EXCEPTION 'invalid_calendar' USING ERRCODE='22023';END IF;
   INSERT INTO tailo.stitching_calendars VALUES(p_boutique,bid,days,hold_hours,category_limits,(cal->>'revision')::int+1) ON CONFLICT(boutique_id,branch_id) DO UPDATE SET weekdays=excluded.weekdays,hold_hours=excluded.hold_hours,category_limits=excluded.category_limits,revision=excluded.revision;
   INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_boutique,a,'stitching.calendar_saved','branch',bid,jsonb_build_object('revision',(cal->>'revision')::int+1));
   RETURN tailo.v116_calendar(p_boutique,bid);
  END IF;
  IF p_action IN ('calendar_block','calendar_unblock') THEN
   day1=(p_data->>'day')::date;reason_v=btrim(coalesce(p_data->>'reason',''));
   IF day1 IS NULL OR day1<today OR day1>today+730 OR length(reason_v) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'invalid_calendar' USING ERRCODE='22023';END IF;
   IF p_action='calendar_block' THEN
    INSERT INTO tailo.stitching_calendar_blocks VALUES(p_boutique,bid,day1,reason_v,a) ON CONFLICT(boutique_id,branch_id,day) DO UPDATE SET reason=excluded.reason,actor=a;
   ELSE DELETE FROM tailo.stitching_calendar_blocks WHERE boutique_id=p_boutique AND branch_id=bid AND day=day1;END IF;
   INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_boutique,a,p_action,'branch',bid,jsonb_build_object('day',day1,'reason',reason_v));RETURN '{"ok":true}';
  END IF;
  IF p_action='availability' THEN
   SELECT * INTO s FROM tailo.stitching_services WHERE boutique_id=p_boutique AND id=(p_data->>'serviceId')::uuid AND active;
   IF NOT FOUND THEN RAISE EXCEPTION 'service_access_required' USING ERRCODE='42501';END IF;
   day1=(p_data->>'day')::date;
   IF day1 IS NULL OR day1<today OR day1>today+730 THEN RAISE EXCEPTION 'invalid_due_date' USING ERRCODE='22023';END IF;
   cap=tailo.v116_capacity(p_boutique,bid,day1,s.category,s.points,NULL);
   RETURN cap||jsonb_build_object('leadAllowed',day1>=today+(cap->>'leadDays')::int);
  END IF;
  day1=(p_data->>'from')::date;day2=(p_data->>'to')::date;
  IF day1 IS NULL OR day2 IS NULL OR day1<'2000-01-01' OR day2<day1 OR day2-day1>30 OR day2>today+730 THEN RAISE EXCEPTION 'invalid_calendar_range' USING ERRCODE='22023';END IF;
  IF p_action='calendar_data' THEN
   q=coalesce(p_data->>'category','');IF length(q)>100 THEN RAISE EXCEPTION 'invalid_calendar' USING ERRCODE='22023';END IF;
   RETURN jsonb_build_object('calendar',cal,'days',(SELECT coalesce(jsonb_agg(tailo.v116_capacity(p_boutique,bid,d::date,q,1,NULL) ORDER BY d),'[]') FROM generate_series(day1,day2,interval '1 day') d),
    'blocks',(SELECT coalesce(jsonb_agg(jsonb_build_object('day',day,'reason',reason) ORDER BY day),'[]') FROM tailo.stitching_calendar_blocks WHERE boutique_id=p_boutique AND branch_id=bid AND day BETWEEN day1 AND day2));
  END IF;
  offset_v=coalesce((p_data->>'offset')::int,0);q=coalesce(p_data->>'filter','open');
  IF offset_v NOT BETWEEN 0 AND 1000000 OR q NOT IN ('open','all','held','delivered','pending') THEN RAISE EXCEPTION 'invalid_filter' USING ERRCODE='22023';END IF;
  RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT bo.id order_id,bo.number,bo.customer_name,bo.confirmed,bo.cancelled,bi.id item_id,bi.service_name,bi.family_name,bi.due,bi.stage,bi.delivered,bi.on_hold,bi.assigned_tailor_name,bi.points,
   CASE WHEN bo.cancelled THEN 'Cancelled' WHEN bi.delivered THEN 'Delivered' WHEN bi.on_hold THEN 'On hold' WHEN NOT bo.confirmed THEN 'Pending confirmation' WHEN bi.stage=0 THEN 'Awaiting readiness' WHEN bi.stage<=jsonb_array_length(bo.policy->'stages') THEN bo.policy->'stages'->>(bi.stage-1) ELSE 'Ready for delivery' END status
   FROM tailo.stitching_items bi JOIN tailo.stitching_orders bo ON bo.boutique_id=bi.boutique_id AND bo.id=bi.order_id
   WHERE bi.boutique_id=p_boutique AND bo.branch_id=bid AND bi.due BETWEEN day1 AND day2 AND
   (q='all' OR (q='open' AND NOT bo.cancelled AND NOT bi.delivered) OR (q='held' AND NOT bo.cancelled AND bi.on_hold AND NOT bi.delivered) OR (q='delivered' AND NOT bo.cancelled AND bi.delivered) OR (q='pending' AND NOT bo.cancelled AND NOT bo.confirmed)) ORDER BY bi.due,bo.number,bi.id LIMIT 101 OFFSET offset_v) z);
 END IF;
 IF p_action='setup' THEN
 RETURN jsonb_build_object('owner',own,'default',tailo.v105_default(),'branches',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT b.id,b.name,b.is_active,coalesce(ss.policy,tailo.v105_default()) policy FROM tailo.branches b LEFT JOIN tailo.stitching_settings ss ON ss.boutique_id=b.boutique_id AND ss.branch_id=b.id WHERE b.boutique_id=p_boutique AND tailo.v104_branch_allowed(a,p_boutique,b.id,false) ORDER BY b.is_default DESC,b.name) z),
 'services',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT ss.*, (tailo.v116_design(p_boutique,ss.id)->>'enabled')::boolean custom_design FROM tailo.stitching_services ss WHERE ss.boutique_id=p_boutique ORDER BY name,id) z),
 'templates',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT t.id,v.name_en FROM tailo.measurement_templates t JOIN LATERAL(SELECT name_en FROM tailo.measurement_template_versions WHERE boutique_id=t.boutique_id AND template_id=t.id ORDER BY version DESC LIMIT 1) v ON true WHERE t.boutique_id=p_boutique AND t.active ORDER BY v.name_en) z));
 END IF;
 IF p_action IN ('service_save','policy_save') THEN
 IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
 IF p_action='service_save' THEN
  sid=coalesce((p_data->>'id')::uuid,gen_random_uuid());
  IF p_data->>'priceMode' NOT IN ('fixed','design','quote') OR jsonb_typeof(p_data->'active') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_service' USING ERRCODE='22023'; END IF;
  IF p_data->>'priceMode'='quote' AND (tailo.v116_design(p_boutique,sid)->>'enabled')::boolean THEN RAISE EXCEPTION 'design_quote_conflict' USING ERRCODE='22023';END IF;
  INSERT INTO tailo.stitching_services(boutique_id,id,name,category,template_id,price_mode,price,points,active) VALUES(p_boutique,sid,trim(p_data->>'name'),lower(trim(p_data->>'category')),(p_data->>'templateId')::uuid,p_data->>'priceMode',(p_data->>'price')::int,(p_data->>'points')::int,(p_data->>'active')::boolean)
  ON CONFLICT(boutique_id,id) DO UPDATE SET name=excluded.name,category=excluded.category,template_id=excluded.template_id,price_mode=excluded.price_mode,price=excluded.price,points=excluded.points,active=excluded.active;
  RETURN jsonb_build_object('id',sid);
 END IF;
 bid=(p_data->>'branchId')::uuid; p=p_data->'policy';
 IF NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p->'stages') IS DISTINCT FROM 'array' OR jsonb_array_length(p->'stages') NOT BETWEEN 1 AND 12 OR EXISTS(SELECT 1 FROM jsonb_array_elements(p->'stages') v WHERE jsonb_typeof(v)<>'string' OR length(trim(v#>>'{}')) NOT BETWEEN 1 AND 80)
 OR coalesce(p->>'confirmation','') NOT IN ('manual','automatic') OR coalesce(p->>'paymentMode','') NOT IN ('none','fixed','percent','full') OR coalesce(p->>'paymentGate','') NOT IN ('confirm','start')
 OR coalesce(p->>'capacityMode','') NOT IN ('count','category','points') OR coalesce((p->>'capacityLimit')::int,0) NOT BETWEEN 1 AND 100000 OR coalesce((p->>'leadDays')::int,-1) NOT BETWEEN 0 AND 365
 OR coalesce((p->>'paymentValue')::int,-1) NOT BETWEEN 0 AND 100000000 OR (p->>'paymentMode'='percent' AND (p->>'paymentValue')::int>100)
 OR jsonb_typeof(p->'requireFabric') IS DISTINCT FROM 'boolean' OR jsonb_typeof(p->'requireDesign') IS DISTINCT FROM 'boolean' OR jsonb_typeof(p->'requireMeasurement') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_policy' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.stitching_settings VALUES(p_boutique,bid,p) ON CONFLICT(boutique_id,branch_id) DO UPDATE SET policy=excluded.policy;
 RETURN '{"ok":true}';
 END IF;
 IF p_action='customers' THEN
 bid=(p_data->>'branchId')::uuid;q=lower(coalesce(p_data->>'search',''));
 IF NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT d.customer_id id,d.name,d.customer_code code FROM tailo.customer_details d JOIN tailo.boutique_customers bc ON bc.boutique_id=d.boutique_id AND bc.id=d.customer_id WHERE d.boutique_id=p_boutique AND d.branch_id=bid AND bc.status='active' AND d.consent_recorded AND (strpos(lower(d.name),q)>0 OR strpos(lower(d.customer_code),q)>0 OR strpos(d.phone,q)>0) ORDER BY d.name LIMIT 50) z);
 END IF;
 IF p_action='members' THEN
 cid=(p_data->>'customerId')::uuid; SELECT * INTO c FROM tailo.customer_details WHERE boutique_id=p_boutique AND customer_id=cid;
 IF NOT FOUND OR NOT c.consent_recorded OR NOT tailo.v104_branch_allowed(a,p_boutique,c.branch_id,true) OR NOT EXISTS(SELECT 1 FROM tailo.boutique_customers WHERE boutique_id=p_boutique AND id=cid AND status='active') THEN RAISE EXCEPTION 'customer_access_required' USING ERRCODE='42501'; END IF;
 RETURN jsonb_build_object('family',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name FROM tailo.customer_family WHERE boutique_id=p_boutique AND customer_id=cid AND active ORDER BY name) z),'measurements',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT m.id,m.family_id,m.template_id,m.version,m.measured_on,v.name_en FROM tailo.customer_measurements m JOIN tailo.measurement_template_versions v ON v.boutique_id=m.boutique_id AND v.id=m.template_version_id WHERE m.boutique_id=p_boutique AND m.customer_id=cid AND m.branch_id=c.branch_id ORDER BY m.version DESC,m.created_at DESC LIMIT 500) z));
 END IF;
 IF p_action='list' THEN
 q=lower(coalesce(p_data->>'search',''));offset_v=coalesce((p_data->>'offset')::int,0);
 IF offset_v NOT BETWEEN 0 AND 1000000 THEN RAISE EXCEPTION 'invalid_filter' USING ERRCODE='22023'; END IF;
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT ord.id,ord.number,ord.customer_name,ord.confirmed,ord.cancelled,ord.hold_until,ord.total,ord.created_at,b.name branch,(SELECT min(due) FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=ord.id AND NOT delivered) due,(SELECT count(*) FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=ord.id) items,(SELECT count(*) FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=ord.id AND delivered) delivered,(SELECT coalesce(sum(amount),0) FROM tailo.stitching_payments WHERE boutique_id=p_boutique AND order_id=ord.id) paid FROM tailo.stitching_orders ord JOIN tailo.branches b ON b.boutique_id=ord.boutique_id AND b.id=ord.branch_id WHERE ord.boutique_id=p_boutique AND tailo.v104_branch_allowed(a,p_boutique,ord.branch_id,false) AND (strpos(lower(ord.customer_name),q)>0 OR strpos(lower(ord.number),q)>0) ORDER BY ord.created_at DESC,ord.id LIMIT 51 OFFSET offset_v) z);
 END IF;
 oid=(p_data->>'orderId')::uuid;
 IF p_action='create' THEN
 bid=(p_data->>'branchId')::uuid;cid=(p_data->>'customerId')::uuid;
 IF oid IS NULL OR NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 SELECT * INTO o FROM tailo.stitching_orders WHERE boutique_id=p_boutique AND id=oid;
 IF FOUND THEN IF o.actor<>a OR o.branch_id<>bid OR o.customer_id<>cid THEN RAISE EXCEPTION 'order_conflict' USING ERRCODE='42501'; END IF; RETURN jsonb_build_object('id',oid); END IF;
 SELECT * INTO c FROM tailo.customer_details WHERE boutique_id=p_boutique AND customer_id=cid AND branch_id=bid AND consent_recorded;
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM tailo.boutique_customers WHERE boutique_id=p_boutique AND id=cid AND status='active') THEN RAISE EXCEPTION 'customer_access_required' USING ERRCODE='42501'; END IF;
 SELECT policy INTO p FROM tailo.stitching_settings WHERE boutique_id=p_boutique AND branch_id=bid; p=coalesce(p,tailo.v105_default());
 IF jsonb_typeof(p_data->'items') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'items') NOT BETWEEN 1 AND 30 THEN RAISE EXCEPTION 'invalid_items' USING ERRCODE='22023'; END IF;
 disc=coalesce((p_data->>'discount')::int,0); IF disc<0 OR (disc>0 AND NOT own) THEN RAISE EXCEPTION 'discount_owner_required' USING ERRCODE='42501'; END IF;
 cal=tailo.v116_calendar(p_boutique,bid);hold_hours=(cal->>'holdHours')::int;
 INSERT INTO tailo.stitching_orders(boutique_id,id,branch_id,customer_id,customer_name,number,created_at,actor,confirmed,cancelled,policy,discount,total,notes,hold_until)
 VALUES(p_boutique,oid,bid,cid,c.name,'O-'||upper(left(replace(oid::text,'-',''),12)),now(),a,false,false,p,disc,0,coalesce(p_data->>'notes',''),CASE WHEN hold_hours>0 THEN clock_timestamp()+make_interval(hours=>hold_hours) END);
 FOR x IN SELECT value FROM jsonb_array_elements(p_data->'items') LOOP
  SELECT * INTO s FROM tailo.stitching_services WHERE boutique_id=p_boutique AND id=(x->>'serviceId')::uuid AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'service_inactive' USING ERRCODE='22023'; END IF;
  IF s.price_mode='quote' AND NOT own THEN RAISE EXCEPTION 'quote_owner_required' USING ERRCODE='42501'; END IF;
  ds=tailo.v116_design_quote(p_boutique,s.id,coalesce(x->'selections','{}'::jsonb),(x->>'designVersion')::int);
  mat=coalesce((x->>'materialCharge')::int,0);
  IF mat<0 OR mat>100000000 OR (mat>0 AND (NOT own OR s.price_mode='quote')) THEN RAISE EXCEPTION 'invalid_material_charge' USING ERRCODE='22023';END IF;
  IF s.price_mode<>'quote' AND (x->>'price')::bigint IS DISTINCT FROM s.price::bigint+coalesce((ds->>'extra')::bigint,0)+mat THEN RAISE EXCEPTION 'price_changed' USING ERRCODE='22023';END IF;
  price_v=CASE WHEN s.price_mode='quote' THEN (x->>'price')::int ELSE s.price+coalesce((ds->>'extra')::int,0)+mat END;
  IF ds IS NOT NULL THEN ds=ds||jsonb_build_object('base',s.price,'materialCharge',mat,'total',price_v);END IF;
  IF price_v IS NULL OR price_v NOT BETWEEN 0 AND 100000000 THEN RAISE EXCEPTION 'invalid_price' USING ERRCODE='22023'; END IF;
  fid=(x->>'familyId')::uuid;mid=(x->>'measurementId')::uuid;due_v=(x->>'due')::date;
  SELECT * INTO f FROM tailo.customer_family WHERE boutique_id=p_boutique AND customer_id=cid AND id=fid AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'family_access_required' USING ERRCODE='42501'; END IF;
  IF mid IS NOT NULL AND NOT EXISTS(SELECT 1 FROM tailo.customer_measurements WHERE boutique_id=p_boutique AND customer_id=cid AND family_id=fid AND id=mid AND branch_id=bid AND (s.template_id IS NULL OR template_id=s.template_id)) THEN RAISE EXCEPTION 'measurement_mismatch' USING ERRCODE='22023'; END IF;
  cap=tailo.v116_reserve(p_boutique,bid,due_v,s.category,s.points,NULL,own,x->>'overrideReason');
  INSERT INTO tailo.stitching_items(boutique_id,order_id,customer_id,family_id,family_name,service_id,service_name,category,price_mode,template_id,measurement_id,price,points,design,fabric,due,fabric_ready,design_ready,notes,design_snapshot,material_charge)
  VALUES(p_boutique,oid,cid,fid,f.name,s.id,s.name,s.category,s.price_mode,s.template_id,mid,price_v,s.points,coalesce(x->>'design',''),x->>'fabric',due_v,coalesce((x->>'fabricReady')::boolean,false),coalesce((x->>'designReady')::boolean,false),coalesce(x->>'notes',''),ds,mat) RETURNING id INTO iid_new;
  IF cap?'override' THEN INSERT INTO tailo.stitching_events(boutique_id,order_id,item_id,action,details,actor) VALUES(p_boutique,oid,iid_new,'capacity_override',cap,a);END IF;
  total_price=total_price+price_v;
 END LOOP;
 IF disc>total_price OR total_price>1000000000 THEN RAISE EXCEPTION 'invalid_discount' USING ERRCODE='22023'; END IF;
 UPDATE tailo.stitching_orders SET total=total_price-disc,confirmed=(p->>'confirmation'='automatic' AND (p->>'paymentGate'<>'confirm' OR tailo.v105_gate(p,(total_price-disc)::int)=0)) WHERE boutique_id=p_boutique AND id=oid;
 UPDATE tailo.stitching_orders SET hold_until=NULL WHERE boutique_id=p_boutique AND id=oid AND confirmed;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(p_boutique,oid,'created',jsonb_build_object('total',total_price-disc),a);
 RETURN jsonb_build_object('id',oid);
 END IF;
 SELECT * INTO o FROM tailo.stitching_orders WHERE boutique_id=p_boutique AND id=oid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_boutique,o.branch_id,p_action<>'detail') THEN RAISE EXCEPTION 'order_access_required' USING ERRCODE='42501'; END IF;
 p=o.policy; SELECT coalesce(sum(amount),0) INTO paid FROM tailo.stitching_payments WHERE boutique_id=p_boutique AND order_id=oid;
 IF p_action='detail' THEN
 RETURN jsonb_build_object('order',to_jsonb(o),'paid',paid,'items',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT si.*,m.version measurement_version,m.readings,v.fields,v.unit FROM tailo.stitching_items si LEFT JOIN tailo.customer_measurements m ON m.boutique_id=si.boutique_id AND m.id=si.measurement_id LEFT JOIN tailo.measurement_template_versions v ON v.boutique_id=m.boutique_id AND v.id=m.template_version_id WHERE si.boutique_id=p_boutique AND si.order_id=oid ORDER BY si.due,si.id) z),'payments',CASE WHEN own THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT amount,method,reference,recorded_at FROM tailo.stitching_payments WHERE boutique_id=p_boutique AND order_id=oid ORDER BY recorded_at) z) ELSE '[]'::jsonb END,'events',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT action,details,at,item_id FROM tailo.stitching_events WHERE boutique_id=p_boutique AND order_id=oid ORDER BY at DESC LIMIT 100) z));
 END IF;
 IF p_action='reopen' THEN
  reason_v=btrim(coalesce(p_data->>'reason',''));
  IF NOT own OR NOT o.cancelled OR paid<>0 OR length(reason_v) NOT BETWEEN 1 AND 500 OR EXISTS(SELECT 1 FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=oid AND (stage<>0 OR delivered)) OR EXISTS(SELECT 1 FROM tailo.finance_bills WHERE boutique_id=p_boutique AND source='stitching' AND source_id=oid) THEN RAISE EXCEPTION 'reopen_not_allowed' USING ERRCODE='22023';END IF;
  IF NOT EXISTS(SELECT 1 FROM tailo.customer_details d JOIN tailo.boutique_customers bc ON bc.boutique_id=d.boutique_id AND bc.id=d.customer_id WHERE d.boutique_id=p_boutique AND d.customer_id=o.customer_id AND d.branch_id=o.branch_id AND d.consent_recorded AND bc.status='active') OR EXISTS(SELECT 1 FROM tailo.stitching_items si JOIN tailo.customer_family cf ON cf.boutique_id=si.boutique_id AND cf.id=si.family_id AND cf.customer_id=si.customer_id WHERE si.boutique_id=p_boutique AND si.order_id=oid AND NOT cf.active) THEN RAISE EXCEPTION 'customer_access_required' USING ERRCODE='42501';END IF;
  cal=tailo.v116_calendar(p_boutique,o.branch_id);hold_hours=(cal->>'holdHours')::int;
  UPDATE tailo.stitching_orders SET cancelled=false,confirmed=false,hold_until=CASE WHEN hold_hours>0 AND NOT EXISTS(SELECT 1 FROM tailo.stitching_payments WHERE boutique_id=p_boutique AND order_id=oid) THEN clock_timestamp()+make_interval(hours=>hold_hours) END WHERE boutique_id=p_boutique AND id=oid;
  FOR rec_item IN SELECT * FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=oid LOOP
   cap=tailo.v116_reserve(p_boutique,o.branch_id,rec_item.due,rec_item.category,rec_item.points,rec_item.id,own,NULL);
  END LOOP;
  INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(p_boutique,oid,'reopened',jsonb_build_object('reason',reason_v),a);
  RETURN '{"ok":true}';
 END IF;
 IF o.cancelled THEN RAISE EXCEPTION 'order_cancelled' USING ERRCODE='22023'; END IF;
 IF p_action='cancel' THEN
 IF NOT own OR paid<>0 OR EXISTS(SELECT 1 FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=oid AND delivered) OR EXISTS(SELECT 1 FROM tailo.finance_bills WHERE boutique_id=p_boutique AND source='stitching' AND source_id=oid) OR length(trim(coalesce(p_data->>'reason',''))) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'cancel_not_allowed' USING ERRCODE='22023'; END IF;
 UPDATE tailo.stitching_orders SET cancelled=true WHERE boutique_id=p_boutique AND id=oid;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(p_boutique,oid,'cancelled',jsonb_build_object('reason',p_data->>'reason'),a); RETURN '{"ok":true}';
 END IF;
 IF p_action='confirm' THEN
 IF p->>'paymentGate'='confirm' AND paid<tailo.v105_gate(p,o.total) THEN RAISE EXCEPTION 'advance_required' USING ERRCODE='22023'; END IF;
 IF NOT o.confirmed THEN UPDATE tailo.stitching_orders SET confirmed=true,hold_until=NULL WHERE boutique_id=p_boutique AND id=oid;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(p_boutique,oid,'confirmed','{}',a); END IF;
 RETURN '{"ok":true}';
 END IF;
 IF p_action='payment' THEN
 IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
 payid=(p_data->>'paymentId')::uuid; amt=(p_data->>'amount')::int;
 IF EXISTS(SELECT 1 FROM tailo.stitching_payments WHERE boutique_id=p_boutique AND id=payid AND order_id=oid AND amount=amt AND method=p_data->>'method' AND reference=coalesce(p_data->>'reference','')) THEN RETURN '{"ok":true}'; END IF;
 IF amt IS NULL OR amt=0 OR paid::bigint+amt NOT BETWEEN 0 AND o.total OR (amt<0 AND length(trim(coalesce(p_data->>'reference','')))=0) OR (p_data->>'method'='upi' AND length(trim(coalesce(p_data->>'reference','')))=0) THEN RAISE EXCEPTION 'invalid_payment' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.stitching_payments VALUES(p_boutique,payid,oid,amt,p_data->>'method',coalesce(p_data->>'reference',''),now(),a);
 UPDATE tailo.stitching_orders SET hold_until=NULL WHERE boutique_id=p_boutique AND id=oid;
 IF p->>'confirmation'='automatic' AND p->>'paymentGate'='confirm' AND paid+amt>=tailo.v105_gate(p,o.total) THEN UPDATE tailo.stitching_orders SET confirmed=true,hold_until=NULL WHERE boutique_id=p_boutique AND id=oid; END IF;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,action,details,actor) VALUES(p_boutique,oid,CASE WHEN amt>0 THEN 'payment' ELSE 'refund' END,jsonb_build_object('amount',amt),a);
 RETURN '{"ok":true}';
 END IF;
 iid=(p_data->>'itemId')::uuid;SELECT * INTO i FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=oid AND id=iid;
 IF NOT FOUND OR i.delivered THEN RAISE EXCEPTION 'item_access_required' USING ERRCODE='42501'; END IF;

 IF p_action IN ('assign_tailor','hold_item','reschedule','revise_quote') THEN
  IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
  rv=(p_data->>'revision')::int;reason_v=btrim(coalesce(p_data->>'reason',''));
  IF rv IS DISTINCT FROM i.revision THEN RAISE EXCEPTION 'item_changed' USING ERRCODE='22023';END IF;
  IF length(reason_v) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'reason_required' USING ERRCODE='22023';END IF;
  IF p_action='assign_tailor' THEN
   tailor_id=nullif(p_data->>'tailorId','')::uuid;tailor_name=NULL;
   IF tailor_id IS NOT NULL THEN
    SELECT z->>'name' INTO tailor_name FROM jsonb_array_elements(tailo.v116_tailors(p_boutique,o.branch_id)) z WHERE z->>'id'=tailor_id::text;
    IF NOT FOUND THEN RAISE EXCEPTION 'tailor_access_required' USING ERRCODE='42501';END IF;
   END IF;
   UPDATE tailo.stitching_items SET assigned_tailor=tailor_id,assigned_tailor_name=tailor_name,revision=revision+1 WHERE boutique_id=p_boutique AND id=iid;
   result=jsonb_build_object('from',i.assigned_tailor_name,'to',tailor_name,'reason',reason_v);
  ELSIF p_action='hold_item' THEN
   IF jsonb_typeof(p_data->'onHold') IS DISTINCT FROM 'boolean' OR (p_data->>'onHold')::boolean=i.on_hold THEN RAISE EXCEPTION 'invalid_transition' USING ERRCODE='22023';END IF;
   new_state=(p_data->>'onHold')::boolean;
   UPDATE tailo.stitching_items SET on_hold=new_state,revision=revision+1 WHERE boutique_id=p_boutique AND id=iid;
   result=jsonb_build_object('from',i.on_hold,'to',new_state,'reason',reason_v);
  ELSIF p_action='reschedule' THEN
   due_v=(p_data->>'due')::date;
   IF due_v IS NOT DISTINCT FROM i.due THEN RAISE EXCEPTION 'invalid_due_date' USING ERRCODE='22023';END IF;
   cap=tailo.v116_reserve(p_boutique,o.branch_id,due_v,i.category,i.points,i.id,own,p_data->>'overrideReason');
   UPDATE tailo.stitching_items SET due=due_v,revision=revision+1 WHERE boutique_id=p_boutique AND id=iid;
   result=jsonb_build_object('from',i.due,'to',due_v,'reason',reason_v,'capacity',cap);
  ELSE
   price_v=(p_data->>'price')::int;
   IF o.confirmed OR i.price_mode<>'quote' OR price_v IS NULL OR price_v NOT BETWEEN 0 AND 100000000 OR jsonb_typeof(p_data->'customerAgreed') IS DISTINCT FROM 'boolean' OR NOT (p_data->>'customerAgreed')::boolean OR EXISTS(SELECT 1 FROM tailo.stitching_items WHERE boutique_id=p_boutique AND order_id=oid AND (stage<>0 OR delivered)) OR EXISTS(SELECT 1 FROM tailo.stitching_payments WHERE boutique_id=p_boutique AND order_id=oid) OR EXISTS(SELECT 1 FROM tailo.finance_bills WHERE boutique_id=p_boutique AND source='stitching' AND source_id=oid) THEN RAISE EXCEPTION 'quote_revision_not_allowed' USING ERRCODE='22023';END IF;
   new_total=o.total::bigint-i.price+price_v;IF new_total NOT BETWEEN 0 AND 1000000000 THEN RAISE EXCEPTION 'invalid_discount' USING ERRCODE='22023';END IF;
   UPDATE tailo.stitching_items SET price=price_v,revision=revision+1 WHERE boutique_id=p_boutique AND id=iid;
   UPDATE tailo.stitching_orders SET total=new_total WHERE boutique_id=p_boutique AND id=oid;
   result=jsonb_build_object('from',i.price,'to',price_v,'oldTotal',o.total,'newTotal',new_total,'customerAgreed',true,'reason',reason_v);
  END IF;
  INSERT INTO tailo.stitching_events(boutique_id,order_id,item_id,action,details,actor) VALUES(p_boutique,oid,iid,p_action,result,a);RETURN '{"ok":true}';
 END IF;
 IF p_action='readiness' THEN
 IF i.stage<>0 THEN RAISE EXCEPTION 'already_started' USING ERRCODE='22023'; END IF;
 mid=(p_data->>'measurementId')::uuid;
 IF mid IS NOT NULL AND NOT EXISTS(SELECT 1 FROM tailo.customer_measurements WHERE boutique_id=p_boutique AND customer_id=i.customer_id AND family_id=i.family_id AND id=mid AND branch_id=o.branch_id AND (i.template_id IS NULL OR template_id=i.template_id)) THEN RAISE EXCEPTION 'measurement_mismatch' USING ERRCODE='22023'; END IF;
 UPDATE tailo.stitching_items SET measurement_id=mid,fabric_ready=(p_data->>'fabricReady')::boolean,design_ready=(p_data->>'designReady')::boolean,revision=revision+1 WHERE boutique_id=p_boutique AND id=iid;
 ELSIF p_action='advance' THEN
 st=jsonb_array_length(p->'stages');
 IF i.on_hold THEN RAISE EXCEPTION 'item_on_hold' USING ERRCODE='22023';END IF;
 IF NOT o.confirmed OR (p_data->>'expectedStage')::int IS DISTINCT FROM i.stage OR i.stage>st+1 THEN RAISE EXCEPTION 'invalid_transition' USING ERRCODE='22023'; END IF;
 IF i.stage=0 AND (((p->>'requireFabric')::boolean AND NOT i.fabric_ready) OR ((p->>'requireDesign')::boolean AND NOT i.design_ready) OR ((p->>'requireMeasurement')::boolean AND i.measurement_id IS NULL) OR paid<tailo.v105_gate(p,o.total)) THEN RAISE EXCEPTION 'readiness_required' USING ERRCODE='22023'; END IF;
 IF i.stage=st+1 THEN UPDATE tailo.stitching_items SET delivered=true,revision=revision+1 WHERE boutique_id=p_boutique AND id=iid;
 ELSE UPDATE tailo.stitching_items SET stage=stage+1,revision=revision+1 WHERE boutique_id=p_boutique AND id=iid; END IF;
 ELSE RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.stitching_events(boutique_id,order_id,item_id,action,details,actor) VALUES(p_boutique,oid,iid,p_action,CASE WHEN p_action='advance' THEN jsonb_build_object('from',i.stage,'to',i.stage+1) ELSE p_data - 'action' END,a);
 RETURN '{"ok":true}';
END $$;
CREATE OR REPLACE FUNCTION tailo.v113_public(p_slug text,p_branch uuid,p_search text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE b uuid;s tailo.storefront_settings%ROWTYPE;v jsonb;allow_shop boolean;allow_stitch boolean;avail jsonb;
BEGIN
 IF length(coalesce(p_search,''))>200 THEN RAISE EXCEPTION 'invalid_search' USING ERRCODE='22023';END IF;
 IF p_slug IS NULL THEN RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT bt.slug,bt.name,sf.tagline,sf.address FROM tailo.boutiques bt JOIN tailo.storefront_settings sf ON sf.boutique_id=bt.id WHERE bt.status='active' AND sf.published AND sf.listed AND (strpos(lower(bt.name),lower(coalesce(p_search,'')))>0 OR strpos(lower(sf.address),lower(coalesce(p_search,'')))>0) ORDER BY bt.name LIMIT 100) z);END IF;
 SELECT id INTO b FROM tailo.boutiques WHERE slug=p_slug AND status='active';
 SELECT * INTO s FROM tailo.storefront_settings WHERE boutique_id=b AND published;
 IF NOT FOUND THEN RETURN NULL;END IF;
 v=tailo.v112_state(b);allow_shop=s.shop AND v->>'state'<>'expired' AND v->'features'?'shop';allow_stitch=s.stitching AND v->>'state'<>'expired' AND v->'features'?'stitching';
 IF p_branch IS NOT NULL AND NOT EXISTS(SELECT 1 FROM tailo.branches WHERE boutique_id=b AND id=p_branch AND is_active) THEN RAISE EXCEPTION 'invalid_branch' USING ERRCODE='22023';END IF;
 RETURN jsonb_build_object('name',(SELECT name FROM tailo.boutiques WHERE id=b),'slug',p_slug,'tagline',s.tagline,'description',s.description,'phone',s.phone,'email',s.email,'address',s.address,'hours',s.hours,
 'registration',s.registration AND v->>'state'<>'expired' AND v->'features'?'customers','stitching',allow_stitch,'shop',allow_shop,
 'branches',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name FROM tailo.branches WHERE boutique_id=b AND is_active ORDER BY is_default DESC,name) z),
 'services',CASE WHEN allow_stitch THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name,category,price_mode,(tailo.v116_design(b,id)->>'enabled')::boolean custom_design,CASE WHEN price_mode='quote' THEN NULL ELSE price END price FROM tailo.stitching_services WHERE boutique_id=b AND active AND (strpos(lower(name),lower(coalesce(p_search,'')))>0 OR strpos(lower(category),lower(coalesce(p_search,'')))>0) ORDER BY name LIMIT 200) z) ELSE '[]'::jsonb END,
 'products',CASE WHEN allow_shop AND p_branch IS NOT NULL THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT v.id,v.label,v.unit,v.selling_price,p.name product,p.description,c.name category,(tailo.v110_shop_balance(b,p_branch,v.id)->>'available')::numeric>0 in_stock FROM tailo.shop_variants v JOIN tailo.shop_products p ON p.boutique_id=v.boutique_id AND p.id=v.product_id JOIN tailo.shop_categories c ON c.boutique_id=p.boutique_id AND c.id=p.category_id WHERE v.boutique_id=b AND v.active AND p.active AND c.active AND (strpos(lower(p.name),lower(coalesce(p_search,'')))>0 OR strpos(lower(v.label),lower(coalesce(p_search,'')))>0 OR strpos(lower(c.name),lower(coalesce(p_search,'')))>0) ORDER BY p.name,v.label LIMIT 200) z) ELSE '[]'::jsonb END);
END $$;
CREATE OR REPLACE FUNCTION tailo.v113_customer(p_token text,p_slug text,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;b uuid;r tailo.customer_registrations%ROWTYPE; c tailo.customer_details%ROWTYPE; x uuid;bid uuid; y jsonb;lines jsonb:='[]';v record;qty numeric;due_v date;kind_v text;notes_v text;family_id_v uuid;email_v text;qname text;phone_v text;today date:=tailo.v112_today();
BEGIN
 a=tailo.v113_customer_user(p_token);IF a IS NULL THEN IF p_action='session' THEN RETURN '{"state":"anonymous"}'; ELSE RAISE EXCEPTION 'customer_signin_required' USING ERRCODE='28000';END IF;END IF;
 SELECT id INTO b FROM tailo.boutiques WHERE slug=p_slug AND status='active';IF b IS NULL THEN RAISE EXCEPTION 'store_not_available' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 IF p_action IN ('register','request','withdraw') THEN PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE; a=tailo.v113_customer_user(p_token);IF a IS NULL THEN RAISE EXCEPTION 'customer_signin_required' USING ERRCODE='28000';END IF;END IF;
 SELECT * INTO r FROM tailo.customer_registrations WHERE boutique_id=b AND user_id=a;
 SELECT email INTO email_v FROM tailo.learner_google_identity WHERE user_id=a;
 SELECT display_name INTO qname FROM tailo.platform_users WHERE id=a;
 IF r.state='approved' THEN SELECT d.* INTO c FROM tailo.customer_details d JOIN tailo.boutique_customers bc ON bc.boutique_id=d.boutique_id AND bc.id=d.customer_id WHERE d.boutique_id=b AND d.customer_id=r.customer_id AND bc.user_id=a AND bc.status='active' AND d.consent_recorded;END IF;
 IF p_action='session' THEN RETURN jsonb_build_object('state','authenticated','name',qname,'email',email_v,'boutique',(SELECT name FROM tailo.boutiques WHERE id=b),'registration',CASE WHEN r.state='approved' AND c.customer_id IS NULL THEN 'unavailable' ELSE coalesce(r.state,'none') END,'branchId',r.branch_id,'customerCode',c.customer_code,'shareMeasurements',coalesce(r.share_measurements,false));END IF;
 IF p_action='register' THEN
 PERFORM tailo.v113_new_allowed(b,'customers');
 IF r.state IN ('pending','approved') THEN RAISE EXCEPTION 'registration_exists' USING ERRCODE='22023';END IF;
 bid=(p_data->>'branchId')::uuid;phone_v=btrim(coalesce(p_data->>'phone',''));
 IF NOT EXISTS(SELECT 1 FROM tailo.branches WHERE boutique_id=b AND id=bid AND is_active) OR (p_data->>'consent')::boolean IS DISTINCT FROM true THEN RAISE EXCEPTION 'consent_required' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.customer_registrations(boutique_id,user_id,branch_id,name,email,phone,state) VALUES(b,a,bid,btrim(p_data->>'name'),email_v,phone_v,'pending')
 ON CONFLICT(boutique_id,user_id) DO UPDATE SET branch_id=excluded.branch_id,name=excluded.name,email=excluded.email,phone=excluded.phone,state='pending',customer_id=NULL,share_measurements=false,consent_at=now(),updated_at=now();
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(b,a,'customer.registration_requested','customer_registration',a);
 RETURN '{"ok":true}';
 END IF;
 IF c.customer_id IS NULL THEN RAISE EXCEPTION 'customer_approval_required' USING ERRCODE='42501';END IF;
 IF p_action='profile' THEN RETURN jsonb_build_object('customer',jsonb_build_object('name',c.name,'code',c.customer_code,'phone',c.phone,'email',c.email,'branchId',c.branch_id,'branch',(SELECT name FROM tailo.branches WHERE boutique_id=b AND id=c.branch_id)),
 'family',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name,relationship FROM tailo.customer_family WHERE boutique_id=b AND customer_id=c.customer_id AND active ORDER BY name) z),
 'measurements',CASE WHEN r.share_measurements THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT m.id,f.name family,mt.name_en template,mt.unit,mt.fields,m.readings,m.version,m.measured_on FROM tailo.customer_measurements m JOIN tailo.customer_family f ON f.boutique_id=m.boutique_id AND f.customer_id=m.customer_id AND f.id=m.family_id JOIN tailo.measurement_template_versions mt ON mt.boutique_id=m.boutique_id AND mt.id=m.template_version_id WHERE m.boutique_id=b AND m.customer_id=c.customer_id AND f.active ORDER BY m.created_at DESC LIMIT 100) z) ELSE '[]'::jsonb END);END IF;
 IF p_action='orders' THEN RETURN jsonb_build_object(
 'requests',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,kind,state,payload,notes,decision,created_at,order_id FROM tailo.customer_requests WHERE boutique_id=b AND customer_id=c.customer_id ORDER BY created_at DESC LIMIT 100) z),
 'stitching',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT o.id,o.number,o.total,o.confirmed,o.cancelled,o.hold_until,o.created_at,coalesce((SELECT sum(amount) FROM tailo.stitching_payments WHERE boutique_id=b AND order_id=o.id),0) paid,
 (SELECT coalesce(jsonb_agg(i),'[]') FROM (SELECT service_name,family_name,due,delivered,stage,CASE WHEN delivered THEN 'Delivered' WHEN on_hold THEN 'On hold' WHEN stage=0 THEN 'Awaiting start' WHEN stage<=jsonb_array_length(o.policy->'stages') THEN o.policy->'stages'->>(stage-1) ELSE 'Ready' END stage_name FROM tailo.stitching_items WHERE boutique_id=b AND order_id=o.id) i) items
 FROM tailo.stitching_orders o WHERE o.boutique_id=b AND o.customer_id=c.customer_id ORDER BY o.created_at DESC LIMIT 100) z),
 'shop',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT o.id,o.code,o.total,CASE WHEN o.state='reserved' AND o.expires_at<=now() THEN 'expired' ELSE o.state END state,o.created_at,o.expires_at,coalesce((SELECT sum(CASE kind WHEN 'receipt' THEN amount ELSE -amount END) FROM tailo.shop_payments WHERE boutique_id=b AND order_id=o.id),0) paid,
 (SELECT coalesce(jsonb_agg(i),'[]') FROM (SELECT sl.label,sl.qty,sl.unit,sl.amount FROM tailo.shop_order_lines sl WHERE sl.boutique_id=b AND sl.order_id=o.id) i) items FROM tailo.shop_orders o WHERE o.boutique_id=b AND o.customer_id=c.customer_id ORDER BY o.created_at DESC LIMIT 100) z),
 'payments',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT l.source,l.document,l.entry_date,l.amount,l.method,l.kind FROM tailo.finance_ledger l WHERE l.boutique_id=b AND ((l.source='stitching' AND EXISTS(SELECT 1 FROM tailo.stitching_orders o WHERE o.boutique_id=b AND o.id=l.source_id AND o.customer_id=c.customer_id)) OR (l.source='shop' AND EXISTS(SELECT 1 FROM tailo.shop_orders o WHERE o.boutique_id=b AND o.id=l.source_id AND o.customer_id=c.customer_id))) ORDER BY l.at DESC LIMIT 200) z));END IF;
 IF p_action='withdraw' THEN UPDATE tailo.customer_requests SET state='withdrawn',updated_at=now() WHERE boutique_id=b AND customer_id=c.customer_id AND id=(p_data->>'id')::uuid AND state='pending';IF NOT FOUND THEN RAISE EXCEPTION 'request_not_pending' USING ERRCODE='22023';END IF;RETURN '{"ok":true}';END IF;
 IF p_action='request' THEN
 x=(p_data->>'id')::uuid;kind_v=p_data->>'kind';notes_v=btrim(coalesce(p_data->>'notes',''));
 IF x IS NULL OR kind_v NOT IN ('shop','stitching') OR kind_v IS NULL THEN RAISE EXCEPTION 'invalid_request' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.customer_requests WHERE boutique_id=b AND id=x AND customer_id=c.customer_id) THEN RETURN '{"ok":true}';END IF;
 PERFORM tailo.v113_new_allowed(b,kind_v);
 IF NOT EXISTS(SELECT 1 FROM tailo.branches WHERE boutique_id=b AND id=c.branch_id AND is_active) THEN RAISE EXCEPTION 'invalid_branch' USING ERRCODE='22023';END IF;
 IF (SELECT count(*) FROM tailo.customer_requests WHERE boutique_id=b AND customer_id=c.customer_id AND state='pending')>=20 THEN RAISE EXCEPTION 'too_many_requests' USING ERRCODE='22023';END IF;
 IF kind_v='stitching' THEN
 SELECT id,name,price_mode,price INTO v FROM tailo.stitching_services WHERE boutique_id=b AND id=(p_data->>'serviceId')::uuid AND active;
 family_id_v=(p_data->>'familyId')::uuid;due_v=(p_data->>'due')::date;
 IF NOT FOUND OR due_v NOT BETWEEN today AND today+730 OR due_v IS NULL OR NOT EXISTS(SELECT 1 FROM tailo.customer_family WHERE boutique_id=b AND customer_id=c.customer_id AND id=family_id_v AND active) THEN RAISE EXCEPTION 'invalid_request' USING ERRCODE='22023';END IF;
 y=jsonb_build_object('serviceId',v.id,'service',v.name,'priceMode',v.price_mode,'price',CASE WHEN v.price_mode='quote' OR (tailo.v116_design(b,v.id)->>'enabled')::boolean THEN NULL ELSE v.price END,'familyId',family_id_v,'family',(SELECT name FROM tailo.customer_family WHERE boutique_id=b AND customer_id=c.customer_id AND id=family_id_v),'due',due_v);
 ELSE
 IF jsonb_typeof(p_data->'lines') IS DISTINCT FROM 'array' OR jsonb_array_length(p_data->'lines') NOT BETWEEN 1 AND 20 THEN RAISE EXCEPTION 'invalid_request' USING ERRCODE='22023';END IF;
 IF (SELECT count(DISTINCT z->>'variantId') FROM jsonb_array_elements(p_data->'lines') z)<>jsonb_array_length(p_data->'lines') THEN RAISE EXCEPTION 'invalid_request' USING ERRCODE='22023';END IF;
 FOR y IN SELECT value FROM jsonb_array_elements(p_data->'lines') LOOP
 SELECT v0.id,v0.label,v0.unit,v0.selling_price,p.name product INTO v FROM tailo.shop_variants v0 JOIN tailo.shop_products p ON p.boutique_id=v0.boutique_id AND p.id=v0.product_id JOIN tailo.shop_categories ca ON ca.boutique_id=p.boutique_id AND ca.id=p.category_id WHERE v0.boutique_id=b AND v0.id=(y->>'variantId')::uuid AND v0.active AND p.active AND ca.active;
 qty=(y->>'qty')::numeric;
 IF NOT FOUND OR qty IS NULL OR NOT tailo.v110_shop_qty(v.unit,qty) OR qty>(tailo.v110_shop_balance(b,c.branch_id,v.id)->>'available')::numeric OR (y->>'expectedPrice')::int IS DISTINCT FROM v.selling_price THEN RAISE EXCEPTION 'price_or_stock_changed' USING ERRCODE='22023';END IF;
 lines=lines||jsonb_build_array(jsonb_build_object('variantId',v.id,'label',v.product||' · '||v.label,'unit',v.unit,'qty',qty,'expectedPrice',v.selling_price));
 END LOOP;y=jsonb_build_object('lines',lines);
 END IF;
 INSERT INTO tailo.customer_requests(boutique_id,id,customer_id,branch_id,kind,payload,notes) VALUES(b,x,c.customer_id,c.branch_id,kind_v,y,notes_v);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(b,a,'customer.requested','customer_request',x);
 RETURN '{"ok":true}';
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
CREATE OR REPLACE FUNCTION tailo.v113_manage(p_token text,p_b uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;own boolean;stitch boolean;shop_v boolean; r tailo.customer_registrations%ROWTYPE; req tailo.customer_requests%ROWTYPE;c tailo.customer_details%ROWTYPE;s tailo.stitching_services%ROWTYPE;
 x uuid;cid uuid;decision_v text;price_v int;due_v date; q text; result jsonb; share_v boolean;
BEGIN
 a=tailo.v103_require(p_token,p_b);
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 IF p_action IN ('settings_save','registration_decide','sharing','request_decide') THEN PERFORM 1 FROM tailo.boutiques WHERE id=p_b FOR UPDATE;a=tailo.v103_require(p_token,p_b);END IF;
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_b AND user_id=a AND status='active';
 SELECT own OR EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=p_b AND mr.user_id=a AND rp.permission_code='orders.manage'),own OR EXISTS(SELECT 1 FROM tailo.membership_roles mr JOIN tailo.role_permissions rp ON rp.boutique_id=mr.boutique_id AND rp.role_id=mr.role_id WHERE mr.boutique_id=p_b AND mr.user_id=a AND rp.permission_code='products.manage') INTO stitch,shop_v;
 IF p_action='setup' THEN
 IF NOT(own OR stitch OR shop_v) THEN RAISE EXCEPTION 'permission_required' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('owner',own,'stitching',stitch,'shop',shop_v,'slug',(SELECT slug FROM tailo.boutiques WHERE id=p_b),
 'settings',CASE WHEN own THEN coalesce((SELECT to_jsonb(sf) FROM tailo.storefront_settings sf WHERE sf.boutique_id=p_b),'{}') ELSE '{}'::jsonb END,
 'registrations',CASE WHEN own THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT r0.user_id,r0.name,r0.email,r0.phone,r0.state,r0.customer_id,r0.share_measurements,r0.branch_id,br.name branch,r0.consent_at FROM tailo.customer_registrations r0 JOIN tailo.branches br ON br.boutique_id=r0.boutique_id AND br.id=r0.branch_id WHERE r0.boutique_id=p_b ORDER BY (r0.state='pending') DESC,r0.updated_at DESC LIMIT 200) z) ELSE '[]'::jsonb END,
 'requests',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT r0.id,r0.kind,r0.state,r0.payload,r0.notes,r0.decision,r0.created_at,r0.order_id,d.name customer,br.name branch FROM tailo.customer_requests r0 JOIN tailo.customer_details d ON d.boutique_id=r0.boutique_id AND d.customer_id=r0.customer_id JOIN tailo.branches br ON br.boutique_id=r0.boutique_id AND br.id=r0.branch_id WHERE r0.boutique_id=p_b AND tailo.v104_branch_allowed(a,p_b,r0.branch_id,false) AND ((r0.kind='stitching' AND stitch) OR (r0.kind='shop' AND shop_v)) ORDER BY (r0.state='pending') DESC,r0.created_at DESC LIMIT 200) z));
 END IF;
 IF p_action IN ('settings_save','registration_decide','sharing','link_search') AND NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF p_action='settings_save' THEN
 INSERT INTO tailo.storefront_settings VALUES(p_b,(p_data->>'published')::boolean,(p_data->>'listed')::boolean,btrim(coalesce(p_data->>'tagline','')),btrim(coalesce(p_data->>'description','')),btrim(coalesce(p_data->>'phone','')),btrim(coalesce(p_data->>'email','')),btrim(coalesce(p_data->>'address','')),btrim(coalesce(p_data->>'hours','')),(p_data->>'stitching')::boolean,(p_data->>'shop')::boolean,(p_data->>'registration')::boolean)
 ON CONFLICT(boutique_id) DO UPDATE SET published=excluded.published,listed=excluded.listed,tagline=excluded.tagline,description=excluded.description,phone=excluded.phone,email=excluded.email,address=excluded.address,hours=excluded.hours,stitching=excluded.stitching,shop=excluded.shop,registration=excluded.registration;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_b,a,'storefront.settings','boutique',p_b);RETURN '{"ok":true}';
 END IF;
 IF p_action IN ('registration_decide','sharing','link_search') THEN
 x=(p_data->>'userId')::uuid;SELECT * INTO r FROM tailo.customer_registrations WHERE boutique_id=p_b AND user_id=x;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_b,r.branch_id,p_action<>'link_search') THEN RAISE EXCEPTION 'registration_access_required' USING ERRCODE='42501';END IF;
 IF p_action='link_search' THEN
 q=btrim(coalesce(p_data->>'search',''));IF length(q) NOT BETWEEN 1 AND 200 THEN RETURN '[]'::jsonb;END IF;
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT d.customer_id id,d.customer_code code,d.name,d.email FROM tailo.customer_details d JOIN tailo.boutique_customers bc ON bc.boutique_id=d.boutique_id AND bc.id=d.customer_id WHERE d.boutique_id=p_b AND d.branch_id=r.branch_id AND bc.status='active' AND bc.user_id IS NULL AND d.consent_recorded AND (d.email='' OR lower(d.email)=lower(r.email)) AND (strpos(lower(d.customer_code),lower(q))>0 OR strpos(lower(d.name),lower(q))>0) ORDER BY d.name LIMIT 20) z);
 END IF;
 IF p_action='sharing' THEN
 share_v=(p_data->>'share')::boolean;
 IF r.state<>'approved' OR share_v IS NULL OR (share_v AND (p_data->>'verified')::boolean IS DISTINCT FROM true) THEN RAISE EXCEPTION 'verification_required' USING ERRCODE='22023';END IF;
 UPDATE tailo.customer_registrations SET share_measurements=share_v,updated_at=now() WHERE boutique_id=p_b AND user_id=x;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_b,a,'customer.measurement_sharing','customer_registration',x,jsonb_build_object('share',share_v));RETURN '{"ok":true}';
 END IF;
 decision_v=p_data->>'decision';
 IF decision_v='revoke' AND r.state='approved' THEN
 UPDATE tailo.boutique_customers SET user_id=NULL WHERE boutique_id=p_b AND id=r.customer_id AND user_id=x;
 UPDATE tailo.customer_registrations SET state='revoked',share_measurements=false,updated_at=now() WHERE boutique_id=p_b AND user_id=x;
 ELSIF decision_v='reject' AND r.state='pending' THEN UPDATE tailo.customer_registrations SET state='rejected',updated_at=now() WHERE boutique_id=p_b AND user_id=x;
 ELSIF decision_v='approve' AND r.state='pending' THEN
 PERFORM tailo.v113_new_allowed(p_b,'customers');
 IF (p_data->>'verified')::boolean IS DISTINCT FROM true THEN RAISE EXCEPTION 'verification_required' USING ERRCODE='22023';END IF;
 cid=(p_data->>'customerId')::uuid;
 IF cid IS NULL THEN
 -- New record via existing registration function. Do not auto-match email/phone.
 IF EXISTS(SELECT 1 FROM tailo.customer_details d WHERE d.boutique_id=p_b AND ((d.email<>'' AND lower(d.email)=lower(r.email)) OR (r.phone<>'' AND d.phone=r.phone))) THEN RAISE EXCEPTION 'existing_customer_check' USING ERRCODE='22023';END IF;
 result=tailo.v104_customers(p_token,p_b,'customer_save',jsonb_build_object('customerId',NULL,'branchId',r.branch_id,'name',r.name,'phone',r.phone,'email',r.email,'address','','consent',true));cid=(result->>'id')::uuid;
 ELSE
 SELECT d.* INTO c FROM tailo.customer_details d JOIN tailo.boutique_customers bc ON bc.boutique_id=d.boutique_id AND bc.id=d.customer_id WHERE d.boutique_id=p_b AND d.customer_id=cid AND d.branch_id=r.branch_id AND bc.status='active' AND bc.user_id IS NULL AND d.consent_recorded AND (d.email='' OR lower(d.email)=lower(r.email));
 IF NOT FOUND THEN RAISE EXCEPTION 'customer_link_conflict' USING ERRCODE='22023';END IF;
 END IF;
 UPDATE tailo.boutique_customers SET user_id=x WHERE boutique_id=p_b AND id=cid AND user_id IS NULL;
 IF NOT FOUND THEN RAISE EXCEPTION 'customer_link_conflict' USING ERRCODE='22023';END IF;
 UPDATE tailo.customer_registrations SET customer_id=cid,state='approved',share_measurements=false,updated_at=now() WHERE boutique_id=p_b AND user_id=x;
 ELSE RAISE EXCEPTION 'registration_state_changed' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_b,a,'customer.registration_'||decision_v,'customer_registration',x,jsonb_build_object('customerId',coalesce(cid,r.customer_id)));
 RETURN '{"ok":true}';
 END IF;
 IF p_action='request_decide' THEN
 x=(p_data->>'id')::uuid;SELECT * INTO req FROM tailo.customer_requests WHERE boutique_id=p_b AND id=x;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_b,req.branch_id,true) OR NOT((req.kind='stitching' AND stitch) OR (req.kind='shop' AND shop_v)) THEN RAISE EXCEPTION 'request_access_required' USING ERRCODE='42501';END IF;
 decision_v=p_data->>'decision';IF req.state='accepted' AND decision_v='accept' THEN RETURN jsonb_build_object('id',req.order_id);END IF;
 IF req.state<>'pending' THEN RAISE EXCEPTION 'request_not_pending' USING ERRCODE='22023';END IF;
 IF decision_v='reject' THEN
 IF length(btrim(coalesce(p_data->>'reason',''))) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'reason_required' USING ERRCODE='22023';END IF;
 UPDATE tailo.customer_requests SET state='rejected',decision=btrim(p_data->>'reason'),updated_at=now() WHERE boutique_id=p_b AND id=x;
 ELSIF decision_v='accept' THEN
 PERFORM tailo.v113_new_allowed(p_b,req.kind);
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_customers bc JOIN tailo.customer_details d ON d.boutique_id=bc.boutique_id AND d.customer_id=bc.id WHERE bc.boutique_id=p_b AND bc.id=req.customer_id AND bc.status='active' AND bc.user_id IS NOT NULL AND d.branch_id=req.branch_id AND d.consent_recorded) THEN RAISE EXCEPTION 'customer_access_required' USING ERRCODE='42501';END IF;
 IF EXISTS(SELECT 1 FROM tailo.shop_orders WHERE boutique_id=p_b AND id=x) OR EXISTS(SELECT 1 FROM tailo.stitching_orders WHERE boutique_id=p_b AND id=x) THEN RAISE EXCEPTION 'order_conflict' USING ERRCODE='22023';END IF;
 IF req.kind='shop' THEN
 result=tailo.v110_shop(p_token,p_b,'order_create',jsonb_build_object('orderId',x,'branchId',req.branch_id,'customerId',req.customer_id,'kind','purchase_request','holdHours',coalesce((p_data->>'holdHours')::int,24),'lines',req.payload->'lines'));
 ELSE
 SELECT * INTO s FROM tailo.stitching_services WHERE boutique_id=p_b AND id=(req.payload->>'serviceId')::uuid AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'service_inactive' USING ERRCODE='22023';END IF;
 IF (tailo.v116_design(p_b,s.id)->>'enabled')::boolean AND p_data->'designConfirmed' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'design_selection_required' USING ERRCODE='22023';END IF;
 price_v=(p_data->>'price')::int;due_v=(p_data->>'due')::date;
 result=tailo.v105_orders(p_token,p_b,'create',jsonb_build_object('orderId',x,'branchId',req.branch_id,'customerId',req.customer_id,'discount',0,'notes',req.notes,
 'items',jsonb_build_array(jsonb_build_object('serviceId',s.id,'familyId',(req.payload->>'familyId')::uuid,'price',price_v,'due',due_v,'fabric','customer','fabricReady',false,'designReady',coalesce(p_data->'designConfirmed','false'::jsonb),'designVersion',p_data->'designVersion','selections',coalesce(p_data->'selections','{}'::jsonb),'design','','notes',''))));
 END IF;
 UPDATE tailo.customer_requests SET state='accepted',order_id=(result->>'id')::uuid,updated_at=now() WHERE boutique_id=p_b AND id=x;
 ELSE RAISE EXCEPTION 'invalid_decision' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_b,a,'customer.request_'||decision_v,'customer_request',x);RETURN '{"ok":true}';
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;

REVOKE ALL ON FUNCTION tailo.v116_design(uuid,uuid),tailo.v116_validate_design(uuid,jsonb,boolean),tailo.v116_design_quote(uuid,uuid,jsonb,integer),tailo.v116_calendar(uuid,uuid),tailo.v116_capacity(uuid,uuid,date,text,int,uuid),tailo.v116_reserve(uuid,uuid,date,text,int,uuid,boolean,text),tailo.v116_expire(uuid,uuid),tailo.v116_tailors(uuid,uuid),tailo.v105_orders_pre112(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('016_advanced_stitching');
COMMIT;
