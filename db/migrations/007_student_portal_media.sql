BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='006_courses_students') THEN RAISE EXCEPTION 'Migration 006 required'; END IF; END $$;
ALTER TABLE tailo.training_enrollments ADD UNIQUE(id);
ALTER TABLE tailo.training_course_versions ADD UNIQUE(id);
CREATE TABLE tailo.learner_google_identity(
 user_id uuid PRIMARY KEY REFERENCES tailo.platform_users(id), google_sub text NOT NULL UNIQUE CHECK(length(google_sub) BETWEEN 1 AND 255), email text NOT NULL UNIQUE CHECK(length(email) BETWEEN 3 AND 254)
);
CREATE TABLE tailo.learner_access(
 boutique_id uuid NOT NULL, student_id uuid NOT NULL, email text NOT NULL CHECK(length(email) BETWEEN 3 AND 254), user_id uuid REFERENCES tailo.learner_google_identity(user_id),
 state text NOT NULL CHECK(state IN ('pending','accepted','revoked')), expires_at timestamptz NOT NULL, updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,student_id), FOREIGN KEY(boutique_id,student_id) REFERENCES tailo.training_students(boutique_id,id),
 CHECK(state<>'accepted' OR user_id IS NOT NULL)
);
CREATE INDEX learner_access_user ON tailo.learner_access(user_id);
CREATE TABLE tailo.learner_oauth(
 state_hash text PRIMARY KEY CHECK(state_hash~'^[0-9a-f]{64}$'), browser_hash text NOT NULL CHECK(browser_hash~'^[0-9a-f]{64}$'), verifier text NOT NULL, nonce text NOT NULL, expires_at timestamptz NOT NULL
);
CREATE TABLE tailo.learner_sessions(
 token_hash text PRIMARY KEY CHECK(token_hash~'^[0-9a-f]{64}$'), user_id uuid NOT NULL REFERENCES tailo.learner_google_identity(user_id), expires_at timestamptz NOT NULL
);
CREATE TABLE tailo.learning_visibility(
 boutique_id uuid NOT NULL, version_id uuid NOT NULL, visible boolean NOT NULL, PRIMARY KEY(boutique_id,version_id), FOREIGN KEY(boutique_id,version_id) REFERENCES tailo.training_course_versions(boutique_id,id)
);
-- Platform operator may set the pilot quota per tenant in Neon. No runtime role may change it.
CREATE TABLE tailo.learning_storage_quota(
 boutique_id uuid PRIMARY KEY REFERENCES tailo.boutiques(id), max_bytes bigint NOT NULL CHECK(max_bytes BETWEEN 0 AND 107374182400)
);
CREATE TABLE tailo.learning_media(
 boutique_id uuid NOT NULL, lesson_id uuid NOT NULL, kind text NOT NULL CHECK(kind IN ('full','preview')), id uuid NOT NULL UNIQUE, object_key text NOT NULL UNIQUE,
 bytes integer NOT NULL CHECK(bytes BETWEEN 1 AND 26214400), duration_ms integer NOT NULL CHECK(duration_ms BETWEEN 1 AND 14400000), state text NOT NULL CHECK(state IN ('pending','ready')), created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,lesson_id,kind), FOREIGN KEY(boutique_id,lesson_id) REFERENCES tailo.training_lessons(boutique_id,id)
);
CREATE TABLE tailo.learning_progress(
 boutique_id uuid NOT NULL,enrollment_id uuid NOT NULL, lesson_id uuid NOT NULL, watched int4multirange NOT NULL DEFAULT '{}'::int4multirange, resume_second integer NOT NULL DEFAULT 0 CHECK(resume_second>=0),
 completed boolean NOT NULL DEFAULT false, updated_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(boutique_id,enrollment_id,lesson_id), FOREIGN KEY(boutique_id,enrollment_id) REFERENCES tailo.training_enrollments(boutique_id,id), FOREIGN KEY(boutique_id,lesson_id) REFERENCES tailo.training_lessons(boutique_id,id)
);
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['learner_google_identity','learner_access','learner_oauth','learner_sessions','learning_visibility','learning_storage_quota','learning_media','learning_progress'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC',t);
END LOOP; END $$;
CREATE FUNCTION tailo.v107_oauth_start(p_state text,p_browser text,p_verifier text,p_nonce text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
BEGIN
 PERFORM pg_advisory_xact_lock(107001);DELETE FROM tailo.learner_oauth WHERE expires_at<=clock_timestamp();
 IF (SELECT count(*) FROM tailo.learner_oauth)>=500 THEN RAISE EXCEPTION 'Too many pending sign-ins' USING ERRCODE='53300';END IF;
 INSERT INTO tailo.learner_oauth VALUES(p_state,p_browser,p_verifier,p_nonce,clock_timestamp()+interval '10 minutes');
END $$;
CREATE FUNCTION tailo.v107_oauth_consume(p_state text,p_browser text) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE result jsonb;BEGIN DELETE FROM tailo.learner_oauth WHERE state_hash=p_state AND browser_hash=p_browser AND expires_at>clock_timestamp() RETURNING jsonb_build_object('verifier',verifier,'nonce',nonce) INTO result;RETURN result;END $$;
CREATE FUNCTION tailo.v107_begin(p_sub text,p_email text,p_name text,p_token text) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid; n int;BEGIN
 PERFORM pg_advisory_xact_lock(107002);
 -- Resolve one stable subject across all existing login types; never match only on email.
 IF EXISTS(SELECT 1 FROM tailo.admin_identity WHERE (google_sub=p_sub AND google_email<>lower(p_email)) OR (google_email=lower(p_email) AND google_sub<>p_sub))
 OR EXISTS(SELECT 1 FROM tailo.boutique_identity WHERE (google_sub=p_sub AND email<>lower(p_email)) OR (email=lower(p_email) AND google_sub<>p_sub))
 OR EXISTS(SELECT 1 FROM tailo.learner_google_identity WHERE (google_sub=p_sub AND email<>lower(p_email)) OR (email=lower(p_email) AND google_sub<>p_sub)) THEN RETURN false;END IF;
 SELECT count(DISTINCT user_id) INTO n FROM (SELECT user_id FROM tailo.admin_identity WHERE google_sub=p_sub UNION SELECT user_id FROM tailo.boutique_identity WHERE google_sub=p_sub UNION SELECT user_id FROM tailo.learner_google_identity WHERE google_sub=p_sub) z;
 IF n>1 THEN RETURN false;END IF;
 SELECT user_id INTO u FROM (SELECT user_id FROM tailo.admin_identity WHERE google_sub=p_sub UNION SELECT user_id FROM tailo.boutique_identity WHERE google_sub=p_sub UNION SELECT user_id FROM tailo.learner_google_identity WHERE google_sub=p_sub) z LIMIT 1;
 IF NOT EXISTS(SELECT 1 FROM tailo.learner_access i JOIN tailo.training_students s ON s.boutique_id=i.boutique_id AND s.id=i.student_id JOIN tailo.boutiques b ON b.id=i.boutique_id JOIN tailo.branches br ON br.boutique_id=s.boutique_id AND br.id=s.branch_id WHERE i.email=lower(p_email) AND s.active AND b.status='active' AND br.is_active AND ((i.state='accepted' AND i.user_id=u) OR (i.state='pending' AND i.expires_at>clock_timestamp()))) THEN RETURN false;END IF;
 IF u IS NULL THEN INSERT INTO tailo.platform_users(display_name) VALUES(left(p_name,200)) RETURNING id INTO u;END IF;
 IF NOT EXISTS(SELECT 1 FROM tailo.platform_users WHERE id=u AND status='active') THEN RETURN false;END IF;
 INSERT INTO tailo.learner_google_identity VALUES(u,p_sub,lower(p_email)) ON CONFLICT(user_id) DO NOTHING;
 UPDATE tailo.learner_access i SET state='accepted',user_id=u,updated_at=now() FROM tailo.training_students s,tailo.boutiques b,tailo.branches br WHERE i.email=lower(p_email) AND i.state='pending' AND i.expires_at>clock_timestamp() AND s.boutique_id=i.boutique_id AND s.id=i.student_id AND s.active AND b.id=i.boutique_id AND b.status='active' AND br.boutique_id=s.boutique_id AND br.id=s.branch_id AND br.is_active;
 DELETE FROM tailo.learner_sessions WHERE expires_at<=clock_timestamp();
 INSERT INTO tailo.learner_sessions VALUES(p_token,u,clock_timestamp()+interval '8 hours');RETURN true;
END $$;
CREATE FUNCTION tailo.v107_logout(p_token text) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$ DELETE FROM tailo.learner_sessions WHERE token_hash=p_token $$;
CREATE FUNCTION tailo.v107_user(p_token text) RETURNS uuid LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT s.user_id FROM tailo.learner_sessions s JOIN tailo.platform_users u ON u.id=s.user_id WHERE s.token_hash=p_token AND s.expires_at>clock_timestamp() AND u.status='active'
$$;
CREATE FUNCTION tailo.v107_manage(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; sid uuid; vid uuid; lid uuid; bid uuid; kind_v text; key_v text; mediaid uuid; m tailo.learning_media%ROWTYPE; student tailo.training_students%ROWTYPE; v tailo.training_course_versions%ROWTYPE; l tailo.training_lessons%ROWTYPE; bytes_v int; dur int; preview int; quota bigint; used bigint; mail text;
BEGIN
 a=tailo.v103_require(p_token,p_boutique);PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;a=tailo.v103_require(p_token,p_boutique);
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a AND membership_type='owner' AND status='active') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501'; END IF;
 IF p_action IN ('student_access','invite','revoke') THEN
 PERFORM pg_advisory_xact_lock(107002);
 sid=(p_data->>'studentId')::uuid;SELECT * INTO student FROM tailo.training_students WHERE boutique_id=p_boutique AND id=sid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_boutique,student.branch_id,p_action<>'student_access') THEN RAISE EXCEPTION 'student_access_required' USING ERRCODE='42501'; END IF;
 IF p_action='student_access' THEN RETURN coalesce((SELECT jsonb_build_object('email',email,'state',CASE WHEN state='pending' AND expires_at<=clock_timestamp() THEN 'expired' ELSE state END,'expiresAt',expires_at) FROM tailo.learner_access WHERE boutique_id=p_boutique AND student_id=sid),'{"state":"none"}'::jsonb);END IF;
 IF p_action='revoke' THEN UPDATE tailo.learner_access SET state='revoked',updated_at=now() WHERE boutique_id=p_boutique AND student_id=sid;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_boutique,a,'learner.revoked','student',sid);RETURN '{"ok":true}';END IF;
 mail=lower(trim(p_data->>'email'));IF NOT student.active OR mail IS NULL OR length(mail)>254 OR mail!~'^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' THEN RAISE EXCEPTION 'invalid_invite' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.learner_access WHERE boutique_id=p_boutique AND student_id=sid AND state='accepted') THEN RAISE EXCEPTION 'revoke_first' USING ERRCODE='22023'; END IF;
 INSERT INTO tailo.learner_access VALUES(p_boutique,sid,mail,NULL,'pending',now()+interval '7 days',now()) ON CONFLICT(boutique_id,student_id) DO UPDATE SET email=excluded.email,user_id=NULL,state='pending',expires_at=excluded.expires_at,updated_at=now();
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_boutique,a,'learner.invited','student',sid);RETURN '{"ok":true}';
 END IF;
 IF p_action IN ('catalog_visibility','catalog_set','media_list') THEN
 vid=(p_data->>'versionId')::uuid;
 SELECT * INTO v FROM tailo.training_course_versions WHERE boutique_id=p_boutique AND id=vid;
 IF NOT FOUND THEN RAISE EXCEPTION 'course_access_required' USING ERRCODE='42501';END IF;
 SELECT branch_id INTO bid FROM tailo.training_courses WHERE boutique_id=p_boutique AND id=v.course_id;
 IF NOT tailo.v104_branch_allowed(a,p_boutique,bid,p_action='catalog_set') THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
 IF p_action='catalog_set' THEN
 IF v.status<>'published' OR jsonb_typeof(p_data->'visible') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'published_required' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.learning_visibility VALUES(p_boutique,vid,(p_data->>'visible')::boolean) ON CONFLICT(boutique_id,version_id) DO UPDATE SET visible=excluded.visible;RETURN '{"ok":true}';END IF;
 RETURN jsonb_build_object('visible',coalesce((SELECT visible FROM tailo.learning_visibility WHERE boutique_id=p_boutique AND version_id=vid),false),'quota',coalesce((SELECT max_bytes FROM tailo.learning_storage_quota WHERE boutique_id=p_boutique),262144000),'used',coalesce((SELECT sum(bytes) FROM tailo.learning_media WHERE boutique_id=p_boutique),0),
 'media',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT m0.lesson_id,m0.kind,m0.bytes,m0.duration_ms,m0.state FROM tailo.learning_media m0 JOIN tailo.training_lessons l0 ON l0.boutique_id=m0.boutique_id AND l0.id=m0.lesson_id WHERE m0.boutique_id=p_boutique AND l0.version_id=vid ORDER BY m0.kind) z));
 END IF;
 lid=(p_data->>'lessonId')::uuid;kind_v=p_data->>'kind';mediaid=(p_data->>'mediaId')::uuid;
 SELECT * INTO l FROM tailo.training_lessons WHERE boutique_id=p_boutique AND id=lid;
 IF NOT FOUND OR l.kind<>'video' THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 SELECT * INTO v FROM tailo.training_course_versions WHERE boutique_id=p_boutique AND id=l.version_id;
 SELECT branch_id INTO bid FROM tailo.training_courses WHERE boutique_id=p_boutique AND id=v.course_id;
 IF NOT tailo.v104_branch_allowed(a,p_boutique,bid,true) OR v.status<>'draft' THEN RAISE EXCEPTION 'draft_required' USING ERRCODE='42501';END IF;
 IF kind_v NOT IN ('full','preview') OR mediaid IS NULL THEN RAISE EXCEPTION 'invalid_media' USING ERRCODE='22023';END IF;
 IF p_action='media_check' THEN RETURN '{"ok":true}'; END IF;
 IF p_action='media_reserve' THEN
 bytes_v=(p_data->>'bytes')::int;dur=(p_data->>'durationMs')::int;preview=coalesce(l.preview_override,v.preview_seconds);
 IF bytes_v NOT BETWEEN 1 AND 26214400 OR dur NOT BETWEEN 1 AND 14400000 THEN RAISE EXCEPTION 'invalid_media' USING ERRCODE='22023';END IF;
 IF kind_v='preview' AND (preview=0 OR dur>preview*1000 OR NOT EXISTS(SELECT 1 FROM tailo.learning_media WHERE boutique_id=p_boutique AND lesson_id=lid AND kind='full' AND state='ready' AND duration_ms>dur)) THEN RAISE EXCEPTION 'invalid_preview' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.learning_media WHERE boutique_id=p_boutique AND lesson_id=lid AND kind=kind_v) THEN RAISE EXCEPTION 'media_exists' USING ERRCODE='22023';END IF;
 quota=coalesce((SELECT max_bytes FROM tailo.learning_storage_quota WHERE boutique_id=p_boutique),262144000);
 SELECT coalesce(sum(bytes),0) INTO used FROM tailo.learning_media WHERE boutique_id=p_boutique;
 IF used+bytes_v>quota THEN RAISE EXCEPTION 'quota_exceeded' USING ERRCODE='22023';END IF;
 key_v='training/'||p_boutique::text||'/'||lid::text||'/'||mediaid::text||'.mp4';
 INSERT INTO tailo.learning_media(boutique_id,lesson_id,kind,id,object_key,bytes,duration_ms,state) VALUES(p_boutique,lid,kind_v,mediaid,key_v,bytes_v,dur,'pending');
 RETURN jsonb_build_object('key',key_v);
 END IF;
 SELECT * INTO m FROM tailo.learning_media WHERE boutique_id=p_boutique AND lesson_id=lid AND kind=kind_v AND id=mediaid AND state='pending';
 IF NOT FOUND THEN RAISE EXCEPTION 'media_access_required' USING ERRCODE='42501';END IF;
 IF p_action='media_ready' THEN UPDATE tailo.learning_media SET state='ready' WHERE id=mediaid;RETURN '{"ok":true}';END IF;
 IF p_action='media_abort' THEN DELETE FROM tailo.learning_media WHERE id=mediaid;RETURN '{"ok":true}';END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
CREATE FUNCTION tailo.v107_media_valid(p_boutique uuid,p_lesson uuid,p_preview int) RETURNS boolean LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT EXISTS(SELECT 1 FROM tailo.learning_media f WHERE f.boutique_id=p_boutique AND f.lesson_id=p_lesson AND f.kind='full' AND f.state='ready' AND (p_preview=0 OR EXISTS(SELECT 1 FROM tailo.learning_media p WHERE p.boutique_id=f.boutique_id AND p.lesson_id=f.lesson_id AND p.kind='preview' AND p.state='ready' AND p.duration_ms<=p_preview*1000 AND p.duration_ms<f.duration_ms)))
$$;
-- All learner access derives from the specific accepted student profile and authoritative enrollment status.
CREATE FUNCTION tailo.v107_learner(p_token text,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid; eid uuid; lid uuid; vid uuid; e tailo.training_enrollments%ROWTYPE; l tailo.training_lessons%ROWTYPE; v tailo.training_course_versions%ROWTYPE; m tailo.learning_media%ROWTYPE; access_v jsonb; preview int; kind_v text; a int; b int; r int; length_v int; coverage int; watched_v int4multirange; completed_v boolean;
BEGIN
 u=tailo.v107_user(p_token);
 IF p_action='session' THEN
 IF u IS NULL THEN RETURN '{"state":"anonymous"}';END IF;
 RETURN (SELECT jsonb_build_object('state','authenticated','name',p.display_name,'email',i.email) FROM tailo.platform_users p JOIN tailo.learner_google_identity i ON i.user_id=p.id WHERE p.id=u);
 END IF;
 -- Explicitly opted-in published catalogue has ONLY public course metadata.
 IF p_action IN ('catalog','public_preview') THEN
 IF p_action='catalog' THEN RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT cv.id,cv.title,cv.description,cv.mode,cv.fee,bo.name boutique,(SELECT coalesce(jsonb_agg(jsonb_build_object('id',ls.id,'title',ls.title,'module',ls.module_name) ORDER BY ls.position,ls.id),'[]') FROM tailo.training_lessons ls JOIN tailo.learning_media pm ON pm.boutique_id=ls.boutique_id AND pm.lesson_id=ls.id AND pm.kind='preview' AND pm.state='ready' WHERE ls.boutique_id=cv.boutique_id AND ls.version_id=cv.id AND ls.kind='video' AND coalesce(ls.preview_override,cv.preview_seconds)>0 AND pm.duration_ms<=coalesce(ls.preview_override,cv.preview_seconds)*1000) previews FROM tailo.training_course_versions cv JOIN tailo.learning_visibility vis ON vis.boutique_id=cv.boutique_id AND vis.version_id=cv.id AND vis.visible JOIN tailo.training_courses co ON co.boutique_id=cv.boutique_id AND co.id=cv.course_id JOIN tailo.boutiques bo ON bo.id=co.boutique_id AND bo.status='active' JOIN tailo.branches br ON br.boutique_id=co.boutique_id AND br.id=co.branch_id AND br.is_active WHERE cv.status='published' ORDER BY cv.title,cv.id LIMIT 100) z);END IF;
 vid=(p_data->>'versionId')::uuid;lid=(p_data->>'lessonId')::uuid;
 SELECT cv.* INTO v FROM tailo.training_course_versions cv JOIN tailo.learning_visibility vis ON vis.boutique_id=cv.boutique_id AND vis.version_id=cv.id AND vis.visible JOIN tailo.training_courses co ON co.boutique_id=cv.boutique_id AND co.id=cv.course_id JOIN tailo.boutiques bo ON bo.id=co.boutique_id AND bo.status='active' JOIN tailo.branches br ON br.boutique_id=co.boutique_id AND br.id=co.branch_id AND br.is_active WHERE cv.id=vid AND cv.status='published';
 IF NOT FOUND THEN RAISE EXCEPTION 'preview_access_required' USING ERRCODE='42501';END IF;
 SELECT * INTO l FROM tailo.training_lessons WHERE boutique_id=v.boutique_id AND version_id=vid AND id=lid AND kind='video';
 IF NOT FOUND THEN RAISE EXCEPTION 'preview_access_required' USING ERRCODE='42501';END IF;
 SELECT * INTO m FROM tailo.learning_media WHERE boutique_id=v.boutique_id AND lesson_id=lid AND kind='preview' AND state='ready' AND duration_ms<=coalesce(l.preview_override,v.preview_seconds)*1000;
 IF NOT FOUND THEN RAISE EXCEPTION 'preview_access_required' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('key',m.object_key,'bytes',m.bytes);
 END IF;
 IF u IS NULL THEN RAISE EXCEPTION 'sign_in_required' USING ERRCODE='28000';END IF;
 IF p_action='my_courses' THEN
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT en.id,cv.title,cv.version,cv.mode,bo.name boutique,coalesce(cd.name,s.name) student,en.start_date,en.end_date,tailo.v106_access(en.boutique_id,en.id) access FROM tailo.training_enrollments en JOIN tailo.learner_access la ON la.boutique_id=en.boutique_id AND la.student_id=en.student_id AND la.state='accepted' AND la.user_id=u JOIN tailo.training_students s ON s.boutique_id=en.boutique_id AND s.id=en.student_id LEFT JOIN tailo.customer_details cd ON cd.boutique_id=s.boutique_id AND cd.customer_id=s.customer_id AND cd.branch_id=s.branch_id JOIN tailo.boutiques bo ON bo.id=en.boutique_id AND bo.status='active' JOIN tailo.training_course_versions cv ON cv.boutique_id=en.boutique_id AND cv.id=en.version_id ORDER BY en.created_at DESC,en.id LIMIT 200) z);
 END IF;
 eid=(p_data->>'enrollmentId')::uuid;lid=(p_data->>'lessonId')::uuid;
 SELECT en.* INTO e FROM tailo.training_enrollments en JOIN tailo.learner_access la ON la.boutique_id=en.boutique_id AND la.student_id=en.student_id AND la.user_id=u AND la.state='accepted' JOIN tailo.boutiques bo ON bo.id=en.boutique_id AND bo.status='active' WHERE en.id=eid;
 IF NOT FOUND THEN RAISE EXCEPTION 'enrollment_access_required' USING ERRCODE='42501';END IF;
 access_v=tailo.v106_access(e.boutique_id,e.id);
 SELECT * INTO v FROM tailo.training_course_versions WHERE boutique_id=e.boutique_id AND id=e.version_id;
 IF p_action='course' THEN
 RETURN jsonb_build_object('id',e.id,'title',v.title,'version',v.version,'access',access_v,'startDate',e.start_date,'endDate',e.end_date,'lessons',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT ls.id,ls.title,ls.module_name,ls.kind,ls.position,CASE WHEN access_v->>'status'='eligible' THEN ls.content ELSE NULL END content,
 (EXISTS(SELECT 1 FROM tailo.learning_media pm WHERE pm.boutique_id=ls.boutique_id AND pm.lesson_id=ls.id AND pm.kind='preview' AND pm.state='ready' AND pm.duration_ms<=coalesce(ls.preview_override,v.preview_seconds)*1000)) preview,
 (EXISTS(SELECT 1 FROM tailo.learning_media fm WHERE fm.boutique_id=ls.boutique_id AND fm.lesson_id=ls.id AND fm.kind='full' AND fm.state='ready') AND access_v->>'status'='eligible') playable,
 coalesce(lp.resume_second,0) resume_second,coalesce(lp.completed,false) completed
 FROM tailo.training_lessons ls LEFT JOIN tailo.learning_progress lp ON lp.boutique_id=ls.boutique_id AND lp.lesson_id=ls.id AND lp.enrollment_id=e.id WHERE ls.boutique_id=e.boutique_id AND ls.version_id=e.version_id ORDER BY ls.position,ls.id) z));
 END IF;
 SELECT * INTO l FROM tailo.training_lessons WHERE boutique_id=e.boutique_id AND version_id=e.version_id AND id=lid;
 IF NOT FOUND THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 IF p_action='media' THEN
 IF l.kind<>'video' THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 kind_v=p_data->>'kind';
 IF kind_v='full' AND access_v->>'status'<>'eligible' THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 IF kind_v='preview' AND coalesce(l.preview_override,v.preview_seconds)=0 THEN RAISE EXCEPTION 'preview_access_required' USING ERRCODE='42501';END IF;
 SELECT * INTO m FROM tailo.learning_media WHERE boutique_id=e.boutique_id AND lesson_id=l.id AND kind=kind_v AND state='ready' AND (kind_v='full' OR duration_ms<=coalesce(l.preview_override,v.preview_seconds)*1000);
 IF NOT FOUND THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 RETURN jsonb_build_object('key',m.object_key,'bytes',m.bytes);
 END IF;
 IF access_v->>'status'<>'eligible' THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 IF p_action='text_complete' THEN
 IF l.kind<>'text' THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 INSERT INTO tailo.learning_progress(boutique_id,enrollment_id,lesson_id,completed) VALUES(e.boutique_id,e.id,l.id,true) ON CONFLICT(boutique_id,enrollment_id,lesson_id) DO UPDATE SET completed=true,updated_at=now();RETURN '{"completed":true}';
 END IF;
 IF p_action='progress' THEN
 SELECT * INTO m FROM tailo.learning_media WHERE boutique_id=e.boutique_id AND lesson_id=l.id AND kind='full' AND state='ready';
 IF NOT FOUND OR l.kind<>'video' THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 length_v=ceil(m.duration_ms/1000.0)::int;a=(p_data->>'start')::int;b=(p_data->>'end')::int;r=(p_data->>'resume')::int;
 IF a IS NULL OR b IS NULL OR r IS NULL OR a<0 OR b<=a OR b-a>10 OR b>length_v OR r NOT BETWEEN 0 AND length_v THEN RAISE EXCEPTION 'invalid_progress' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.learning_progress(boutique_id,enrollment_id,lesson_id,watched,resume_second) VALUES(e.boutique_id,e.id,l.id,int4multirange(int4range(a,b,'[)')),r) ON CONFLICT(boutique_id,enrollment_id,lesson_id) DO UPDATE SET watched=tailo.learning_progress.watched+excluded.watched,resume_second=excluded.resume_second,updated_at=now() RETURNING watched INTO watched_v;
 SELECT coalesce(sum(upper(z)-lower(z)),0) INTO coverage FROM unnest(watched_v) z;
 completed_v=coverage*100>=length_v*v.completion_percent;
 UPDATE tailo.learning_progress SET completed=completed_v WHERE boutique_id=e.boutique_id AND enrollment_id=e.id AND lesson_id=l.id;
 RETURN jsonb_build_object('watchedSeconds',coverage,'durationSeconds',length_v,'completed',completed_v);
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;

CREATE OR REPLACE FUNCTION tailo.v106_training(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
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
 IF EXISTS(SELECT 1 FROM tailo.learning_media WHERE boutique_id=p_boutique AND lesson_id=lid) AND p_data->>'kind'<>'video' THEN RAISE EXCEPTION 'media_exists' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.training_lessons WHERE boutique_id=p_boutique AND id=lid AND version_id<>vid) THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501'; END IF;
 INSERT INTO tailo.training_lessons(boutique_id,id,version_id,module_name,title,position,kind,content,preview_override)
 VALUES(p_boutique,lid,vid,trim(p_data->>'moduleName'),trim(p_data->>'title'),(p_data->>'position')::int,p_data->>'kind',coalesce(p_data->>'content',''),(p_data->>'previewOverride')::int)
 ON CONFLICT(boutique_id,id) DO UPDATE SET module_name=excluded.module_name,title=excluded.title,position=excluded.position,kind=excluded.kind,content=excluded.content,preview_override=excluded.preview_override;
 RETURN '{"ok":true}';
 END IF;
 IF p_action='lesson_delete' THEN IF EXISTS(SELECT 1 FROM tailo.learning_media WHERE boutique_id=p_boutique AND lesson_id=(p_data->>'lessonId')::uuid) THEN RAISE EXCEPTION 'media_exists' USING ERRCODE='22023';END IF; DELETE FROM tailo.training_lessons WHERE boutique_id=p_boutique AND version_id=vid AND id=(p_data->>'lessonId')::uuid; RETURN '{"ok":true}'; END IF;
 IF p_action='course_publish' THEN
 IF NOT EXISTS(SELECT 1 FROM tailo.training_lessons WHERE boutique_id=p_boutique AND version_id=vid) THEN RAISE EXCEPTION 'lesson_required' USING ERRCODE='22023'; END IF;
 -- Video metadata may be planned, but cannot be published until private delivery is provisioned.
 IF EXISTS(SELECT 1 FROM tailo.training_lessons WHERE boutique_id=p_boutique AND version_id=vid AND kind='video' AND NOT tailo.v107_media_valid(p_boutique,id,coalesce(preview_override,v.preview_seconds))) THEN RAISE EXCEPTION 'video_not_configured' USING ERRCODE='22023'; END IF;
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

CREATE OR REPLACE FUNCTION tailo.v103_begin_session(p_sub text,p_email text,p_name text,p_token text) RETURNS boolean
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid; inv tailo.boutique_access_invites%ROWTYPE; pending boolean;
BEGIN
 PERFORM pg_advisory_xact_lock(107002);
 PERFORM pg_advisory_xact_lock(103001);
 IF EXISTS(SELECT 1 FROM tailo.learner_google_identity WHERE (google_sub=p_sub AND email<>lower(p_email)) OR (email=lower(p_email) AND google_sub<>p_sub)) THEN RETURN false;END IF;
 SELECT user_id INTO u FROM tailo.boutique_identity WHERE google_sub=p_sub;
 IF u IS NOT NULL AND NOT EXISTS(SELECT 1 FROM tailo.boutique_identity WHERE user_id=u AND email=lower(p_email)) THEN RETURN false; END IF;
 IF u IS NULL THEN
   SELECT user_id INTO u FROM tailo.admin_identity WHERE google_sub=p_sub AND google_email=lower(p_email);
   IF EXISTS(SELECT 1 FROM tailo.admin_identity WHERE google_sub=p_sub AND google_email<>lower(p_email)) THEN RETURN false; END IF;
   IF EXISTS(SELECT 1 FROM tailo.boutique_identity WHERE email=lower(p_email)) OR
     EXISTS(SELECT 1 FROM tailo.admin_identity WHERE google_email=lower(p_email) AND google_sub<>p_sub) THEN RETURN false; END IF;
   IF NOT EXISTS(SELECT 1 FROM tailo.boutique_access_invites i JOIN tailo.boutiques b ON b.id=i.boutique_id
     WHERE i.email=lower(p_email) AND i.state='pending' AND b.status='active') THEN RETURN false; END IF;
   IF u IS NULL THEN SELECT user_id INTO u FROM tailo.learner_google_identity WHERE google_sub=p_sub AND email=lower(p_email); END IF;
   IF u IS NULL THEN INSERT INTO tailo.platform_users(display_name) VALUES(left(p_name,200)) RETURNING id INTO u; END IF;
   INSERT INTO tailo.boutique_identity(user_id,google_sub,email) VALUES(u,p_sub,lower(p_email));
 END IF;
 IF NOT EXISTS(SELECT 1 FROM tailo.platform_users WHERE id=u AND status='active') THEN RETURN false; END IF;
 FOR inv IN SELECT i.* FROM tailo.boutique_access_invites i JOIN tailo.boutiques b ON b.id=i.boutique_id
  WHERE i.email=lower(p_email) AND i.state='pending' AND b.status='active' ORDER BY i.id FOR UPDATE OF i
 LOOP
  -- Never change an active membership's kind or assignments by accepting another invitation.
  IF EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=inv.boutique_id AND user_id=u AND status='active') THEN CONTINUE; END IF;
  IF inv.kind='staff' AND EXISTS(SELECT 1 FROM unnest(inv.branch_ids) x WHERE NOT EXISTS(
    SELECT 1 FROM tailo.branches br WHERE br.id=x AND br.boutique_id=inv.boutique_id AND br.is_active)) THEN CONTINUE; END IF;
  INSERT INTO tailo.boutique_memberships(boutique_id,user_id,membership_type,status) VALUES(inv.boutique_id,u,inv.kind,'active')
   ON CONFLICT(boutique_id,user_id) DO UPDATE SET membership_type=excluded.membership_type,status='active';
  DELETE FROM tailo.membership_roles WHERE boutique_id=inv.boutique_id AND user_id=u;
  DELETE FROM tailo.membership_branches WHERE boutique_id=inv.boutique_id AND user_id=u;
  IF inv.kind='staff' THEN
   INSERT INTO tailo.membership_roles VALUES(inv.boutique_id,u,inv.role_id);
   INSERT INTO tailo.membership_branches SELECT inv.boutique_id,u,x FROM unnest(inv.branch_ids) x;
  END IF;
  UPDATE tailo.boutique_access_invites SET state='accepted',user_id=u WHERE id=inv.id;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id)
   VALUES(inv.boutique_id,u,'membership.accepted','membership',inv.id);
 END LOOP;
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships m JOIN tailo.boutiques b ON b.id=m.boutique_id
  WHERE m.user_id=u AND m.status='active' AND b.status='active') THEN RETURN false; END IF;
 pending=tailo.v103_needs_mfa(u);
 DELETE FROM tailo.boutique_sessions WHERE expires_at<=clock_timestamp() OR (user_id=u AND state='pending');
 INSERT INTO tailo.boutique_sessions VALUES(p_token,u,CASE WHEN pending THEN 'pending' ELSE 'authenticated' END,false,
  clock_timestamp()+CASE WHEN pending THEN interval '10 minutes' ELSE interval '8 hours' END);
 RETURN true;
END $$;

CREATE OR REPLACE FUNCTION tailo.v102_begin_admin_session(p_sub text,p_email text,p_name text,p_token text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE v_user uuid;
BEGIN
  PERFORM pg_advisory_xact_lock(107002);
  PERFORM pg_advisory_xact_lock(102001);
  SELECT user_id INTO v_user FROM tailo.admin_identity WHERE google_sub=p_sub;
  IF v_user IS NULL THEN
    IF EXISTS(SELECT 1 FROM tailo.platform_super_admins) OR EXISTS(SELECT 1 FROM tailo.admin_identity) THEN
      RETURN false;
    END IF;
    IF EXISTS(SELECT 1 FROM tailo.learner_google_identity WHERE (google_sub=p_sub AND email<>lower(p_email)) OR (email=lower(p_email) AND google_sub<>p_sub))
      OR EXISTS(SELECT 1 FROM tailo.boutique_identity WHERE (google_sub=p_sub AND email<>lower(p_email)) OR (email=lower(p_email) AND google_sub<>p_sub)) THEN RETURN false;END IF;
    SELECT user_id INTO v_user FROM tailo.learner_google_identity WHERE google_sub=p_sub AND email=lower(p_email);
    IF v_user IS NULL THEN SELECT user_id INTO v_user FROM tailo.boutique_identity WHERE google_sub=p_sub AND email=lower(p_email);END IF;
    IF v_user IS NULL THEN INSERT INTO tailo.platform_users(display_name) VALUES(left(p_name,200)) RETURNING id INTO v_user;END IF;
    INSERT INTO tailo.platform_super_admins(user_id) VALUES(v_user);
    INSERT INTO tailo.admin_identity(user_id,google_sub,google_email) VALUES(v_user,p_sub,lower(p_email));
    INSERT INTO tailo.audit_events(actor_user_id,event_type,entity_type,entity_id,reason)
      VALUES(v_user,'admin.provisioned','platform_user',v_user,'Initial verified Google identity');
  END IF;
  IF NOT EXISTS(SELECT 1 FROM tailo.admin_identity i JOIN tailo.platform_users u ON u.id=i.user_id
     JOIN tailo.platform_super_admins a ON a.user_id=u.id
     WHERE i.user_id=v_user AND i.google_email=lower(p_email) AND u.status='active') THEN RETURN false; END IF;
  DELETE FROM tailo.admin_sessions WHERE expires_at<=clock_timestamp()
    OR (user_id=v_user AND NOT mfa_verified);
  INSERT INTO tailo.admin_sessions(token_hash,user_id,expires_at)
  VALUES(p_token,v_user,clock_timestamp()+interval '10 minutes');
  RETURN true;
END $$;

DO $$ DECLARE f record; BEGIN FOR f IN SELECT p.oid::regprocedure signature FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='tailo' AND p.proname LIKE 'v107_%' LOOP EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC',f.signature); END LOOP; END $$;
GRANT EXECUTE ON FUNCTION tailo.v107_oauth_start(text,text,text,text),tailo.v107_oauth_consume(text,text),tailo.v107_begin(text,text,text,text),tailo.v107_logout(text),tailo.v107_manage(text,uuid,text,jsonb),tailo.v107_learner(text,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('007_student_portal_media');
COMMIT;
