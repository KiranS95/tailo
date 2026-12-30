BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='005_stitching_orders') THEN RAISE EXCEPTION 'Migration 005 required'; END IF; END $$;
CREATE TABLE tailo.training_students(
 boutique_id uuid NOT NULL, id uuid NOT NULL, branch_id uuid NOT NULL, customer_id uuid,
 code text NOT NULL, name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 200),
 phone text NOT NULL DEFAULT '' CHECK(phone='' OR phone ~ '^\+[1-9][0-9]{7,14}$'), email text NOT NULL DEFAULT '' CHECK(length(email)<=254),
 consent boolean NOT NULL CHECK(consent), active boolean NOT NULL DEFAULT true, created_by uuid NOT NULL REFERENCES tailo.platform_users(id), created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id), UNIQUE(boutique_id,code), UNIQUE(boutique_id,customer_id), UNIQUE(boutique_id,id,branch_id),
 FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id), FOREIGN KEY(boutique_id,customer_id) REFERENCES tailo.customer_details(boutique_id,customer_id)
);
CREATE TABLE tailo.training_courses(
 boutique_id uuid NOT NULL, id uuid NOT NULL, branch_id uuid NOT NULL, code text NOT NULL, created_by uuid NOT NULL REFERENCES tailo.platform_users(id),
 PRIMARY KEY(boutique_id,id), UNIQUE(boutique_id,code), UNIQUE(boutique_id,id,branch_id), FOREIGN KEY(boutique_id,branch_id) REFERENCES tailo.branches(boutique_id,id)
);
CREATE TABLE tailo.training_course_versions(
 boutique_id uuid NOT NULL, id uuid NOT NULL, course_id uuid NOT NULL, version integer NOT NULL CHECK(version>0), status text NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','published','archived')),
 title text NOT NULL CHECK(length(btrim(title)) BETWEEN 1 AND 200), description text NOT NULL DEFAULT '' CHECK(length(description)<=4000),
 mode text NOT NULL CHECK(mode IN ('recorded','offline','live','hybrid')), fee_mode text NOT NULL CHECK(fee_mode IN ('free','once','installments')), fee integer NOT NULL CHECK(fee BETWEEN 0 AND 100000000), installments integer NOT NULL CHECK(installments BETWEEN 1 AND 24),
 access_mode text NOT NULL CHECK(access_mode IN ('lifetime','days','batch')), access_days integer NOT NULL CHECK(access_days BETWEEN 1 AND 3650), payment_gate text NOT NULL CHECK(payment_gate IN ('none','full','current')),
 preview_seconds integer NOT NULL CHECK(preview_seconds IN (0,5,10)), completion_percent integer NOT NULL CHECK(completion_percent BETWEEN 1 AND 100),
 created_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(boutique_id,id), UNIQUE(boutique_id,course_id,version), UNIQUE(boutique_id,course_id,id),
 FOREIGN KEY(boutique_id,course_id) REFERENCES tailo.training_courses(boutique_id,id),
 CHECK((fee_mode='free' AND fee=0 AND installments=1) OR (fee_mode='once' AND fee>0 AND installments=1) OR (fee_mode='installments' AND fee>=installments AND installments>=2)), CHECK(mode<>'recorded' OR access_mode<>'batch')
);
CREATE UNIQUE INDEX training_one_draft ON tailo.training_course_versions(boutique_id,course_id) WHERE status='draft';
CREATE UNIQUE INDEX training_one_published ON tailo.training_course_versions(boutique_id,course_id) WHERE status='published';
CREATE TABLE tailo.training_lessons(
 boutique_id uuid NOT NULL, id uuid NOT NULL, version_id uuid NOT NULL, module_name text NOT NULL CHECK(length(btrim(module_name)) BETWEEN 1 AND 150), title text NOT NULL CHECK(length(btrim(title)) BETWEEN 1 AND 200),
 position integer NOT NULL CHECK(position BETWEEN 1 AND 1000), kind text NOT NULL CHECK(kind IN ('text','video','assignment','assessment')), content text NOT NULL DEFAULT '' CHECK(length(content)<=10000),
 preview_override integer CHECK(preview_override IN (0,5,10)), PRIMARY KEY(boutique_id,id), FOREIGN KEY(boutique_id,version_id) REFERENCES tailo.training_course_versions(boutique_id,id)
);
CREATE TABLE tailo.training_batches(
 boutique_id uuid NOT NULL, id uuid NOT NULL, branch_id uuid NOT NULL, course_id uuid NOT NULL, version_id uuid NOT NULL, name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 150),
 trainer text NOT NULL CHECK(length(trainer)<=150), location text NOT NULL CHECK(length(location)<=500), start_date date NOT NULL, end_date date NOT NULL CHECK(end_date>=start_date), capacity integer NOT NULL CHECK(capacity BETWEEN 1 AND 1000), active boolean NOT NULL DEFAULT true,
 PRIMARY KEY(boutique_id,id), UNIQUE(boutique_id,id,version_id,branch_id), FOREIGN KEY(boutique_id,course_id,branch_id) REFERENCES tailo.training_courses(boutique_id,id,branch_id), FOREIGN KEY(boutique_id,course_id,version_id) REFERENCES tailo.training_course_versions(boutique_id,course_id,id)
);
CREATE TABLE tailo.training_enrollments(
 boutique_id uuid NOT NULL, id uuid NOT NULL, branch_id uuid NOT NULL, student_id uuid NOT NULL, course_id uuid NOT NULL, version_id uuid NOT NULL, batch_id uuid,
 start_date date NOT NULL, end_date date CHECK(end_date IS NULL OR end_date>=start_date), state text NOT NULL DEFAULT 'active' CHECK(state IN ('active','suspended','cancelled')),
 fee integer NOT NULL CHECK(fee>=0), discount integer NOT NULL CHECK(discount>=0), created_by uuid NOT NULL REFERENCES tailo.platform_users(id), created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id), UNIQUE(boutique_id,student_id,version_id), FOREIGN KEY(boutique_id,student_id,branch_id) REFERENCES tailo.training_students(boutique_id,id,branch_id),
 FOREIGN KEY(boutique_id,course_id,branch_id) REFERENCES tailo.training_courses(boutique_id,id,branch_id), FOREIGN KEY(boutique_id,course_id,version_id) REFERENCES tailo.training_course_versions(boutique_id,course_id,id), FOREIGN KEY(boutique_id,batch_id,version_id,branch_id) REFERENCES tailo.training_batches(boutique_id,id,version_id,branch_id)
);
CREATE TABLE tailo.training_installments(
 boutique_id uuid NOT NULL, enrollment_id uuid NOT NULL, installment_no integer NOT NULL CHECK(installment_no>0), due_date date NOT NULL, amount integer NOT NULL CHECK(amount>0),
 PRIMARY KEY(boutique_id,enrollment_id,installment_no), FOREIGN KEY(boutique_id,enrollment_id) REFERENCES tailo.training_enrollments(boutique_id,id)
);
CREATE TABLE tailo.training_payments(
 boutique_id uuid NOT NULL, id uuid NOT NULL, enrollment_id uuid NOT NULL, amount integer NOT NULL CHECK(amount<>0), method text NOT NULL CHECK(method IN ('cash','upi')), reference text NOT NULL CHECK(length(reference)<=200), recorded_at timestamptz NOT NULL DEFAULT now(), actor uuid NOT NULL REFERENCES tailo.platform_users(id),
 PRIMARY KEY(boutique_id,id), FOREIGN KEY(boutique_id,enrollment_id) REFERENCES tailo.training_enrollments(boutique_id,id)
);
CREATE TABLE tailo.training_events(
 boutique_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(), enrollment_id uuid NOT NULL, action text NOT NULL, detail jsonb NOT NULL, actor uuid NOT NULL REFERENCES tailo.platform_users(id), at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id), FOREIGN KEY(boutique_id,enrollment_id) REFERENCES tailo.training_enrollments(boutique_id,id)
);
CREATE TABLE tailo.training_sessions(
 boutique_id uuid NOT NULL, id uuid NOT NULL, batch_id uuid NOT NULL, title text NOT NULL CHECK(length(btrim(title)) BETWEEN 1 AND 200), session_date date NOT NULL,
 PRIMARY KEY(boutique_id,id), UNIQUE(boutique_id,batch_id,id), FOREIGN KEY(boutique_id,batch_id) REFERENCES tailo.training_batches(boutique_id,id)
);
CREATE TABLE tailo.training_attendance(
 boutique_id uuid NOT NULL, session_id uuid NOT NULL, enrollment_id uuid NOT NULL, present boolean NOT NULL, actor uuid NOT NULL REFERENCES tailo.platform_users(id), updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,session_id,enrollment_id), FOREIGN KEY(boutique_id,session_id) REFERENCES tailo.training_sessions(boutique_id,id), FOREIGN KEY(boutique_id,enrollment_id) REFERENCES tailo.training_enrollments(boutique_id,id)
);
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['training_students','training_courses','training_course_versions','training_lessons','training_batches','training_enrollments','training_installments','training_payments','training_events','training_sessions','training_attendance'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t); EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC',t);
END LOOP; END $$;
-- Access policy calculation is authoritative and never grants a student login.
CREATE FUNCTION tailo.v106_access(p_boutique uuid,p_enrollment uuid) RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 WITH x AS (SELECT e.*,v.payment_gate,s.active student_active,b.is_active branch_active,(now() AT TIME ZONE 'Asia/Kolkata')::date today,
 (SELECT coalesce(sum(amount),0) FROM tailo.training_payments p WHERE p.boutique_id=e.boutique_id AND p.enrollment_id=e.id) paid,
 (SELECT coalesce(sum(amount),0) FROM tailo.training_installments i WHERE i.boutique_id=e.boutique_id AND i.enrollment_id=e.id AND i.due_date<=(now() AT TIME ZONE 'Asia/Kolkata')::date) due
 FROM tailo.training_enrollments e JOIN tailo.training_course_versions v ON v.boutique_id=e.boutique_id AND v.id=e.version_id JOIN tailo.training_students s ON s.boutique_id=e.boutique_id AND s.id=e.student_id JOIN tailo.branches b ON b.boutique_id=e.boutique_id AND b.id=e.branch_id WHERE e.boutique_id=p_boutique AND e.id=p_enrollment)
 SELECT jsonb_build_object('paid',paid,'balance',fee-paid,'due',greatest(0,due-paid),'status',CASE WHEN state<>'active' THEN state WHEN NOT student_active OR NOT branch_active THEN 'inactive' WHEN start_date>today THEN 'not_started' WHEN end_date<today THEN 'expired' WHEN payment_gate='full' AND paid<fee THEN 'payment_pending' WHEN payment_gate='current' AND paid<due THEN 'payment_pending' ELSE 'eligible' END) FROM x
$$;
CREATE FUNCTION tailo.v106_training(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; own boolean; bid uuid; sid uuid; cid uuid; vid uuid; lid uuid; eid uuid; batchid uuid; sessid uuid; payid uuid; customerid uuid; c tailo.customer_details%ROWTYPE; st tailo.training_students%ROWTYPE; v tailo.training_course_versions%ROWTYPE; b tailo.training_batches%ROWTYPE; e tailo.training_enrollments%ROWTYPE; sessionrow tailo.training_sessions%ROWTYPE; q text; off int; num int; n int; amt int; discount_v int; total_v int; paid int; start_v date; end_v date; d date; today date:=(now() AT TIME ZONE 'Asia/Kolkata')::date; newstate text; name_v text; phone_v text; email_v text;
BEGIN
 a=tailo.v103_require(p_token,p_boutique);
 PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;
 a=tailo.v103_require(p_token,p_boutique);
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a;
 IF NOT own AND NOT EXISTS(SELECT 1 FROM tailo.membership_roles r JOIN tailo.role_permissions rp ON rp.boutique_id=r.boutique_id AND rp.role_id=r.role_id WHERE r.boutique_id=p_boutique AND r.user_id=a AND rp.permission_code='courses.manage') THEN RAISE EXCEPTION 'course_permission_required' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023'; END IF;
 q=lower(coalesce(p_data->>'search','')); off=coalesce((p_data->>'offset')::int,0);
 IF length(q)>200 OR off NOT BETWEEN 0 AND 1000000 THEN RAISE EXCEPTION 'invalid_search' USING ERRCODE='22023'; END IF;
 IF p_action='setup' THEN
 RETURN jsonb_build_object('owner',own,'branches',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT id,name,is_active FROM tailo.branches WHERE boutique_id=p_boutique AND tailo.v104_branch_allowed(a,p_boutique,id,false) ORDER BY is_default DESC,name) z));
 END IF;
 IF p_action='students' THEN
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT s.id,s.code,coalesce(d.name,s.name) name,coalesce(d.phone,s.phone) phone,coalesce(d.email,s.email) email,s.customer_id,s.branch_id,br.name branch,s.active FROM tailo.training_students s JOIN tailo.branches br ON br.boutique_id=s.boutique_id AND br.id=s.branch_id LEFT JOIN tailo.customer_details d ON d.boutique_id=s.boutique_id AND d.customer_id=s.customer_id AND d.branch_id=s.branch_id WHERE s.boutique_id=p_boutique AND tailo.v104_branch_allowed(a,p_boutique,s.branch_id,false) AND (strpos(lower(coalesce(d.name,s.name)),q)>0 OR strpos(lower(s.code),q)>0 OR strpos(coalesce(d.phone,s.phone),q)>0) ORDER BY coalesce(d.name,s.name),s.id LIMIT 51 OFFSET off) z);
 END IF;
 IF p_action='customers' THEN
 bid=(p_data->>'branchId')::uuid;
 IF NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT d.customer_id id,d.name,d.customer_code code FROM tailo.customer_details d JOIN tailo.boutique_customers bc ON bc.boutique_id=d.boutique_id AND bc.id=d.customer_id WHERE d.boutique_id=p_boutique AND d.branch_id=bid AND bc.status='active' AND d.consent_recorded AND (strpos(lower(d.name),q)>0 OR strpos(lower(d.customer_code),q)>0 OR strpos(d.phone,q)>0) ORDER BY d.name LIMIT 50) z);
 END IF;
 IF p_action='student_save' THEN
 sid=(p_data->>'studentId')::uuid;bid=(p_data->>'branchId')::uuid;customerid=(p_data->>'customerId')::uuid;
 IF sid IS NULL OR NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 IF p_data->'consent' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'consent_required' USING ERRCODE='22023'; END IF;
 SELECT * INTO st FROM tailo.training_students WHERE boutique_id=p_boutique AND id=sid;
 IF FOUND AND (st.branch_id<>bid OR st.customer_id IS DISTINCT FROM customerid) THEN RAISE EXCEPTION 'student_access_required' USING ERRCODE='42501'; END IF;
 IF customerid IS NOT NULL THEN
 SELECT * INTO c FROM tailo.customer_details d WHERE d.boutique_id=p_boutique AND d.customer_id=customerid AND d.branch_id=bid AND d.consent_recorded AND EXISTS(SELECT 1 FROM tailo.boutique_customers bc WHERE bc.boutique_id=d.boutique_id AND bc.id=d.customer_id AND bc.status='active');
 IF NOT FOUND THEN RAISE EXCEPTION 'customer_access_required' USING ERRCODE='42501'; END IF;
 name_v=c.name;phone_v='';email_v='';
 ELSE name_v=trim(p_data->>'name');phone_v=coalesce(p_data->>'phone','');email_v=lower(trim(coalesce(p_data->>'email',''))); END IF;
 INSERT INTO tailo.training_students(boutique_id,id,branch_id,customer_id,code,name,phone,email,consent,created_by) VALUES(p_boutique,sid,bid,customerid,'S-'||upper(left(replace(sid::text,'-',''),12)),name_v,phone_v,email_v,true,a)
 ON CONFLICT(boutique_id,id) DO UPDATE SET name=excluded.name,phone=excluded.phone,email=excluded.email;
 RETURN jsonb_build_object('id',sid);
 END IF;
 IF p_action='student_status' THEN
 sid=(p_data->>'studentId')::uuid;
 SELECT * INTO st FROM tailo.training_students WHERE boutique_id=p_boutique AND id=sid;
 IF NOT own OR NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_boutique,st.branch_id,true) THEN RAISE EXCEPTION 'student_access_required' USING ERRCODE='42501'; END IF;
 UPDATE tailo.training_students SET active=(p_data->>'active')::boolean WHERE boutique_id=p_boutique AND id=sid; RETURN '{"ok":true}';
 END IF;
 IF p_action='courses' THEN
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT v0.*,c.branch_id,c.code,br.name branch FROM tailo.training_course_versions v0 JOIN tailo.training_courses c ON c.boutique_id=v0.boutique_id AND c.id=v0.course_id JOIN tailo.branches br ON br.boutique_id=c.boutique_id AND br.id=c.branch_id WHERE v0.boutique_id=p_boutique AND tailo.v104_branch_allowed(a,p_boutique,c.branch_id,false) AND (strpos(lower(v0.title),q)>0 OR strpos(lower(c.code),q)>0) ORDER BY v0.created_at DESC,v0.id LIMIT 51 OFFSET off) z);
 END IF;
 IF p_action='course_create' THEN
 cid=(p_data->>'courseId')::uuid;vid=(p_data->>'versionId')::uuid;bid=(p_data->>'branchId')::uuid;
 IF NOT own OR cid IS NULL OR vid IS NULL OR NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 INSERT INTO tailo.training_courses VALUES(p_boutique,cid,bid,'CR-'||upper(left(replace(cid::text,'-',''),12)),a);
 INSERT INTO tailo.training_course_versions(boutique_id,id,course_id,version,title,description,mode,fee_mode,fee,installments,access_mode,access_days,payment_gate,preview_seconds,completion_percent)
 VALUES(p_boutique,vid,cid,1,trim(p_data->>'title'),'','recorded','free',0,1,'lifetime',90,'none',5,90);
 RETURN jsonb_build_object('id',vid);
 END IF;
 IF p_action IN ('course_detail','course_save','course_publish','course_archive','course_revise','lesson_save','lesson_delete','batch_create','batch_list','eligible_students') THEN
 vid=(p_data->>'versionId')::uuid;
 SELECT * INTO v FROM tailo.training_course_versions WHERE boutique_id=p_boutique AND id=vid;
 IF NOT FOUND THEN RAISE EXCEPTION 'course_access_required' USING ERRCODE='42501'; END IF;
 SELECT branch_id INTO bid FROM tailo.training_courses WHERE boutique_id=p_boutique AND id=v.course_id;
 IF NOT tailo.v104_branch_allowed(a,p_boutique,bid,p_action NOT IN ('course_detail','batch_list','eligible_students')) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501'; END IF;
 IF p_action='course_detail' THEN
 RETURN jsonb_build_object('course',to_jsonb(v),'branchId',bid,'lessons',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT * FROM tailo.training_lessons WHERE boutique_id=p_boutique AND version_id=vid ORDER BY position,id) z));
 END IF;
 IF p_action='batch_list' THEN
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT b0.*,(SELECT count(*) FROM tailo.training_enrollments en WHERE en.boutique_id=b0.boutique_id AND en.batch_id=b0.id AND en.state<>'cancelled') enrolled FROM tailo.training_batches b0 WHERE b0.boutique_id=p_boutique AND b0.version_id=vid ORDER BY b0.start_date,b0.id) z);
 END IF;
 IF p_action='eligible_students' THEN
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT s.id,s.code,coalesce(d.name,s.name) name FROM tailo.training_students s LEFT JOIN tailo.customer_details d ON d.boutique_id=s.boutique_id AND d.customer_id=s.customer_id AND d.branch_id=s.branch_id WHERE s.boutique_id=p_boutique AND s.branch_id=bid AND s.active AND (strpos(lower(coalesce(d.name,s.name)),q)>0 OR strpos(lower(s.code),q)>0) AND NOT EXISTS(SELECT 1 FROM tailo.training_enrollments en WHERE en.boutique_id=p_boutique AND en.student_id=s.id AND en.version_id=vid) ORDER BY name,s.id LIMIT 50) z);
 END IF;
 IF p_action='batch_create' THEN
 IF v.status<>'published' OR v.mode='recorded' THEN RAISE EXCEPTION 'batch_not_allowed' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.training_batches(boutique_id,id,branch_id,course_id,version_id,name,trainer,location,start_date,end_date,capacity) VALUES(p_boutique,(p_data->>'batchId')::uuid,bid,v.course_id,vid,trim(p_data->>'name'),coalesce(p_data->>'trainer',''),coalesce(p_data->>'location',''),(p_data->>'startDate')::date,(p_data->>'endDate')::date,(p_data->>'capacity')::int);
 RETURN '{"ok":true}';
 END IF;
 IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
 IF p_action='course_revise' THEN
 IF v.status='draft' THEN RAISE EXCEPTION 'draft_exists' USING ERRCODE='22023'; END IF;
 SELECT max(version)+1 INTO num FROM tailo.training_course_versions WHERE boutique_id=p_boutique AND course_id=v.course_id;
 cid=(p_data->>'newVersionId')::uuid;
 INSERT INTO tailo.training_course_versions(boutique_id,id,course_id,version,title,description,mode,fee_mode,fee,installments,access_mode,access_days,payment_gate,preview_seconds,completion_percent)
 VALUES(p_boutique,cid,v.course_id,num,v.title,v.description,v.mode,v.fee_mode,v.fee,v.installments,v.access_mode,v.access_days,v.payment_gate,v.preview_seconds,v.completion_percent);
 INSERT INTO tailo.training_lessons(boutique_id,id,version_id,module_name,title,position,kind,content,preview_override)
 SELECT boutique_id,gen_random_uuid(),cid,module_name,title,position,kind,content,preview_override FROM tailo.training_lessons WHERE boutique_id=p_boutique AND version_id=vid;
 RETURN jsonb_build_object('id',cid);
 END IF;
 IF p_action='course_archive' THEN
 IF v.status<>'published' THEN RAISE EXCEPTION 'invalid_course_status' USING ERRCODE='22023'; END IF;
 UPDATE tailo.training_course_versions SET status='archived' WHERE boutique_id=p_boutique AND id=vid; RETURN '{"ok":true}';
 END IF;
 IF v.status<>'draft' THEN RAISE EXCEPTION 'published_immutable' USING ERRCODE='22023'; END IF;
 IF p_action='course_save' THEN
 UPDATE tailo.training_course_versions SET title=trim(p_data->>'title'),description=coalesce(p_data->>'description',''),mode=p_data->>'mode',fee_mode=p_data->>'feeMode',fee=(p_data->>'fee')::int,installments=(p_data->>'installments')::int,access_mode=p_data->>'accessMode',access_days=(p_data->>'accessDays')::int,payment_gate=p_data->>'paymentGate',preview_seconds=(p_data->>'previewSeconds')::int,completion_percent=(p_data->>'completionPercent')::int WHERE boutique_id=p_boutique AND id=vid;
 RETURN '{"ok":true}';
 END IF;
 IF p_action='lesson_save' THEN
 lid=(p_data->>'lessonId')::uuid;
 IF EXISTS(SELECT 1 FROM tailo.training_lessons WHERE boutique_id=p_boutique AND id=lid AND version_id<>vid) THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501'; END IF;
 INSERT INTO tailo.training_lessons(boutique_id,id,version_id,module_name,title,position,kind,content,preview_override)
 VALUES(p_boutique,lid,vid,trim(p_data->>'moduleName'),trim(p_data->>'title'),(p_data->>'position')::int,p_data->>'kind',coalesce(p_data->>'content',''),(p_data->>'previewOverride')::int)
 ON CONFLICT(boutique_id,id) DO UPDATE SET module_name=excluded.module_name,title=excluded.title,position=excluded.position,kind=excluded.kind,content=excluded.content,preview_override=excluded.preview_override;
 RETURN '{"ok":true}';
 END IF;
 IF p_action='lesson_delete' THEN DELETE FROM tailo.training_lessons WHERE boutique_id=p_boutique AND version_id=vid AND id=(p_data->>'lessonId')::uuid; RETURN '{"ok":true}'; END IF;
 IF p_action='course_publish' THEN
 IF NOT EXISTS(SELECT 1 FROM tailo.training_lessons WHERE boutique_id=p_boutique AND version_id=vid) THEN RAISE EXCEPTION 'lesson_required' USING ERRCODE='22023'; END IF;
 -- Video metadata may be planned, but cannot be published until private delivery is provisioned.
 IF EXISTS(SELECT 1 FROM tailo.training_lessons WHERE boutique_id=p_boutique AND version_id=vid AND kind='video') THEN RAISE EXCEPTION 'video_not_configured' USING ERRCODE='22023'; END IF;
 UPDATE tailo.training_course_versions SET status='archived' WHERE boutique_id=p_boutique AND course_id=v.course_id AND status='published';
 UPDATE tailo.training_course_versions SET status='published' WHERE boutique_id=p_boutique AND id=vid; RETURN '{"ok":true}';
 END IF;
 END IF;
 IF p_action='enrollments' THEN
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT en.id,en.start_date,en.end_date,en.state,en.fee,en.discount,en.student_id,en.version_id,coalesce(d.name,s.name) student,s.code,cv.title,cv.version,br.name branch,tailo.v106_access(p_boutique,en.id) access FROM tailo.training_enrollments en JOIN tailo.training_students s ON s.boutique_id=en.boutique_id AND s.id=en.student_id LEFT JOIN tailo.customer_details d ON d.boutique_id=s.boutique_id AND d.customer_id=s.customer_id AND d.branch_id=s.branch_id JOIN tailo.training_course_versions cv ON cv.boutique_id=en.boutique_id AND cv.id=en.version_id JOIN tailo.branches br ON br.boutique_id=en.boutique_id AND br.id=en.branch_id WHERE en.boutique_id=p_boutique AND tailo.v104_branch_allowed(a,p_boutique,en.branch_id,false) AND (strpos(lower(coalesce(d.name,s.name)),q)>0 OR strpos(lower(cv.title),q)>0 OR strpos(lower(s.code),q)>0) ORDER BY en.created_at DESC,en.id LIMIT 51 OFFSET off) z);
 END IF;
 IF p_action='enroll' THEN
 eid=(p_data->>'enrollmentId')::uuid;sid=(p_data->>'studentId')::uuid;vid=(p_data->>'versionId')::uuid;batchid=(p_data->>'batchId')::uuid;
 SELECT * INTO st FROM tailo.training_students WHERE boutique_id=p_boutique AND id=sid AND active;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_boutique,st.branch_id,true) THEN RAISE EXCEPTION 'student_access_required' USING ERRCODE='42501'; END IF;
 SELECT * INTO e FROM tailo.training_enrollments WHERE boutique_id=p_boutique AND id=eid;
 IF FOUND THEN IF e.student_id<>sid OR e.version_id<>vid THEN RAISE EXCEPTION 'enrollment_conflict' USING ERRCODE='22023'; END IF; RETURN jsonb_build_object('id',eid); END IF;
 SELECT * INTO v FROM tailo.training_course_versions cv WHERE cv.boutique_id=p_boutique AND cv.id=vid AND cv.status='published' AND EXISTS(SELECT 1 FROM tailo.training_courses co WHERE co.boutique_id=cv.boutique_id AND co.id=cv.course_id AND co.branch_id=st.branch_id);
 IF NOT FOUND THEN RAISE EXCEPTION 'course_access_required' USING ERRCODE='42501'; END IF;
 start_v=(p_data->>'startDate')::date; IF start_v IS NULL THEN RAISE EXCEPTION 'invalid_access_date' USING ERRCODE='22023'; END IF;
 IF v.mode<>'recorded' THEN
 SELECT * INTO b FROM tailo.training_batches WHERE boutique_id=p_boutique AND id=batchid AND version_id=vid AND branch_id=st.branch_id AND active;
 IF NOT FOUND OR b.end_date<today OR start_v<b.start_date OR start_v>b.end_date THEN RAISE EXCEPTION 'invalid_batch' USING ERRCODE='22023'; END IF;
 IF (SELECT count(*) FROM tailo.training_enrollments WHERE boutique_id=p_boutique AND batch_id=batchid AND state<>'cancelled')>=b.capacity THEN RAISE EXCEPTION 'batch_full' USING ERRCODE='22023'; END IF;
 ELSIF batchid IS NOT NULL THEN RAISE EXCEPTION 'invalid_batch' USING ERRCODE='22023'; END IF;
 end_v=CASE v.access_mode WHEN 'lifetime' THEN NULL WHEN 'days' THEN start_v+v.access_days-1 ELSE b.end_date END;
 discount_v=coalesce((p_data->>'discount')::int,0); IF discount_v<0 OR discount_v>v.fee OR (discount_v>0 AND NOT own) THEN RAISE EXCEPTION 'invalid_discount' USING ERRCODE='22023'; END IF;
 total_v=v.fee-discount_v;
 IF (p_data->>'expectedFee')::int IS DISTINCT FROM v.fee THEN RAISE EXCEPTION 'fee_changed' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.training_enrollments(boutique_id,id,branch_id,student_id,course_id,version_id,batch_id,start_date,end_date,fee,discount,created_by) VALUES(p_boutique,eid,st.branch_id,sid,v.course_id,vid,batchid,start_v,end_v,total_v,discount_v,a);
 IF total_v>0 THEN
 n=least(v.installments,total_v);
 FOR num IN 1..n LOOP
 INSERT INTO tailo.training_installments VALUES(p_boutique,eid,num,(start_v+make_interval(months=>num-1))::date,total_v/n+CASE WHEN num<=total_v%n THEN 1 ELSE 0 END);
 END LOOP; END IF;
 INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(p_boutique,eid,'enrolled',jsonb_build_object('fee',total_v,'discount',discount_v),a);
 RETURN jsonb_build_object('id',eid);
 END IF;
 IF p_action IN ('sessions','session_create','attendance_list','attendance_save') THEN
 batchid=(p_data->>'batchId')::uuid;
 SELECT * INTO b FROM tailo.training_batches WHERE boutique_id=p_boutique AND id=batchid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_boutique,b.branch_id,p_action IN ('session_create','attendance_save')) THEN RAISE EXCEPTION 'batch_access_required' USING ERRCODE='42501'; END IF;
 IF p_action='sessions' THEN RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT * FROM tailo.training_sessions WHERE boutique_id=p_boutique AND batch_id=batchid ORDER BY session_date,id) z); END IF;
 sessid=(p_data->>'sessionId')::uuid;
 IF p_action='session_create' THEN
 d=(p_data->>'date')::date;IF d IS NULL OR d<b.start_date OR d>b.end_date THEN RAISE EXCEPTION 'invalid_session_date' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.training_sessions VALUES(p_boutique,sessid,batchid,trim(p_data->>'title'),d);RETURN '{"ok":true}';
 END IF;
 SELECT * INTO sessionrow FROM tailo.training_sessions WHERE boutique_id=p_boutique AND id=sessid AND batch_id=batchid;
 IF NOT FOUND THEN RAISE EXCEPTION 'session_access_required' USING ERRCODE='42501'; END IF;
 IF p_action='attendance_list' THEN
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT en.id,coalesce(d0.name,s.name) name,s.code,att.present FROM tailo.training_enrollments en JOIN tailo.training_students s ON s.boutique_id=en.boutique_id AND s.id=en.student_id LEFT JOIN tailo.customer_details d0 ON d0.boutique_id=s.boutique_id AND d0.customer_id=s.customer_id AND d0.branch_id=s.branch_id LEFT JOIN tailo.training_attendance att ON att.boutique_id=en.boutique_id AND att.enrollment_id=en.id AND att.session_id=sessid WHERE en.boutique_id=p_boutique AND en.batch_id=batchid AND en.start_date<=sessionrow.session_date AND (en.end_date IS NULL OR en.end_date>=sessionrow.session_date) AND (en.state='active' OR att.present IS NOT NULL) ORDER BY name,en.id) z);
 END IF;
 eid=(p_data->>'enrollmentId')::uuid;
 IF sessionrow.session_date>today OR NOT EXISTS(SELECT 1 FROM tailo.training_enrollments WHERE boutique_id=p_boutique AND id=eid AND batch_id=batchid AND state='active' AND EXISTS(SELECT 1 FROM tailo.training_students st0 WHERE st0.boutique_id=p_boutique AND st0.id=training_enrollments.student_id AND st0.active) AND start_date<=sessionrow.session_date AND (end_date IS NULL OR end_date>=sessionrow.session_date)) THEN RAISE EXCEPTION 'attendance_not_allowed' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.training_attendance VALUES(p_boutique,sessid,eid,(p_data->>'present')::boolean,a,now()) ON CONFLICT(boutique_id,session_id,enrollment_id) DO UPDATE SET present=excluded.present,actor=a,updated_at=now();
 INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(p_boutique,eid,'attendance',jsonb_build_object('sessionId',sessid,'present',p_data->'present'),a); RETURN '{"ok":true}';
 END IF;
 eid=(p_data->>'enrollmentId')::uuid;
 SELECT * INTO e FROM tailo.training_enrollments WHERE boutique_id=p_boutique AND id=eid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_boutique,e.branch_id,p_action<>'enrollment_detail') THEN RAISE EXCEPTION 'enrollment_access_required' USING ERRCODE='42501'; END IF;
 SELECT coalesce(sum(amount),0) INTO paid FROM tailo.training_payments WHERE boutique_id=p_boutique AND enrollment_id=eid;
 IF p_action='enrollment_detail' THEN
 RETURN jsonb_build_object('enrollment',to_jsonb(e),'access',tailo.v106_access(p_boutique,eid),'course',(SELECT title FROM tailo.training_course_versions WHERE boutique_id=p_boutique AND id=e.version_id),'student',(SELECT coalesce(d.name,s.name) FROM tailo.training_students s LEFT JOIN tailo.customer_details d ON d.boutique_id=s.boutique_id AND d.customer_id=s.customer_id AND d.branch_id=s.branch_id WHERE s.boutique_id=p_boutique AND s.id=e.student_id),
 'installments',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT i.installment_no,i.due_date,i.amount,least(i.amount,greatest(0,paid-coalesce((SELECT sum(j.amount) FROM tailo.training_installments j WHERE j.boutique_id=i.boutique_id AND j.enrollment_id=i.enrollment_id AND j.installment_no<i.installment_no),0))) allocated FROM tailo.training_installments i WHERE i.boutique_id=p_boutique AND i.enrollment_id=eid ORDER BY installment_no) z),
 'payments',CASE WHEN own THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT amount,method,reference,recorded_at FROM tailo.training_payments WHERE boutique_id=p_boutique AND enrollment_id=eid ORDER BY recorded_at) z) ELSE '[]'::jsonb END,
 'events',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT action,detail,at FROM tailo.training_events WHERE boutique_id=p_boutique AND enrollment_id=eid AND (own OR action NOT IN ('payment','refund')) ORDER BY at DESC LIMIT 100) z));
 END IF;
 IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
 IF p_action='payment' THEN
 payid=(p_data->>'paymentId')::uuid;amt=(p_data->>'amount')::int;
 IF EXISTS(SELECT 1 FROM tailo.training_payments WHERE boutique_id=p_boutique AND id=payid AND enrollment_id=eid AND amount=amt AND method=p_data->>'method' AND reference=coalesce(p_data->>'reference','')) THEN RETURN '{"ok":true}'; END IF;
 IF e.state='cancelled' OR amt IS NULL OR amt=0 OR paid::bigint+amt NOT BETWEEN 0 AND e.fee OR ((amt<0 OR p_data->>'method'='upi') AND length(trim(coalesce(p_data->>'reference','')))=0) THEN RAISE EXCEPTION 'invalid_payment' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.training_payments VALUES(p_boutique,payid,eid,amt,p_data->>'method',coalesce(p_data->>'reference',''),now(),a);
 INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(p_boutique,eid,CASE WHEN amt>0 THEN 'payment' ELSE 'refund' END,jsonb_build_object('amount',amt),a); RETURN '{"ok":true}';
 END IF;
 IF p_action='extend' THEN
 end_v=(p_data->>'endDate')::date;
 IF e.state='cancelled' OR e.end_date IS NULL OR end_v IS NULL OR end_v<=e.end_date OR end_v<today OR length(trim(coalesce(p_data->>'reason',''))) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'invalid_extension' USING ERRCODE='22023'; END IF;
 UPDATE tailo.training_enrollments SET end_date=end_v WHERE boutique_id=p_boutique AND id=eid;
 INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(p_boutique,eid,'extended',jsonb_build_object('from',e.end_date,'to',end_v,'reason',p_data->>'reason'),a);RETURN '{"ok":true}';
 END IF;
 IF p_action='enrollment_status' THEN
 newstate=p_data->>'state'; IF e.state='cancelled' OR newstate NOT IN ('active','suspended','cancelled') OR (newstate='cancelled' AND paid<>0) OR length(trim(coalesce(p_data->>'reason',''))) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'invalid_enrollment_status' USING ERRCODE='22023'; END IF;
 UPDATE tailo.training_enrollments SET state=newstate WHERE boutique_id=p_boutique AND id=eid;
 INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(p_boutique,eid,'status',jsonb_build_object('from',e.state,'to',newstate,'reason',p_data->>'reason'),a); RETURN '{"ok":true}';
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
DO $$ DECLARE f record; BEGIN FOR f IN SELECT p.oid::regprocedure signature FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='tailo' AND p.proname LIKE 'v106_%' LOOP EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC',f.signature); END LOOP; END $$;
GRANT EXECUTE ON FUNCTION tailo.v106_training(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('006_courses_students');
COMMIT;
