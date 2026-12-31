-- V113: secure learning attachments, automatically graded MCQs, live sessions,
-- versioned certificate layouts, and enrollment-level course reports.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='016_advanced_stitching') THEN RAISE EXCEPTION 'Migration 016 required'; END IF; END $$;

CREATE TABLE tailo.learning_files(
 boutique_id uuid NOT NULL, id uuid NOT NULL, lesson_id uuid NOT NULL,
 kind text NOT NULL CHECK(kind IN ('material','submission')),
 enrollment_id uuid, submission_id uuid,
 name text NOT NULL CHECK(length(name) BETWEEN 1 AND 160),mime text NOT NULL CHECK(mime IN ('application/pdf','image/jpeg','image/png')),
 bytes integer NOT NULL CHECK(bytes BETWEEN 1 AND 5242880),object_key text NOT NULL UNIQUE,
 state text NOT NULL CHECK(state IN ('pending','ready','deleting')),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,submission_id),
 FOREIGN KEY(boutique_id,lesson_id) REFERENCES tailo.training_lessons(boutique_id,id),
 FOREIGN KEY(boutique_id,enrollment_id) REFERENCES tailo.training_enrollments(boutique_id,id),
 CHECK((kind='material' AND enrollment_id IS NULL AND submission_id IS NULL) OR (kind='submission' AND enrollment_id IS NOT NULL AND submission_id IS NOT NULL))
);
-- The submission record is created atomically with upload finalization (not reservation).
CREATE INDEX learning_files_lesson_idx ON tailo.learning_files(boutique_id,lesson_id,kind);
CREATE TABLE tailo.learning_quizzes(
 boutique_id uuid NOT NULL, lesson_id uuid NOT NULL, revision int NOT NULL CHECK(revision>0),
 questions jsonb NOT NULL CHECK(jsonb_typeof(questions)='array'),max_attempts int NOT NULL CHECK(max_attempts BETWEEN 1 AND 5),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,lesson_id),FOREIGN KEY(boutique_id,lesson_id) REFERENCES tailo.training_lessons(boutique_id,id)
);
ALTER TABLE tailo.learning_submissions DROP CONSTRAINT learning_submissions_source_check;
ALTER TABLE tailo.learning_submissions ADD CONSTRAINT learning_submissions_source_check CHECK(source IN ('learner','trainer','quiz'));
CREATE TABLE tailo.learning_quiz_answers(
 boutique_id uuid NOT NULL,submission_id uuid NOT NULL,answers jsonb NOT NULL CHECK(jsonb_typeof(answers)='object'),
 correct_count int NOT NULL CHECK(correct_count>=0),question_count int NOT NULL CHECK(question_count BETWEEN 1 AND 20),
 PRIMARY KEY(boutique_id,submission_id),FOREIGN KEY(boutique_id,submission_id) REFERENCES tailo.learning_submissions(boutique_id,id),
 CHECK(correct_count<=question_count)
);
CREATE TABLE tailo.training_meetings(
 boutique_id uuid NOT NULL,session_id uuid NOT NULL,revision int NOT NULL CHECK(revision>0),
 starts_at timestamptz NOT NULL,ends_at timestamptz NOT NULL CHECK(ends_at>starts_at),
 meeting_url text NOT NULL CHECK(length(meeting_url) BETWEEN 1 AND 2048),cancelled boolean NOT NULL DEFAULT false,
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,session_id),FOREIGN KEY(boutique_id,session_id) REFERENCES tailo.training_sessions(boutique_id,id)
);
CREATE TABLE tailo.certificate_templates(
 boutique_id uuid NOT NULL,version_id uuid NOT NULL,revision int NOT NULL CHECK(revision>0),
 design jsonb NOT NULL CHECK(jsonb_typeof(design)='object'),actor uuid NOT NULL REFERENCES tailo.platform_users(id),created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,version_id,revision),FOREIGN KEY(boutique_id,version_id) REFERENCES tailo.training_course_versions(boutique_id,id)
);
ALTER TABLE tailo.training_certificates ADD COLUMN template_snapshot jsonb;
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['learning_files','learning_quizzes','learning_quiz_answers','training_meetings','certificate_templates'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime',t);
END LOOP; END $$;

CREATE FUNCTION tailo.v117_used(p_b uuid) RETURNS bigint LANGUAGE sql SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce((SELECT sum(bytes) FROM tailo.learning_media WHERE boutique_id=p_b),0)+coalesce((SELECT sum(bytes) FROM tailo.learning_files WHERE boutique_id=p_b),0)
$$;
CREATE FUNCTION tailo.v117_file_meta(f tailo.learning_files) RETURNS jsonb LANGUAGE sql SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT jsonb_build_object('id',f.id,'lessonId',f.lesson_id,'name',f.name,'mime',f.mime,'bytes',f.bytes,'state',f.state)
$$;
CREATE FUNCTION tailo.v117_attachment(p_b uuid,p_submission uuid) RETURNS jsonb LANGUAGE sql SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT tailo.v117_file_meta(f) FROM tailo.learning_files f WHERE f.boutique_id=p_b AND f.submission_id=p_submission AND f.kind='submission' AND f.state='ready'
$$;
CREATE FUNCTION tailo.v117_owner(p_token text,p_b uuid) RETURNS uuid LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;
BEGIN
 a=tailo.v103_require(p_token,p_b);
 PERFORM 1 FROM tailo.boutiques WHERE id=p_b FOR UPDATE;
 a=tailo.v103_require(p_token,p_b);
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships m WHERE m.boutique_id=p_b AND m.user_id=a AND m.status='active' AND (m.membership_type='owner' OR EXISTS(SELECT 1 FROM tailo.membership_roles r JOIN tailo.role_permissions rp ON rp.boutique_id=r.boutique_id AND rp.role_id=r.role_id WHERE r.boutique_id=p_b AND r.user_id=a AND rp.permission_code='courses.manage'))) THEN RAISE EXCEPTION 'course_permission_required' USING ERRCODE='42501';END IF;
 RETURN a;
END $$;
CREATE FUNCTION tailo.v117_enrollment(p_token text,p_e uuid) RETURNS tailo.training_enrollments LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE e tailo.training_enrollments%ROWTYPE;u uuid;
BEGIN
 u=tailo.v107_user(p_token);IF u IS NULL THEN RAISE EXCEPTION 'sign_in_required' USING ERRCODE='28000';END IF;
 SELECT en.* INTO e FROM tailo.training_enrollments en JOIN tailo.learner_access la ON la.boutique_id=en.boutique_id AND la.student_id=en.student_id AND la.user_id=u AND la.state='accepted' JOIN tailo.boutiques bo ON bo.id=en.boutique_id AND bo.status='active' WHERE en.id=p_e;
 IF NOT FOUND THEN RAISE EXCEPTION 'enrollment_access_required' USING ERRCODE='42501';END IF;
 PERFORM 1 FROM tailo.boutiques WHERE id=e.boutique_id FOR UPDATE;
 u=tailo.v107_user(p_token);
 SELECT en.* INTO e FROM tailo.training_enrollments en JOIN tailo.learner_access la ON la.boutique_id=en.boutique_id AND la.student_id=en.student_id AND la.user_id=u AND la.state='accepted' JOIN tailo.boutiques bo ON bo.id=en.boutique_id AND bo.status='active' WHERE en.id=p_e;
 IF NOT FOUND OR (tailo.v106_access(e.boutique_id,e.id)->>'status') IS DISTINCT FROM 'eligible' THEN RAISE EXCEPTION 'enrollment_access_required' USING ERRCODE='42501';END IF;
 RETURN e;
END $$;
CREATE FUNCTION tailo.v117_file_validate(p_b uuid,p_data jsonb) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE n text:=p_data->>'name';m text:=p_data->>'mime';b int:=(p_data->>'bytes')::int;
BEGIN
 IF coalesce(length(btrim(n)),0) NOT BETWEEN 1 AND 160 OR n~'[[:cntrl:]/\\]' OR m IS NULL OR m NOT IN ('application/pdf','image/jpeg','image/png') OR b IS NULL OR b NOT BETWEEN 1 AND 5242880 THEN RAISE EXCEPTION 'invalid_file' USING ERRCODE='22023';END IF;
 IF tailo.v117_used(p_b)+b>coalesce((SELECT max_bytes FROM tailo.learning_storage_quota WHERE boutique_id=p_b),262144000) THEN RAISE EXCEPTION 'quota_exceeded' USING ERRCODE='22023';END IF;
END $$;
CREATE FUNCTION tailo.v117_quiz_validate(q jsonb) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE question jsonb; opt jsonb; ids uuid[]:='{}';opts uuid[];qid uuid;oid uuid;correct uuid;
BEGIN
 IF jsonb_typeof(q) IS DISTINCT FROM 'array' OR jsonb_array_length(q) NOT BETWEEN 1 AND 20 THEN RAISE EXCEPTION 'invalid_quiz' USING ERRCODE='22023';END IF;
 FOR question IN SELECT value FROM jsonb_array_elements(q) LOOP
  qid=(question->>'id')::uuid;correct=(question->>'correctId')::uuid;
  IF qid IS NULL OR qid=ANY(ids) OR correct IS NULL OR coalesce(length(btrim(question->>'prompt')),0) NOT BETWEEN 1 AND 500 OR jsonb_typeof(question->'options') IS DISTINCT FROM 'array' OR jsonb_array_length(question->'options') NOT BETWEEN 2 AND 6 THEN RAISE EXCEPTION 'invalid_quiz' USING ERRCODE='22023';END IF;
  ids=array_append(ids,qid);opts='{}';
  FOR opt IN SELECT value FROM jsonb_array_elements(question->'options') LOOP
   oid=(opt->>'id')::uuid;
   IF oid IS NULL OR oid=ANY(opts) OR coalesce(length(btrim(opt->>'text')),0) NOT BETWEEN 1 AND 250 THEN RAISE EXCEPTION 'invalid_quiz' USING ERRCODE='22023';END IF;
   opts=array_append(opts,oid);
  END LOOP;
  IF NOT correct=ANY(opts) THEN RAISE EXCEPTION 'invalid_quiz' USING ERRCODE='22023';END IF;
 END LOOP;
END $$;
CREATE FUNCTION tailo.v117_template(p_b uuid,p_v uuid) RETURNS jsonb LANGUAGE sql SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce((SELECT design||jsonb_build_object('revision',revision) FROM tailo.certificate_templates WHERE boutique_id=p_b AND version_id=p_v ORDER BY revision DESC LIMIT 1),'{"revision":0,"heading":"Certificate of completion","accent":"teal","layout":"classic","signatory":"","designation":""}'::jsonb)
$$;
CREATE FUNCTION tailo.v117_cert_snapshot() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
BEGIN NEW.template_snapshot=tailo.v117_template(NEW.boutique_id,NEW.version_id);RETURN NEW;END $$;
CREATE TRIGGER certificate_template_snapshot BEFORE INSERT ON tailo.training_certificates FOR EACH ROW EXECUTE FUNCTION tailo.v117_cert_snapshot();

-- Dedicated management interface. Tenant lock and branch checks precede all private access.
CREATE FUNCTION tailo.v117_manage(p_token text,p_b uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;own boolean;vid uuid;lid uuid;fid uuid;bid uuid;eid uuid;sid uuid;v tailo.training_course_versions%ROWTYPE;l tailo.training_lessons%ROWTYPE;f tailo.learning_files%ROWTYPE;q tailo.learning_quizzes%ROWTYPE; s tailo.training_sessions%ROWTYPE;batch tailo.training_batches%ROWTYPE;meeting tailo.training_meetings%ROWTYPE;tpl jsonb;rev int;data_v jsonb;start_v timestamptz;end_v timestamptz;link_v text;reason_v text;off int;role_v text;report jsonb;
BEGIN
 a=tailo.v117_owner(p_token,p_b);SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_b AND user_id=a;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 IF p_action IN ('batch_schedule','meeting_save','meeting_cancel') THEN
  bid=(p_data->>'batchId')::uuid;SELECT * INTO batch FROM tailo.training_batches WHERE boutique_id=p_b AND id=bid;
  IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_b,batch.branch_id,p_action<>'batch_schedule') THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
  IF p_action='batch_schedule' THEN
   RETURN (SELECT coalesce(jsonb_agg(z ORDER BY z.session_date,z.id),'[]') FROM (SELECT se.id,se.title,se.session_date,m.revision,m.starts_at,m.ends_at,m.cancelled,m.meeting_url FROM tailo.training_sessions se LEFT JOIN tailo.training_meetings m ON m.boutique_id=se.boutique_id AND m.session_id=se.id WHERE se.boutique_id=p_b AND se.batch_id=bid) z);
  END IF;
  SELECT * INTO s FROM tailo.training_sessions WHERE boutique_id=p_b AND batch_id=bid AND id=(p_data->>'sessionId')::uuid;
  IF NOT FOUND OR NOT batch.active OR NOT EXISTS(SELECT 1 FROM tailo.training_course_versions WHERE boutique_id=p_b AND id=batch.version_id AND mode IN ('live','hybrid')) THEN RAISE EXCEPTION 'invalid_meeting' USING ERRCODE='22023';END IF;
  SELECT * INTO meeting FROM tailo.training_meetings WHERE boutique_id=p_b AND session_id=s.id;
  IF coalesce(meeting.revision,0) IS DISTINCT FROM (p_data->>'revision')::int THEN RAISE EXCEPTION 'meeting_changed' USING ERRCODE='22023';END IF;
  reason_v=btrim(coalesce(p_data->>'reason',''));IF length(reason_v) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'reason_required' USING ERRCODE='22023';END IF;
  IF p_action='meeting_cancel' THEN
   IF meeting.revision IS NULL OR meeting.cancelled THEN RAISE EXCEPTION 'meeting_changed' USING ERRCODE='22023';END IF;
   UPDATE tailo.training_meetings SET cancelled=true,revision=revision+1,actor=a,updated_at=now() WHERE boutique_id=p_b AND session_id=s.id;
  ELSE
   start_v=(p_data->>'startsAt')::timestamptz;end_v=(p_data->>'endsAt')::timestamptz;link_v=btrim(coalesce(p_data->>'url',''));
   IF start_v IS NULL OR end_v IS NULL OR (start_v AT TIME ZONE 'Asia/Kolkata')::date<>s.session_date OR (end_v AT TIME ZONE 'Asia/Kolkata')::date<>s.session_date OR end_v<=start_v OR end_v-start_v>interval '12 hours' OR end_v<=clock_timestamp() OR length(link_v)>2048 OR link_v!~'^https://(meet\.google\.com|([a-zA-Z0-9-]+\.)?zoom\.us|teams\.microsoft\.com)/[^[:space:]<>]+$' THEN RAISE EXCEPTION 'invalid_meeting' USING ERRCODE='22023';END IF;
   INSERT INTO tailo.training_meetings(boutique_id,session_id,revision,starts_at,ends_at,meeting_url,cancelled,actor) VALUES(p_b,s.id,coalesce(meeting.revision,0)+1,start_v,end_v,link_v,false,a)
   ON CONFLICT(boutique_id,session_id) DO UPDATE SET revision=excluded.revision,starts_at=excluded.starts_at,ends_at=excluded.ends_at,meeting_url=excluded.meeting_url,cancelled=false,actor=excluded.actor,updated_at=now();
  END IF;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_b,a,'learning.'||p_action,'training_session',s.id,jsonb_build_object('reason',reason_v,'revision',coalesce(meeting.revision,0)+1));
  RETURN '{"ok":true}';
 END IF;

 -- File download/delete/finalize: use the authoritative file id, not user-supplied object keys.
 IF p_action IN ('file_download','material_ready','material_delete','material_deleted','material_abort','submission_cleanup','submission_cleaned') THEN
  fid=(p_data->>'fileId')::uuid;SELECT * INTO f FROM tailo.learning_files WHERE boutique_id=p_b AND id=fid;
  IF NOT FOUND THEN RAISE EXCEPTION 'file_access_required' USING ERRCODE='42501';END IF;
  lid=f.lesson_id;
 ELSE lid=(p_data->>'lessonId')::uuid;END IF;
 IF lid IS NOT NULL THEN
  SELECT * INTO l FROM tailo.training_lessons WHERE boutique_id=p_b AND id=lid;
  IF NOT FOUND THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
  vid=l.version_id;
 ELSE vid=(p_data->>'versionId')::uuid;END IF;
 SELECT * INTO v FROM tailo.training_course_versions WHERE boutique_id=p_b AND id=vid;
 IF NOT FOUND THEN RAISE EXCEPTION 'course_access_required' USING ERRCODE='42501';END IF;
 SELECT branch_id INTO bid FROM tailo.training_courses WHERE boutique_id=p_b AND id=v.course_id;
 IF NOT tailo.v104_branch_allowed(a,p_b,bid,p_action NOT IN ('course_assets','file_download','quiz_get','template_get','report')) THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;

 IF p_action='course_assets' THEN
  RETURN jsonb_build_object('quota',coalesce((SELECT max_bytes FROM tailo.learning_storage_quota WHERE boutique_id=p_b),262144000),'used',tailo.v117_used(p_b),
   'files',(SELECT coalesce(jsonb_agg(tailo.v117_file_meta(f0) ORDER BY f0.created_at),'[]') FROM tailo.learning_files f0 JOIN tailo.training_lessons l0 ON l0.boutique_id=f0.boutique_id AND l0.id=f0.lesson_id WHERE f0.boutique_id=p_b AND l0.version_id=vid AND f0.kind='material'),
   'quizzes',(SELECT coalesce(jsonb_agg(jsonb_build_object('lessonId',q0.lesson_id,'revision',q0.revision,'count',jsonb_array_length(q0.questions))),'[]') FROM tailo.learning_quizzes q0 JOIN tailo.training_lessons l0 ON l0.boutique_id=q0.boutique_id AND l0.id=q0.lesson_id WHERE q0.boutique_id=p_b AND l0.version_id=vid), 'staleUploads',CASE WHEN own THEN (SELECT coalesce(jsonb_agg(tailo.v117_file_meta(f0) ORDER BY f0.created_at),'[]') FROM tailo.learning_files f0 JOIN tailo.training_lessons l0 ON l0.boutique_id=f0.boutique_id AND l0.id=f0.lesson_id WHERE f0.boutique_id=p_b AND l0.version_id=vid AND f0.kind='submission' AND (f0.state='deleting' OR (f0.state='pending' AND f0.created_at<=now()-interval '15 minutes'))) ELSE '[]'::jsonb END);
 END IF;
 IF p_action='file_download' THEN
  IF f.state<>'ready' OR (f.kind='submission' AND NOT EXISTS(SELECT 1 FROM tailo.learning_submissions sub WHERE sub.boutique_id=p_b AND sub.id=f.submission_id AND sub.enrollment_id=f.enrollment_id AND sub.lesson_id=f.lesson_id)) THEN RAISE EXCEPTION 'file_access_required' USING ERRCODE='42501';END IF;
  RETURN tailo.v117_file_meta(f)||jsonb_build_object('key',f.object_key);
 END IF;
 IF p_action='report' THEN
  off=coalesce((p_data->>'offset')::int,0);IF off NOT BETWEEN 0 AND 1000000 THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
  RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT en.id,st.code,coalesce(cd.name,st.name) student,en.state,tailo.v106_access(p_b,en.id)->>'status' access,tailo.v114_completion(p_b,en.id)-'policy'-'checks' completion,
    EXISTS(SELECT 1 FROM tailo.training_certificates cert WHERE cert.boutique_id=p_b AND cert.enrollment_id=en.id AND cert.revoked_at IS NULL) certificate
   FROM tailo.training_enrollments en JOIN tailo.training_students st ON st.boutique_id=en.boutique_id AND st.id=en.student_id LEFT JOIN tailo.customer_details cd ON cd.boutique_id=st.boutique_id AND cd.customer_id=st.customer_id
   WHERE en.boutique_id=p_b AND en.version_id=vid AND en.branch_id=bid ORDER BY st.code,en.id LIMIT 51 OFFSET off) z);
 END IF;
 IF p_action='template_get' THEN RETURN tailo.v117_template(p_b,vid);END IF;
 IF p_action='template_save' THEN
  IF NOT own OR v.status='archived' THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
  IF v.status='draft' THEN PERFORM tailo.v112_guard(p_token,p_b,'training');END IF;
  tpl=tailo.v117_template(p_b,vid);rev=(tpl->>'revision')::int;data_v=p_data->'design';
  IF rev IS DISTINCT FROM (p_data->>'revision')::int THEN RAISE EXCEPTION 'template_changed' USING ERRCODE='22023';END IF;
  IF jsonb_typeof(data_v) IS DISTINCT FROM 'object' OR coalesce(length(btrim(data_v->>'heading')),0) NOT BETWEEN 1 AND 100 OR coalesce(data_v->>'accent','') NOT IN ('teal','navy','maroon','gold') OR coalesce(data_v->>'layout','') NOT IN ('classic','modern') OR coalesce(length(data_v->>'signatory'),-1) NOT BETWEEN 0 AND 120 OR coalesce(length(data_v->>'designation'),-1) NOT BETWEEN 0 AND 120 THEN RAISE EXCEPTION 'invalid_template' USING ERRCODE='22023';END IF;
  data_v=jsonb_build_object('heading',btrim(data_v->>'heading'),'accent',data_v->>'accent','layout',data_v->>'layout','signatory',btrim(data_v->>'signatory'),'designation',btrim(data_v->>'designation'));
  INSERT INTO tailo.certificate_templates(boutique_id,version_id,revision,design,actor) VALUES(p_b,vid,rev+1,data_v,a);
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_b,a,'learning.template_saved','course_version',vid,jsonb_build_object('revision',rev+1));
  RETURN data_v||jsonb_build_object('revision',rev+1);
 END IF;
 IF p_action='quiz_get' THEN
  IF lid IS NULL OR l.kind<>'assessment' THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
  RETURN coalesce((SELECT jsonb_build_object('revision',q0.revision,'questions',q0.questions,'maxAttempts',q0.max_attempts) FROM tailo.learning_quizzes q0 WHERE q0.boutique_id=p_b AND q0.lesson_id=lid),'null'::jsonb);
 END IF;

 -- An owner may recover stale unfinished practical uploads even if learner access was revoked.
 IF p_action IN ('submission_cleanup','submission_cleaned') THEN
  IF NOT own OR f.kind IS DISTINCT FROM 'submission' OR f.state='ready' THEN RAISE EXCEPTION 'file_access_required' USING ERRCODE='42501';END IF;
  IF p_action='submission_cleanup' THEN
   IF f.state='pending' AND f.created_at>now()-interval '15 minutes' THEN RAISE EXCEPTION 'upload_pending' USING ERRCODE='22023';END IF;
   UPDATE tailo.learning_files SET state='deleting' WHERE boutique_id=p_b AND id=f.id;RETURN jsonb_build_object('key',f.object_key);
  END IF;
  IF f.state='deleting' THEN DELETE FROM tailo.learning_files WHERE boutique_id=p_b AND id=f.id;RETURN '{"ok":true}';END IF;
  RAISE EXCEPTION 'file_access_required' USING ERRCODE='42501';
 END IF;
 -- Only the owner can change draft learning assets; published/archived resources are immutable.
 IF NOT own OR v.status<>'draft' OR lid IS NULL THEN RAISE EXCEPTION 'draft_required' USING ERRCODE='42501';END IF;
 IF p_action IN ('quiz_save','material_reserve') THEN PERFORM tailo.v112_guard(p_token,p_b,'training');END IF;
 IF p_action IN ('quiz_save','quiz_delete') THEN
  IF l.kind<>'assessment' THEN RAISE EXCEPTION 'invalid_quiz' USING ERRCODE='22023';END IF;
  SELECT * INTO q FROM tailo.learning_quizzes WHERE boutique_id=p_b AND lesson_id=lid;
  IF coalesce(q.revision,0) IS DISTINCT FROM (p_data->>'revision')::int THEN RAISE EXCEPTION 'quiz_changed' USING ERRCODE='22023';END IF;
  IF p_action='quiz_delete' THEN DELETE FROM tailo.learning_quizzes WHERE boutique_id=p_b AND lesson_id=lid;RETURN '{"ok":true}';END IF;
  PERFORM tailo.v117_quiz_validate(p_data->'questions');
  IF coalesce((p_data->>'maxAttempts')::int,0) NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'invalid_quiz' USING ERRCODE='22023';END IF;
  INSERT INTO tailo.learning_quizzes(boutique_id,lesson_id,revision,questions,max_attempts,actor) VALUES(p_b,lid,coalesce(q.revision,0)+1,p_data->'questions',(p_data->>'maxAttempts')::int,a)
  ON CONFLICT(boutique_id,lesson_id) DO UPDATE SET revision=excluded.revision,questions=excluded.questions,max_attempts=excluded.max_attempts,actor=excluded.actor,updated_at=now();
  RETURN '{"ok":true}';
 END IF;
 IF p_action='material_reserve' THEN
  fid=(p_data->>'fileId')::uuid;IF fid IS NULL OR (SELECT count(*) FROM tailo.learning_files WHERE boutique_id=p_b AND lesson_id=lid AND kind='material')>=5 THEN RAISE EXCEPTION 'file_limit' USING ERRCODE='22023';END IF;
  PERFORM tailo.v117_file_validate(p_b,p_data);
  INSERT INTO tailo.learning_files(boutique_id,id,lesson_id,kind,name,mime,bytes,object_key,state,actor) VALUES(p_b,fid,lid,'material',p_data->>'name',p_data->>'mime',(p_data->>'bytes')::int,'training/files/'||p_b||'/'||fid,'pending',a) RETURNING * INTO f;
  RETURN jsonb_build_object('key',f.object_key);
 END IF;
 IF f.kind IS DISTINCT FROM 'material' THEN RAISE EXCEPTION 'file_access_required' USING ERRCODE='42501';END IF;
 IF p_action='material_ready' AND f.state='pending' THEN
  UPDATE tailo.learning_files SET state='ready' WHERE boutique_id=p_b AND id=fid;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_b,a,'learning.material_ready','learning_file',fid);RETURN '{"ok":true}';
 END IF;
 IF p_action='material_delete' OR (p_action='material_abort' AND f.state='pending') THEN
  -- Pending upload can be cleaned only after 15 minutes, except its own error handler.
  IF p_action='material_delete' AND f.state='pending' AND f.created_at>now()-interval '15 minutes' THEN RAISE EXCEPTION 'upload_pending' USING ERRCODE='22023';END IF;
  IF p_action='material_abort' AND f.actor<>a THEN RAISE EXCEPTION 'file_access_required' USING ERRCODE='42501';END IF;
  UPDATE tailo.learning_files SET state='deleting' WHERE boutique_id=p_b AND id=fid;
  RETURN jsonb_build_object('key',f.object_key);
 END IF;
 IF p_action='material_deleted' AND f.state='deleting' THEN DELETE FROM tailo.learning_files WHERE boutique_id=p_b AND id=fid;RETURN '{"ok":true}';END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;

CREATE FUNCTION tailo.v117_student(p_token text,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE e tailo.training_enrollments%ROWTYPE;u uuid;l tailo.training_lessons%ROWTYPE;f tailo.learning_files%ROWTYPE;q tailo.learning_quizzes%ROWTYPE;sub tailo.learning_submissions%ROWTYPE; fid uuid;sid uuid; lid uuid;ans jsonb;question jsonb;val text;n int:=0;correct int:=0;score_v int;response_v text;data_v jsonb;
BEGIN
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 e=tailo.v117_enrollment(p_token,(p_data->>'enrollmentId')::uuid);u=tailo.v107_user(p_token);
 IF p_action='schedule' THEN
  RETURN (SELECT coalesce(jsonb_agg(z ORDER BY z.session_date,z.starts_at,z.id),'[]') FROM (SELECT se.id,se.title,se.session_date,m.starts_at,m.ends_at,coalesce(m.cancelled,false) cancelled,
   CASE WHEN NOT coalesce(m.cancelled,false) AND clock_timestamp() BETWEEN m.starts_at-interval '15 minutes' AND m.ends_at THEN m.meeting_url ELSE NULL END meeting_url
   FROM tailo.training_sessions se JOIN tailo.training_batches b ON b.boutique_id=se.boutique_id AND b.id=se.batch_id AND b.active LEFT JOIN tailo.training_meetings m ON m.boutique_id=se.boutique_id AND m.session_id=se.id
   WHERE se.boutique_id=e.boutique_id AND se.batch_id=e.batch_id AND se.session_date>=greatest(e.start_date,tailo.v112_today()-30) AND se.session_date<=coalesce(e.end_date,'infinity'::date) ORDER BY se.session_date,m.starts_at,se.id LIMIT 100) z);
 END IF;
 IF p_action IN ('file_download','submission_ready','submission_abort','submission_deleted') THEN
  fid=(p_data->>'fileId')::uuid;SELECT * INTO f FROM tailo.learning_files WHERE boutique_id=e.boutique_id AND id=fid;
  IF NOT FOUND OR (f.kind='submission' AND f.enrollment_id<>e.id) THEN RAISE EXCEPTION 'file_access_required' USING ERRCODE='42501';END IF;
  lid=f.lesson_id;
 ELSE lid=(p_data->>'lessonId')::uuid;END IF;
 SELECT * INTO l FROM tailo.training_lessons WHERE boutique_id=e.boutique_id AND id=lid AND version_id=e.version_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 IF p_action='lesson_assets' THEN
  RETURN jsonb_build_object('files',(SELECT coalesce(jsonb_agg(tailo.v117_file_meta(f0) ORDER BY f0.created_at),'[]') FROM tailo.learning_files f0 WHERE f0.boutique_id=e.boutique_id AND f0.lesson_id=lid AND f0.kind='material' AND f0.state='ready'),
   'quiz',EXISTS(SELECT 1 FROM tailo.learning_quizzes WHERE boutique_id=e.boutique_id AND lesson_id=lid));
 END IF;
 IF p_action='file_download' THEN
  IF f.state<>'ready' OR (f.kind='submission' AND NOT EXISTS(SELECT 1 FROM tailo.learning_submissions sub0 WHERE sub0.boutique_id=e.boutique_id AND sub0.id=f.submission_id AND sub0.enrollment_id=e.id AND sub0.lesson_id=lid)) THEN RAISE EXCEPTION 'file_access_required' USING ERRCODE='42501';END IF;
  RETURN tailo.v117_file_meta(f)||jsonb_build_object('key',f.object_key);
 END IF;
 SELECT * INTO q FROM tailo.learning_quizzes WHERE boutique_id=e.boutique_id AND lesson_id=lid;
 SELECT * INTO sub FROM tailo.learning_submissions WHERE boutique_id=e.boutique_id AND enrollment_id=e.id AND lesson_id=lid ORDER BY attempt DESC LIMIT 1;
 IF p_action='quiz_get' THEN
  IF q.revision IS NULL OR l.kind<>'assessment' THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
  RETURN jsonb_build_object('revision',q.revision,'maxAttempts',q.max_attempts,'attempt',coalesce(sub.attempt,0),'state',sub.state,'score',sub.score,'feedback',sub.feedback,
   'locked',EXISTS(SELECT 1 FROM tailo.training_certificates WHERE boutique_id=e.boutique_id AND enrollment_id=e.id AND revoked_at IS NULL),
   'questions',(SELECT jsonb_agg(jsonb_build_object('id',z->>'id','prompt',z->>'prompt','options',(SELECT jsonb_agg(jsonb_build_object('id',o->>'id','text',o->>'text') ORDER BY i2) FROM jsonb_array_elements(z->'options') WITH ORDINALITY AS opts(o,i2))) ORDER BY i) FROM jsonb_array_elements(q.questions) WITH ORDINALITY AS qs(z,i)));
 END IF;
 IF p_action IN ('submission_abort','submission_deleted') THEN
  IF f.kind<>'submission' OR f.actor<>u THEN RAISE EXCEPTION 'file_access_required' USING ERRCODE='42501';END IF;
  IF p_action='submission_abort' AND f.state='pending' THEN UPDATE tailo.learning_files SET state='deleting' WHERE boutique_id=e.boutique_id AND id=f.id;RETURN jsonb_build_object('key',f.object_key);END IF;
  IF p_action='submission_deleted' AND f.state='deleting' THEN DELETE FROM tailo.learning_files WHERE boutique_id=e.boutique_id AND id=f.id;RETURN '{"ok":true}';END IF;
  RAISE EXCEPTION 'file_access_required' USING ERRCODE='42501';
 END IF;
 IF EXISTS(SELECT 1 FROM tailo.training_certificates WHERE boutique_id=e.boutique_id AND enrollment_id=e.id AND revoked_at IS NULL) THEN RAISE EXCEPTION 'certificate_active' USING ERRCODE='22023';END IF;
 IF p_action='quiz_submit' THEN
  sid=(p_data->>'submissionId')::uuid;ans=p_data->'answers';
  IF q.revision IS NULL OR q.revision IS DISTINCT FROM (p_data->>'revision')::int OR l.kind<>'assessment' OR sid IS NULL OR jsonb_typeof(ans) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_quiz' USING ERRCODE='22023';END IF;
  IF sub.id=sid AND sub.source='quiz' AND EXISTS(SELECT 1 FROM tailo.learning_quiz_answers WHERE boutique_id=e.boutique_id AND submission_id=sid AND answers=ans) THEN RETURN jsonb_build_object('score',sub.score,'state',sub.state);END IF;
  IF sub.state IN ('submitted','graded') OR coalesce(sub.attempt,0)>=q.max_attempts THEN RAISE EXCEPTION 'quiz_attempt_limit' USING ERRCODE='22023';END IF;
  FOR question IN SELECT value FROM jsonb_array_elements(q.questions) LOOP
   n=n+1;val=ans->>(question->>'id');
   IF val IS NULL OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(question->'options') o WHERE o->>'id'=val) THEN RAISE EXCEPTION 'invalid_quiz_answers' USING ERRCODE='22023';END IF;
   IF val=question->>'correctId' THEN correct=correct+1;END IF;
  END LOOP;
  IF (SELECT count(*) FROM jsonb_object_keys(ans))<>n THEN RAISE EXCEPTION 'invalid_quiz_answers' USING ERRCODE='22023';END IF;
  score_v=round(100.0*correct/n)::int;
  INSERT INTO tailo.learning_submissions(boutique_id,enrollment_id,lesson_id,id,attempt,source,response,state,score,feedback,submitted_by,reviewed_by,reviewed_at) VALUES(e.boutique_id,e.id,lid,sid,coalesce(sub.attempt,0)+1,'quiz','Automatically graded: '||correct||' of '||n||' correct','graded',score_v,'Automatic quiz score',u,u,now());
  INSERT INTO tailo.learning_quiz_answers VALUES(e.boutique_id,sid,ans,correct,n);
  INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(e.boutique_id,e.id,'quiz_graded',jsonb_build_object('lessonId',lid,'submissionId',sid,'score',score_v,'correct',correct,'questions',n),u);
  UPDATE tailo.completion_approvals SET approved=false,reason='Quiz changed; review again',actor=u,updated_at=now() WHERE boutique_id=e.boutique_id AND enrollment_id=e.id AND approved;
  RETURN jsonb_build_object('score',score_v,'state','graded');
 END IF;
 IF l.kind NOT IN ('assignment','assessment') OR q.revision IS NOT NULL THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 IF p_action='submission_reserve' THEN
  fid=(p_data->>'fileId')::uuid;sid=(p_data->>'submissionId')::uuid;response_v=btrim(coalesce(p_data->>'response',''));
  IF fid IS NULL OR sid IS NULL OR length(response_v) NOT BETWEEN 1 AND 10000 OR sub.state IN ('submitted','graded') OR coalesce(sub.attempt,0)>=100 THEN RAISE EXCEPTION 'submission_changed' USING ERRCODE='22023';END IF;
  IF EXISTS(SELECT 1 FROM tailo.learning_files WHERE boutique_id=e.boutique_id AND enrollment_id=e.id AND lesson_id=lid AND state IN ('pending','deleting')) THEN RAISE EXCEPTION 'upload_pending' USING ERRCODE='22023';END IF;
  PERFORM tailo.v117_file_validate(e.boutique_id,p_data);
  INSERT INTO tailo.learning_files(boutique_id,id,lesson_id,kind,enrollment_id,submission_id,name,mime,bytes,object_key,state,actor) VALUES(e.boutique_id,fid,lid,'submission',e.id,sid,p_data->>'name',p_data->>'mime',(p_data->>'bytes')::int,'training/files/'||e.boutique_id||'/'||fid,'pending',u) RETURNING * INTO f;
  RETURN jsonb_build_object('key',f.object_key);
 END IF;
 IF p_action='submission_ready' AND f.kind='submission' AND f.state='pending' AND f.actor=u THEN
  -- The existing V110 submission function owns the attempt, audit and sign-off rules.
  UPDATE tailo.learning_files SET state='ready' WHERE boutique_id=e.boutique_id AND id=f.id;
  PERFORM tailo.v114_student(p_token,'submit',jsonb_build_object('enrollmentId',e.id,'lessonId',lid,'submissionId',f.submission_id,'response',p_data->>'response'));
  RETURN '{"ok":true}';
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;

-- Update current functions without changing the public subscription and identity entry points.
CREATE OR REPLACE FUNCTION tailo.v114_certificates(p_b uuid,p_e uuid) RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce(jsonb_agg(z ORDER BY z.issued_at DESC),'[]') FROM (SELECT id,student_name,course_title,boutique_name,course_version,issued_at,policy_revision,revoked_at,template_snapshot FROM tailo.training_certificates WHERE boutique_id=p_b AND enrollment_id=p_e) z
$$;

CREATE OR REPLACE FUNCTION tailo.v114_manage(p_token text,p_b uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;own boolean;bid uuid;vid uuid;eid uuid;lid uuid;sid uuid;v tailo.training_course_versions%ROWTYPE;e tailo.training_enrollments%ROWTYPE;l tailo.training_lessons%ROWTYPE; sub tailo.learning_submissions%ROWTYPE; c tailo.training_certificates%ROWTYPE; n int; score_v int; feedback_v text; reason_v text; info jsonb; name_v text; cert_id uuid;
BEGIN
 a=tailo.v103_require(p_token,p_b);
 PERFORM 1 FROM tailo.boutiques WHERE id=p_b FOR UPDATE;
 a=tailo.v103_require(p_token,p_b);
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=p_b AND user_id=a AND status='active';
 IF NOT own AND NOT EXISTS(SELECT 1 FROM tailo.membership_roles r JOIN tailo.role_permissions rp ON rp.boutique_id=r.boutique_id AND rp.role_id=r.role_id WHERE r.boutique_id=p_b AND r.user_id=a AND rp.permission_code='courses.manage') THEN RAISE EXCEPTION 'course_permission_required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 IF p_action IN ('policy','policy_save') THEN
 vid=(p_data->>'versionId')::uuid;
 SELECT cv.* INTO v FROM tailo.training_course_versions cv WHERE cv.boutique_id=p_b AND cv.id=vid;
 IF NOT FOUND THEN RAISE EXCEPTION 'course_access_required' USING ERRCODE='42501';END IF;
 SELECT branch_id INTO bid FROM tailo.training_courses WHERE boutique_id=p_b AND id=v.course_id;
 IF NOT tailo.v104_branch_allowed(a,p_b,bid,p_action='policy_save') THEN RAISE EXCEPTION 'branch_access_required' USING ERRCODE='42501';END IF;
 IF p_action='policy' THEN RETURN coalesce((SELECT to_jsonb(p)-'actor' FROM tailo.completion_policies p WHERE boutique_id=p_b AND version_id=vid ORDER BY revision DESC LIMIT 1),'null'::jsonb);END IF;
 IF NOT own OR v.status='archived' THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF v.status='draft' THEN PERFORM tailo.v112_guard(p_token,p_b,'training');END IF;
 IF (p_data->>'assignment')::boolean IS NULL OR (p_data->>'fee')::boolean IS NULL OR (p_data->>'trainer')::boolean IS NULL THEN RAISE EXCEPTION 'invalid_policy' USING ERRCODE='22023';END IF;
 SELECT coalesce(max(revision),0) INTO n FROM tailo.completion_policies WHERE boutique_id=p_b AND version_id=vid;
 IF n IS DISTINCT FROM (p_data->>'expectedRevision')::int THEN RAISE EXCEPTION 'policy_changed' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.completion_policies(boutique_id,version_id,revision,lesson_percent,attendance_percent,score_percent,require_assignment,require_fee,require_trainer,actor)
 VALUES(p_b,vid,n+1,(p_data->>'lessons')::int,(p_data->>'attendance')::int,(p_data->>'score')::int,(p_data->>'assignment')::boolean,(p_data->>'fee')::boolean,(p_data->>'trainer')::boolean,a);
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(p_b,a,'completion.policy_saved','course_version',vid,jsonb_build_object('revision',n+1));
 RETURN jsonb_build_object('revision',n+1);
 END IF;
 eid=(p_data->>'enrollmentId')::uuid;
 SELECT * INTO e FROM tailo.training_enrollments WHERE boutique_id=p_b AND id=eid;
 IF NOT FOUND OR NOT tailo.v104_branch_allowed(a,p_b,e.branch_id,p_action NOT IN ('review','revoke')) THEN RAISE EXCEPTION 'enrollment_access_required' USING ERRCODE='42501';END IF;
 IF p_action='review' THEN RETURN jsonb_build_object('completion',tailo.v114_completion(p_b,eid),'certificates',tailo.v114_certificates(p_b,eid),
 'work',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT ls.id,ls.title,ls.kind,ls.module_name,EXISTS(SELECT 1 FROM tailo.learning_quizzes q0 WHERE q0.boutique_id=p_b AND q0.lesson_id=ls.id) quiz,(SELECT coalesce(jsonb_agg((to_jsonb(s)-'boutique_id'-'submitted_by'-'reviewed_by')||jsonb_build_object('attachment',tailo.v117_attachment(p_b,s.id)) ORDER BY s.attempt DESC),'[]') FROM tailo.learning_submissions s WHERE s.boutique_id=p_b AND s.enrollment_id=eid AND s.lesson_id=ls.id) attempts FROM tailo.training_lessons ls WHERE ls.boutique_id=p_b AND ls.version_id=e.version_id AND ls.kind IN ('assignment','assessment') ORDER BY ls.position,ls.id) z));END IF;
 SELECT * INTO c FROM tailo.training_certificates WHERE boutique_id=p_b AND enrollment_id=eid AND revoked_at IS NULL;
 IF p_action='revoke' THEN
 IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF c.id IS DISTINCT FROM (p_data->>'certificateId')::uuid OR c.id IS NULL THEN RAISE EXCEPTION 'certificate_changed' USING ERRCODE='22023';END IF;
 reason_v=btrim(coalesce(p_data->>'reason',''));IF length(reason_v) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'reason_required' USING ERRCODE='22023';END IF;
 UPDATE tailo.training_certificates SET revoked_at=now(),revoked_by=a,revocation_reason=reason_v WHERE id=c.id;
 INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(p_b,eid,'certificate_revoked',jsonb_build_object('certificateId',c.id,'reason',reason_v),a);
 RETURN '{"ok":true}';
 END IF;
 IF p_action='issue' THEN
 IF NOT own THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF c.id IS NOT NULL THEN RETURN jsonb_build_object('id',c.id);END IF;
 info=tailo.v114_completion(p_b,eid);
 IF (info->>'eligible')::boolean IS DISTINCT FROM true OR (p_data->>'expectedRevision')::int IS DISTINCT FROM (info#>>'{policy,revision}')::int THEN RAISE EXCEPTION 'certificate_ineligible' USING ERRCODE='22023';END IF;
 SELECT coalesce(d.name,s.name) INTO name_v FROM tailo.training_students s LEFT JOIN tailo.customer_details d ON d.boutique_id=s.boutique_id AND d.customer_id=s.customer_id WHERE s.boutique_id=p_b AND s.id=e.student_id;
 SELECT * INTO v FROM tailo.training_course_versions WHERE boutique_id=p_b AND id=e.version_id;
 INSERT INTO tailo.training_certificates(boutique_id,enrollment_id,version_id,policy_revision,student_name,course_title,boutique_name,course_version,issued_by,criteria_snapshot)
 VALUES(p_b,eid,v.id,(info#>>'{policy,revision}')::int,name_v,v.title,(SELECT name FROM tailo.boutiques WHERE id=p_b),v.version,a,info) RETURNING id INTO cert_id;
 INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(p_b,eid,'certificate_issued',jsonb_build_object('certificateId',cert_id),a);
 RETURN jsonb_build_object('id',cert_id);
 END IF;
 IF c.id IS NOT NULL THEN RAISE EXCEPTION 'certificate_active' USING ERRCODE='22023';END IF;
 IF p_action='approval' THEN
 reason_v=btrim(coalesce(p_data->>'reason',''));
 IF length(reason_v) NOT BETWEEN 1 AND 500 OR (p_data->>'approved')::boolean IS NULL THEN RAISE EXCEPTION 'reason_required' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.completion_approvals VALUES(p_b,eid,(p_data->>'approved')::boolean,reason_v,a,now()) ON CONFLICT(boutique_id,enrollment_id) DO UPDATE SET approved=excluded.approved,reason=excluded.reason,actor=excluded.actor,updated_at=excluded.updated_at;
 INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(p_b,eid,'trainer_approval',jsonb_build_object('approved',(p_data->>'approved')::boolean,'reason',reason_v),a);
 RETURN '{"ok":true}';
 END IF;
 lid=(p_data->>'lessonId')::uuid; sid=(p_data->>'submissionId')::uuid;
 IF sid IS NULL THEN RAISE EXCEPTION 'invalid_submission' USING ERRCODE='22023';END IF;
 SELECT * INTO l FROM tailo.training_lessons WHERE boutique_id=p_b AND version_id=e.version_id AND id=lid AND kind IN ('assessment','assignment');
 IF NOT FOUND OR e.state='cancelled' THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 SELECT * INTO sub FROM tailo.learning_submissions WHERE boutique_id=p_b AND enrollment_id=eid AND lesson_id=lid ORDER BY attempt DESC LIMIT 1;
 score_v=(p_data->>'score')::int;feedback_v=btrim(coalesce(p_data->>'feedback',''));
 IF p_action IN ('manual_review','grade') AND EXISTS(SELECT 1 FROM tailo.learning_quizzes q0 WHERE q0.boutique_id=p_b AND q0.lesson_id=lid) THEN RAISE EXCEPTION 'quiz_automatic_only' USING ERRCODE='22023';END IF;
 IF p_action='manual_review' THEN
 -- In-person practical assessment: trainer records observed work and grade. Do not impersonate student.
 IF sub.id=sid AND sub.source='trainer' AND sub.state='graded' AND sub.score=score_v AND sub.feedback=feedback_v THEN RETURN '{"ok":true}';END IF;
 IF sub.state IN ('submitted','graded') THEN RAISE EXCEPTION 'submission_changed' USING ERRCODE='22023';END IF;
 IF score_v IS NULL OR score_v NOT BETWEEN 0 AND 100 OR length(feedback_v) NOT BETWEEN 1 AND 3000 THEN RAISE EXCEPTION 'invalid_grade' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.learning_submissions VALUES(p_b,eid,lid,sid,coalesce(sub.attempt,0)+1,'trainer',feedback_v,'graded',score_v,feedback_v,a,now(),a,now());
 ELSIF p_action='grade' THEN
 IF sub.id IS DISTINCT FROM sid OR sub.state IS DISTINCT FROM 'submitted' THEN RAISE EXCEPTION 'submission_changed' USING ERRCODE='22023';END IF;
 IF score_v IS NULL OR score_v NOT BETWEEN 0 AND 100 OR length(feedback_v)>3000 THEN RAISE EXCEPTION 'invalid_grade' USING ERRCODE='22023';END IF;
 UPDATE tailo.learning_submissions SET state='graded',score=score_v,feedback=feedback_v,reviewed_by=a,reviewed_at=now() WHERE boutique_id=p_b AND id=sid;
 ELSIF p_action='return' THEN
 IF sub.id IS DISTINCT FROM sid OR sub.state NOT IN ('submitted','graded') OR length(feedback_v) NOT BETWEEN 1 AND 3000 THEN RAISE EXCEPTION 'submission_changed' USING ERRCODE='22023';END IF;
 UPDATE tailo.learning_submissions SET state='returned',score=NULL,feedback=feedback_v,reviewed_by=a,reviewed_at=now() WHERE boutique_id=p_b AND id=sid;
 ELSE RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';END IF;
 -- keep both grading and return history even when the latest attempt changes
 INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(p_b,eid,'submission_'||p_action,jsonb_build_object('submissionId',sid,'lessonId',lid,'score',score_v,'feedback',feedback_v,'previousScore',sub.score),a);
 -- A changed assessment invalidates the trainer's prior sign-off.
 UPDATE tailo.completion_approvals SET approved=false,reason='Assessment changed; review again',actor=a,updated_at=now() WHERE boutique_id=p_b AND enrollment_id=eid AND approved;
 RETURN '{"ok":true}';
END $$;

CREATE OR REPLACE FUNCTION tailo.v114_student(p_token text,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE u uuid;e tailo.training_enrollments%ROWTYPE; l tailo.training_lessons%ROWTYPE; sub tailo.learning_submissions%ROWTYPE; eid uuid;lid uuid;sid uuid;response_v text; access_v text;
BEGIN
 u=tailo.v107_user(p_token);IF u IS NULL THEN RAISE EXCEPTION 'sign_in_required' USING ERRCODE='28000';END IF;
 eid=(p_data->>'enrollmentId')::uuid;
 SELECT en.* INTO e FROM tailo.training_enrollments en JOIN tailo.learner_access la ON la.boutique_id=en.boutique_id AND la.student_id=en.student_id AND la.user_id=u AND la.state='accepted' JOIN tailo.boutiques bo ON bo.id=en.boutique_id AND bo.status='active' JOIN tailo.training_students st ON st.boutique_id=en.boutique_id AND st.id=en.student_id AND st.active WHERE en.id=eid;
 IF NOT FOUND THEN RAISE EXCEPTION 'enrollment_access_required' USING ERRCODE='42501';END IF;
 IF p_action='submit' THEN
 PERFORM 1 FROM tailo.boutiques WHERE id=e.boutique_id FOR UPDATE;
 u=tailo.v107_user(p_token);
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM tailo.learner_access la JOIN tailo.boutiques bo ON bo.id=la.boutique_id AND bo.status='active' WHERE la.boutique_id=e.boutique_id AND la.student_id=e.student_id AND la.user_id=u AND la.state='accepted') THEN RAISE EXCEPTION 'enrollment_access_required' USING ERRCODE='42501';END IF;
 END IF;
 access_v=tailo.v106_access(e.boutique_id,eid)->>'status';
 IF p_action='summary' THEN RETURN jsonb_build_object('completion',tailo.v114_completion(e.boutique_id,eid),'certificates',tailo.v114_certificates(e.boutique_id,eid),
 'work',CASE WHEN access_v='eligible' THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT lesson_id,id,attempt,state,score,feedback,response,source,submitted_at,reviewed_at,tailo.v117_attachment(e.boutique_id,id) attachment FROM tailo.v114_latest(e.boutique_id,eid)) z) ELSE '[]'::jsonb END);END IF;
 IF p_action<>'submit' OR access_v IS DISTINCT FROM 'eligible' THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 IF EXISTS(SELECT 1 FROM tailo.training_certificates WHERE boutique_id=e.boutique_id AND enrollment_id=eid AND revoked_at IS NULL) THEN RAISE EXCEPTION 'certificate_active' USING ERRCODE='22023';END IF;
 lid=(p_data->>'lessonId')::uuid;sid=(p_data->>'submissionId')::uuid;response_v=btrim(coalesce(p_data->>'response',''));
 SELECT * INTO l FROM tailo.training_lessons WHERE boutique_id=e.boutique_id AND id=lid AND version_id=e.version_id AND kind IN ('assignment','assessment');
 IF NOT FOUND THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 IF EXISTS(SELECT 1 FROM tailo.learning_files f0 WHERE f0.boutique_id=e.boutique_id AND f0.enrollment_id=eid AND f0.lesson_id=lid AND f0.kind='submission' AND f0.state IN ('pending','deleting')) THEN RAISE EXCEPTION 'upload_pending' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.learning_quizzes q0 WHERE q0.boutique_id=e.boutique_id AND q0.lesson_id=lid) THEN RAISE EXCEPTION 'quiz_automatic_only' USING ERRCODE='22023';END IF;
 IF length(response_v) NOT BETWEEN 1 AND 10000 OR sid IS NULL THEN RAISE EXCEPTION 'invalid_submission' USING ERRCODE='22023';END IF;
 SELECT * INTO sub FROM tailo.learning_submissions WHERE boutique_id=e.boutique_id AND enrollment_id=eid AND lesson_id=lid ORDER BY attempt DESC LIMIT 1;
 IF sub.id=sid AND sub.source='learner' AND sub.submitted_by=u AND sub.response=response_v THEN RETURN '{"ok":true}';END IF;
 IF sub.state IN ('submitted','graded') THEN RAISE EXCEPTION 'submission_changed' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.learning_submissions(boutique_id,enrollment_id,lesson_id,id,attempt,source,response,state,submitted_by) VALUES(e.boutique_id,eid,lid,sid,coalesce(sub.attempt,0)+1,'learner',response_v,'submitted',u);
 INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(e.boutique_id,eid,'submission_sent',jsonb_build_object('lessonId',lid,'submissionId',sid),u);
 UPDATE tailo.completion_approvals SET approved=false,reason='Assessment changed; review again',actor=u,updated_at=now() WHERE boutique_id=e.boutique_id AND enrollment_id=eid AND approved;
 RETURN '{"ok":true}';
END $$;

CREATE OR REPLACE FUNCTION tailo.v107_manage(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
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
 RETURN jsonb_build_object('visible',coalesce((SELECT visible FROM tailo.learning_visibility WHERE boutique_id=p_boutique AND version_id=vid),false),'quota',coalesce((SELECT max_bytes FROM tailo.learning_storage_quota WHERE boutique_id=p_boutique),262144000),'used',tailo.v117_used(p_boutique),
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
 used=tailo.v117_used(p_boutique);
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

CREATE OR REPLACE FUNCTION tailo.v106_training_pre112(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid; own boolean; bid uuid; sid uuid; cid uuid; vid uuid; lid uuid; eid uuid; batchid uuid; sessid uuid; payid uuid; customerid uuid; c tailo.customer_details%ROWTYPE; st tailo.training_students%ROWTYPE; v tailo.training_course_versions%ROWTYPE; b tailo.training_batches%ROWTYPE; e tailo.training_enrollments%ROWTYPE; sessionrow tailo.training_sessions%ROWTYPE; q text; off int; num int; n int; amt int; discount_v int; total_v int; paid int; start_v date; end_v date; d date; today date:=(now() AT TIME ZONE 'Asia/Kolkata')::date; newstate text; name_v text; phone_v text; email_v text; old_lesson record;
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
 FOR old_lesson IN SELECT * FROM tailo.training_lessons WHERE boutique_id=p_boutique AND version_id=vid LOOP
 lid=gen_random_uuid();
 INSERT INTO tailo.training_lessons(boutique_id,id,version_id,module_name,title,position,kind,content,preview_override) VALUES(p_boutique,lid,cid,old_lesson.module_name,old_lesson.title,old_lesson.position,old_lesson.kind,old_lesson.content,old_lesson.preview_override);
 INSERT INTO tailo.learning_quizzes(boutique_id,lesson_id,revision,questions,max_attempts,actor) SELECT boutique_id,lid,1,questions,max_attempts,a FROM tailo.learning_quizzes WHERE boutique_id=p_boutique AND lesson_id=old_lesson.id;
 END LOOP;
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
 IF EXISTS(SELECT 1 FROM tailo.learning_quizzes WHERE boutique_id=p_boutique AND lesson_id=lid) AND p_data->>'kind'<>'assessment' THEN RAISE EXCEPTION 'quiz_exists' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.learning_media WHERE boutique_id=p_boutique AND lesson_id=lid) AND p_data->>'kind'<>'video' THEN RAISE EXCEPTION 'media_exists' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.training_lessons WHERE boutique_id=p_boutique AND id=lid AND version_id<>vid) THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501'; END IF;
 INSERT INTO tailo.training_lessons(boutique_id,id,version_id,module_name,title,position,kind,content,preview_override)
 VALUES(p_boutique,lid,vid,trim(p_data->>'moduleName'),trim(p_data->>'title'),(p_data->>'position')::int,p_data->>'kind',coalesce(p_data->>'content',''),(p_data->>'previewOverride')::int)
 ON CONFLICT(boutique_id,id) DO UPDATE SET module_name=excluded.module_name,title=excluded.title,position=excluded.position,kind=excluded.kind,content=excluded.content,preview_override=excluded.preview_override;
 RETURN '{"ok":true}';
 END IF;
 IF p_action='lesson_delete' THEN IF EXISTS(SELECT 1 FROM tailo.learning_files WHERE boutique_id=p_boutique AND lesson_id=(p_data->>'lessonId')::uuid) OR EXISTS(SELECT 1 FROM tailo.learning_quizzes WHERE boutique_id=p_boutique AND lesson_id=(p_data->>'lessonId')::uuid) THEN RAISE EXCEPTION 'lesson_assets_exist' USING ERRCODE='22023';END IF; IF EXISTS(SELECT 1 FROM tailo.learning_media WHERE boutique_id=p_boutique AND lesson_id=(p_data->>'lessonId')::uuid) THEN RAISE EXCEPTION 'media_exists' USING ERRCODE='22023';END IF; DELETE FROM tailo.training_lessons WHERE boutique_id=p_boutique AND version_id=vid AND id=(p_data->>'lessonId')::uuid; RETURN '{"ok":true}'; END IF;
 IF p_action='course_publish' THEN
 IF EXISTS(SELECT 1 FROM tailo.learning_files f0 JOIN tailo.training_lessons l0 ON l0.boutique_id=f0.boutique_id AND l0.id=f0.lesson_id WHERE f0.boutique_id=p_boutique AND l0.version_id=vid AND f0.kind='material' AND f0.state<>'ready') THEN RAISE EXCEPTION 'upload_pending' USING ERRCODE='22023';END IF;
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

-- Update the learner lesson list's completion state without replacing the V106.2 identity/preview patches.
DO $patch$
DECLARE definition text;
BEGIN
 SELECT pg_get_functiondef('tailo.v107_learner(text,text,jsonb)'::regprocedure) INTO definition;
 IF strpos(definition,'coalesce(lp.resume_second,0) resume_second,coalesce(lp.completed,false) completed')=0 THEN RAISE EXCEPTION 'Expected learner course definition not found';END IF;
 EXECUTE replace(definition,'coalesce(lp.resume_second,0) resume_second,coalesce(lp.completed,false) completed','coalesce(lp.resume_second,0) resume_second,CASE WHEN ls.kind IN (''assignment'',''assessment'') THEN coalesce((SELECT sub.state=''graded'' FROM tailo.learning_submissions sub WHERE sub.boutique_id=e.boutique_id AND sub.enrollment_id=e.id AND sub.lesson_id=ls.id ORDER BY sub.attempt DESC LIMIT 1),false) ELSE coalesce(lp.completed,false) END completed');
END $patch$;

REVOKE ALL ON FUNCTION tailo.v117_used(uuid),tailo.v117_file_meta(tailo.learning_files),tailo.v117_attachment(uuid,uuid),tailo.v117_owner(text,uuid),tailo.v117_enrollment(text,uuid),tailo.v117_file_validate(uuid,jsonb),tailo.v117_quiz_validate(jsonb),tailo.v117_template(uuid,uuid),tailo.v117_cert_snapshot(),tailo.v117_manage(text,uuid,text,jsonb),tailo.v117_student(text,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
REVOKE ALL ON FUNCTION tailo.v106_training_pre112(text,uuid,text,jsonb),tailo.v114_certificates(uuid,uuid) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v117_manage(text,uuid,text,jsonb),tailo.v117_student(text,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('017_advanced_learning');
COMMIT;
