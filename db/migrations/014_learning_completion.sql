-- V110: training submissions, manual trainer review, versioned completion policies and certificates.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='013_customer_storefront') THEN RAISE EXCEPTION 'Migration 013 required'; END IF; END $$;
CREATE TABLE tailo.completion_policies(
 boutique_id uuid NOT NULL,version_id uuid NOT NULL,revision int NOT NULL CHECK(revision>0),
 lesson_percent int NOT NULL CHECK(lesson_percent BETWEEN 0 AND 100),
 attendance_percent int NOT NULL CHECK(attendance_percent BETWEEN 0 AND 100),
 score_percent int NOT NULL CHECK(score_percent BETWEEN 0 AND 100),
 require_assignment boolean NOT NULL,require_fee boolean NOT NULL,require_trainer boolean NOT NULL,
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,version_id,revision),FOREIGN KEY(boutique_id,version_id) REFERENCES tailo.training_course_versions(boutique_id,id)
);
CREATE TABLE tailo.learning_submissions(
 boutique_id uuid NOT NULL,enrollment_id uuid NOT NULL,lesson_id uuid NOT NULL,id uuid NOT NULL,attempt int NOT NULL CHECK(attempt BETWEEN 1 AND 100),
 source text NOT NULL CHECK(source IN ('learner','trainer')),response text NOT NULL CHECK(length(btrim(response)) BETWEEN 1 AND 10000),
 state text NOT NULL CHECK(state IN ('submitted','graded','returned')),score int CHECK(score BETWEEN 0 AND 100),feedback text NOT NULL DEFAULT '' CHECK(length(feedback)<=3000),
 submitted_by uuid NOT NULL REFERENCES tailo.platform_users(id),submitted_at timestamptz NOT NULL DEFAULT now(),
 reviewed_by uuid REFERENCES tailo.platform_users(id),reviewed_at timestamptz,
 PRIMARY KEY(boutique_id,id),UNIQUE(boutique_id,enrollment_id,lesson_id,attempt),
 FOREIGN KEY(boutique_id,enrollment_id) REFERENCES tailo.training_enrollments(boutique_id,id),FOREIGN KEY(boutique_id,lesson_id) REFERENCES tailo.training_lessons(boutique_id,id),
 CHECK((state='graded')=(score IS NOT NULL)),CHECK((state='submitted')=(reviewed_by IS NULL AND reviewed_at IS NULL))
);
CREATE TABLE tailo.completion_approvals(
 boutique_id uuid NOT NULL,enrollment_id uuid NOT NULL,approved boolean NOT NULL,reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 actor uuid NOT NULL REFERENCES tailo.platform_users(id),updated_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(boutique_id,enrollment_id),FOREIGN KEY(boutique_id,enrollment_id) REFERENCES tailo.training_enrollments(boutique_id,id)
);
CREATE TABLE tailo.training_certificates(
 boutique_id uuid NOT NULL,enrollment_id uuid NOT NULL,id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 version_id uuid NOT NULL,policy_revision int NOT NULL,student_name text NOT NULL,course_title text NOT NULL,boutique_name text NOT NULL,
 course_version int NOT NULL,issued_at timestamptz NOT NULL DEFAULT now(),issued_by uuid NOT NULL REFERENCES tailo.platform_users(id),
 criteria_snapshot jsonb NOT NULL,revoked_at timestamptz,revoked_by uuid REFERENCES tailo.platform_users(id),revocation_reason text,
 FOREIGN KEY(boutique_id,enrollment_id) REFERENCES tailo.training_enrollments(boutique_id,id),
 FOREIGN KEY(boutique_id,version_id,policy_revision) REFERENCES tailo.completion_policies(boutique_id,version_id,revision),
 CHECK((revoked_at IS NULL AND revoked_by IS NULL AND revocation_reason IS NULL) OR (revoked_at IS NOT NULL AND revoked_by IS NOT NULL AND length(btrim(revocation_reason)) BETWEEN 1 AND 500))
);
CREATE UNIQUE INDEX certificate_one_active ON tailo.training_certificates(boutique_id,enrollment_id) WHERE revoked_at IS NULL;
DO $$ DECLARE t text; BEGIN FOREACH t IN ARRAY ARRAY['completion_policies','learning_submissions','completion_approvals','training_certificates'] LOOP
 EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('REVOKE ALL ON TABLE tailo.%I FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime',t);
END LOOP; END $$;
CREATE FUNCTION tailo.v114_latest(p_b uuid,p_e uuid) RETURNS SETOF tailo.learning_submissions LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT DISTINCT ON (lesson_id) * FROM tailo.learning_submissions WHERE boutique_id=p_b AND enrollment_id=p_e ORDER BY lesson_id,attempt DESC
$$;
CREATE FUNCTION tailo.v114_completion(p_b uuid,p_e uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE e tailo.training_enrollments%ROWTYPE;p tailo.completion_policies%ROWTYPE; n int; done int; work_n int; graded_n int; assignment_n int; assignment_done int; attendance_n int; attendance_done int; score_v numeric; fee_ok boolean; trainer_ok boolean; eligibility boolean; active_v boolean; checks jsonb;
BEGIN
 SELECT * INTO e FROM tailo.training_enrollments WHERE boutique_id=p_b AND id=p_e;
 IF NOT FOUND THEN RAISE EXCEPTION 'enrollment_access_required' USING ERRCODE='42501';END IF;
 SELECT * INTO p FROM tailo.completion_policies WHERE boutique_id=p_b AND version_id=e.version_id ORDER BY revision DESC LIMIT 1;
 SELECT count(*),count(*) FILTER(WHERE CASE WHEN l.kind IN ('assignment','assessment') THEN s.state='graded' ELSE coalesce(lp.completed,false) END),count(*) FILTER(WHERE l.kind IN ('assignment','assessment')),count(*) FILTER(WHERE l.kind IN ('assignment','assessment') AND s.state='graded'),count(*) FILTER(WHERE l.kind='assignment'),count(*) FILTER(WHERE l.kind='assignment' AND s.state='graded'),coalesce(avg(s.score) FILTER(WHERE l.kind IN ('assignment','assessment') AND s.state='graded'),0)
 INTO n,done,work_n,graded_n,assignment_n,assignment_done,score_v
 FROM tailo.training_lessons l LEFT JOIN tailo.learning_progress lp ON lp.boutique_id=l.boutique_id AND lp.enrollment_id=e.id AND lp.lesson_id=l.id
 LEFT JOIN tailo.v114_latest(p_b,p_e) s ON s.lesson_id=l.id WHERE l.boutique_id=p_b AND l.version_id=e.version_id;
 SELECT count(*),count(*) FILTER(WHERE a.present) INTO attendance_n,attendance_done FROM tailo.training_sessions sess LEFT JOIN tailo.training_attendance a ON a.boutique_id=sess.boutique_id AND a.session_id=sess.id AND a.enrollment_id=e.id WHERE sess.boutique_id=p_b AND sess.batch_id=e.batch_id AND sess.session_date>=e.start_date AND (e.end_date IS NULL OR sess.session_date<=e.end_date);
 fee_ok=coalesce((tailo.v106_access(p_b,p_e)->>'balance')::numeric<=0,false);
 trainer_ok=coalesce((SELECT approved FROM tailo.completion_approvals WHERE boutique_id=p_b AND enrollment_id=p_e),false);
 SELECT e.state='active' AND e.start_date<=tailo.v112_today() AND st.active AND br.is_active AND bo.status='active' INTO active_v FROM tailo.training_students st JOIN tailo.branches br ON br.boutique_id=st.boutique_id AND br.id=st.branch_id JOIN tailo.boutiques bo ON bo.id=st.boutique_id WHERE st.boutique_id=p_b AND st.id=e.student_id;
 checks=jsonb_build_object('active',coalesce(active_v,false),'lessons',p.revision IS NOT NULL AND (p.lesson_percent=0 OR (n>0 AND done*100>=n*p.lesson_percent)),
 'attendance',p.revision IS NOT NULL AND (p.attendance_percent=0 OR (attendance_n>0 AND attendance_done*100>=attendance_n*p.attendance_percent)),
 'score',p.revision IS NOT NULL AND (p.score_percent=0 OR (work_n>0 AND graded_n=work_n AND score_v>=p.score_percent)),
 'assignment',p.revision IS NOT NULL AND (NOT p.require_assignment OR (assignment_n>0 AND assignment_done=assignment_n)),
 'fee',p.revision IS NOT NULL AND (NOT p.require_fee OR fee_ok),'trainer',p.revision IS NOT NULL AND (NOT p.require_trainer OR trainer_ok));
 eligibility=p.revision IS NOT NULL AND NOT EXISTS(SELECT 1 FROM jsonb_each(checks) k WHERE k.value IS DISTINCT FROM 'true'::jsonb);
 RETURN jsonb_build_object('policy',CASE WHEN p.revision IS NOT NULL THEN to_jsonb(p)-'boutique_id'-'version_id'-'actor' ELSE NULL END,'eligible',eligibility,'checks',checks,'lessons',n,'completed',done,'graded',graded_n,'workCount',work_n,'averageScore',round(score_v,1),'attendance',attendance_done,'sessions',attendance_n,'feeCleared',fee_ok,'trainerApproved',trainer_ok);
END $$;
CREATE FUNCTION tailo.v114_certificates(p_b uuid,p_e uuid) RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce(jsonb_agg(z ORDER BY z.issued_at DESC),'[]') FROM (SELECT id,student_name,course_title,boutique_name,course_version,issued_at,policy_revision,revoked_at FROM tailo.training_certificates WHERE boutique_id=p_b AND enrollment_id=p_e) z
$$;
CREATE FUNCTION tailo.v114_manage(p_token text,p_b uuid,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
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
 'work',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT ls.id,ls.title,ls.kind,ls.module_name,(SELECT coalesce(jsonb_agg(to_jsonb(s)-'boutique_id'-'submitted_by'-'reviewed_by' ORDER BY s.attempt DESC),'[]') FROM tailo.learning_submissions s WHERE s.boutique_id=p_b AND s.enrollment_id=eid AND s.lesson_id=ls.id) attempts FROM tailo.training_lessons ls WHERE ls.boutique_id=p_b AND ls.version_id=e.version_id AND ls.kind IN ('assignment','assessment') ORDER BY ls.position,ls.id) z));END IF;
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
CREATE FUNCTION tailo.v114_student(p_token text,p_action text,p_data jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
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
 'work',CASE WHEN access_v='eligible' THEN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT lesson_id,id,attempt,state,score,feedback,response,source,submitted_at,reviewed_at FROM tailo.v114_latest(e.boutique_id,eid)) z) ELSE '[]'::jsonb END);END IF;
 IF p_action<>'submit' OR access_v IS DISTINCT FROM 'eligible' THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 IF EXISTS(SELECT 1 FROM tailo.training_certificates WHERE boutique_id=e.boutique_id AND enrollment_id=eid AND revoked_at IS NULL) THEN RAISE EXCEPTION 'certificate_active' USING ERRCODE='22023';END IF;
 lid=(p_data->>'lessonId')::uuid;sid=(p_data->>'submissionId')::uuid;response_v=btrim(coalesce(p_data->>'response',''));
 SELECT * INTO l FROM tailo.training_lessons WHERE boutique_id=e.boutique_id AND id=lid AND version_id=e.version_id AND kind IN ('assignment','assessment');
 IF NOT FOUND THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 IF length(response_v) NOT BETWEEN 1 AND 10000 OR sid IS NULL THEN RAISE EXCEPTION 'invalid_submission' USING ERRCODE='22023';END IF;
 SELECT * INTO sub FROM tailo.learning_submissions WHERE boutique_id=e.boutique_id AND enrollment_id=eid AND lesson_id=lid ORDER BY attempt DESC LIMIT 1;
 IF sub.id=sid AND sub.source='learner' AND sub.submitted_by=u AND sub.response=response_v THEN RETURN '{"ok":true}';END IF;
 IF sub.state IN ('submitted','graded') THEN RAISE EXCEPTION 'submission_changed' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.learning_submissions(boutique_id,enrollment_id,lesson_id,id,attempt,source,response,state,submitted_by) VALUES(e.boutique_id,eid,lid,sid,coalesce(sub.attempt,0)+1,'learner',response_v,'submitted',u);
 INSERT INTO tailo.training_events(boutique_id,enrollment_id,action,detail,actor) VALUES(e.boutique_id,eid,'submission_sent',jsonb_build_object('lessonId',lid,'submissionId',sid),u);
 UPDATE tailo.completion_approvals SET approved=false,reason='Assessment changed; review again',actor=u,updated_at=now() WHERE boutique_id=e.boutique_id AND enrollment_id=eid AND approved;
 RETURN '{"ok":true}';
END $$;
CREATE FUNCTION tailo.v114_verify(p_id uuid) RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT jsonb_build_object('id',id,'course',course_title,'boutique',boutique_name,'issuedAt',issued_at,'status',CASE WHEN revoked_at IS NULL THEN 'valid' ELSE 'revoked' END,'revokedAt',revoked_at) FROM tailo.training_certificates WHERE id=p_id
$$;
REVOKE ALL ON FUNCTION tailo.v114_latest(uuid,uuid),tailo.v114_completion(uuid,uuid),tailo.v114_certificates(uuid,uuid),tailo.v114_manage(text,uuid,text,jsonb),tailo.v114_student(text,text,jsonb),tailo.v114_verify(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tailo.v114_manage(text,uuid,text,jsonb),tailo.v114_student(text,text,jsonb),tailo.v114_verify(uuid) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('014_learning_completion');
COMMIT;
