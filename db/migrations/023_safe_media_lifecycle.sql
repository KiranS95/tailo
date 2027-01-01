BEGIN;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='022_public_design_gallery') THEN RAISE EXCEPTION 'Migration 022 required';END IF;END $$;
-- Staged replacement and exact-key retirement. Current media rows remain authoritative for playback.
CREATE TABLE tailo.learning_video_jobs(
 boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id),id uuid NOT NULL UNIQUE,
 lesson_id uuid NOT NULL,version_id uuid NOT NULL,branch_id uuid NOT NULL,kind text NOT NULL CHECK(kind IN ('full','preview')),
 object_key text NOT NULL UNIQUE,bytes integer NOT NULL CHECK(bytes BETWEEN 1 AND 26214400),
 duration_ms integer NOT NULL CHECK(duration_ms BETWEEN 1 AND 14400000),
 expected_id uuid,state text NOT NULL CHECK(state IN ('staged','active','queued','removed')),
 reason text NOT NULL DEFAULT '',actor uuid NOT NULL REFERENCES tailo.platform_users(id),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(boutique_id,id),
 CHECK(object_key='training/'||boutique_id::text||'/'||lesson_id::text||'/'||id::text||'.mp4')
);
CREATE UNIQUE INDEX learning_video_one_stage ON tailo.learning_video_jobs(boutique_id,lesson_id) WHERE state='staged';
CREATE INDEX learning_video_cleanup ON tailo.learning_video_jobs(boutique_id,version_id,state,updated_at);
ALTER TABLE tailo.learning_video_jobs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON tailo.learning_video_jobs FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
-- Both copies consume quota during staging; retired objects consume quota until confirmed absent.
CREATE OR REPLACE FUNCTION tailo.v117_used(p_b uuid) RETURNS bigint LANGUAGE sql SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT coalesce((SELECT sum(bytes) FROM tailo.learning_media WHERE boutique_id=p_b),0)
 +coalesce((SELECT sum(bytes) FROM tailo.learning_files WHERE boutique_id=p_b),0)
 +coalesce((SELECT sum(bytes) FROM tailo.learning_video_jobs WHERE boutique_id=p_b AND state IN ('staged','queued')),0)
$$;
CREATE OR REPLACE FUNCTION tailo.v107_media_valid(p_boutique uuid,p_lesson uuid,p_preview int) RETURNS boolean LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT NOT EXISTS(SELECT 1 FROM tailo.learning_video_jobs WHERE boutique_id=p_boutique AND lesson_id=p_lesson AND state='staged')
 AND EXISTS(SELECT 1 FROM tailo.learning_media f WHERE f.boutique_id=p_boutique AND f.lesson_id=p_lesson AND f.kind='full' AND f.state='ready' AND (p_preview=0 OR EXISTS(SELECT 1 FROM tailo.learning_media p WHERE p.boutique_id=f.boutique_id AND p.lesson_id=f.lesson_id AND p.kind='preview' AND p.state='ready' AND p.duration_ms<=p_preview*1000 AND p.duration_ms<f.duration_ms)))
$$;
CREATE FUNCTION tailo.v123_lesson_guard() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
BEGIN
 IF (TG_OP='DELETE' OR (NEW.kind IS DISTINCT FROM OLD.kind)) AND EXISTS(SELECT 1 FROM tailo.learning_video_jobs WHERE boutique_id=OLD.boutique_id AND lesson_id=OLD.id AND state='staged') THEN RAISE EXCEPTION 'upload_pending' USING ERRCODE='22023';END IF;
 IF TG_OP='DELETE' THEN RETURN OLD;END IF;RETURN NEW;
END $$;
CREATE TRIGGER lesson_staged_video_guard BEFORE UPDATE OF kind OR DELETE ON tailo.training_lessons FOR EACH ROW EXECUTE FUNCTION tailo.v123_lesson_guard();
-- Move an exact existing object into the durable cleanup queue before detaching its slot.
CREATE FUNCTION tailo.v123_queue(m tailo.learning_media,v uuid,br uuid,a uuid,why text) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
BEGIN
 INSERT INTO tailo.learning_video_jobs(boutique_id,id,lesson_id,version_id,branch_id,kind,object_key,bytes,duration_ms,state,reason,actor,created_at)
 VALUES(m.boutique_id,m.id,m.lesson_id,v,br,m.kind,m.object_key,m.bytes,m.duration_ms,'queued',why,a,m.created_at)
 ON CONFLICT(boutique_id,id) DO UPDATE SET state='queued',reason=excluded.reason,actor=excluded.actor,updated_at=clock_timestamp()
 WHERE learning_video_jobs.state='active' AND learning_video_jobs.object_key=excluded.object_key;
 IF NOT FOUND THEN RAISE EXCEPTION 'media_conflict' USING ERRCODE='22023';END IF;
 DELETE FROM tailo.learning_media WHERE boutique_id=m.boutique_id AND id=m.id;
END $$;
-- Internal media operations reached only through the authenticated worker allowlist or upload route.
CREATE FUNCTION tailo.v123_video(p_token text,b uuid,act text,d jsonb) RETURNS jsonb
LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;mid uuid;lid uuid;vid uuid;bid uuid;kind_v text;expected uuid;bytes_v int;dur int;preview int;
 j tailo.learning_video_jobs%ROWTYPE;m tailo.learning_media%ROWTYPE;old tailo.learning_media%ROWTYPE;
 l tailo.training_lessons%ROWTYPE;v tailo.training_course_versions%ROWTYPE;ids jsonb:='[]';why text;
BEGIN
 a=tailo.v103_require(p_token,b);PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE;a=tailo.v103_require(p_token,b);
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=b AND user_id=a AND membership_type='owner' AND status='active') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(d) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 mid=(d->>'mediaId')::uuid;
 IF act IN ('video_cleanup_prepare','video_cleanup_complete','video_abort') THEN
  SELECT * INTO j FROM tailo.learning_video_jobs WHERE boutique_id=b AND id=mid;
  IF NOT FOUND THEN
   IF act<>'video_cleanup_prepare' THEN RAISE EXCEPTION 'media_access_required' USING ERRCODE='42501';END IF;
   -- Legacy interrupted upload: protect ready media, and allow only expired pending draft rows.
   SELECT * INTO m FROM tailo.learning_media WHERE boutique_id=b AND id=mid AND state='pending';
   IF NOT FOUND THEN RAISE EXCEPTION 'media_access_required' USING ERRCODE='42501';END IF;
   SELECT * INTO l FROM tailo.training_lessons WHERE boutique_id=b AND id=m.lesson_id;
   SELECT * INTO v FROM tailo.training_course_versions WHERE boutique_id=b AND id=l.version_id;
   SELECT branch_id INTO bid FROM tailo.training_courses WHERE boutique_id=b AND id=v.course_id;
   IF v.status<>'draft' OR NOT tailo.v104_branch_allowed(a,b,bid,false) THEN RAISE EXCEPTION 'media_access_required' USING ERRCODE='42501';END IF;
   IF m.created_at>clock_timestamp()-interval '15 minutes' THEN RAISE EXCEPTION 'upload_pending' USING ERRCODE='22023';END IF;
   PERFORM tailo.v123_queue(m,v.id,bid,a,'expired legacy upload');
   SELECT * INTO j FROM tailo.learning_video_jobs WHERE boutique_id=b AND id=mid;
  END IF;
  IF NOT tailo.v104_branch_allowed(a,b,j.branch_id,false) OR j.state='active' OR EXISTS(SELECT 1 FROM tailo.learning_media WHERE boutique_id=b AND (id=j.id OR object_key=j.object_key)) THEN RAISE EXCEPTION 'media_access_required' USING ERRCODE='42501';END IF;
  IF act='video_cleanup_complete' THEN
   IF j.state NOT IN ('queued','removed') THEN RAISE EXCEPTION 'media_conflict' USING ERRCODE='22023';END IF;
   IF j.state='queued' THEN
    UPDATE tailo.learning_video_jobs SET state='removed',updated_at=clock_timestamp() WHERE boutique_id=b AND id=mid;
    INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(b,a,'learning.video_removed','learning_video',mid,jsonb_build_object('lessonId',j.lesson_id,'bytes',j.bytes));
   END IF;
   RETURN '{"ok":true}';
  END IF;
  IF j.state='staged' THEN
   IF act<>'video_abort' AND j.created_at>clock_timestamp()-interval '15 minutes' THEN RAISE EXCEPTION 'upload_pending' USING ERRCODE='22023';END IF;
   UPDATE tailo.learning_video_jobs SET state='queued',reason=CASE WHEN act='video_abort' THEN 'upload failed' ELSE 'expired staged upload' END,updated_at=clock_timestamp() WHERE boutique_id=b AND id=mid;
  END IF;
  RETURN jsonb_build_object('key',j.object_key,'lessonId',j.lesson_id,'id',j.id);
 END IF;
 IF act='video_probe' THEN
  SELECT * INTO m FROM tailo.learning_media WHERE boutique_id=b AND id=mid AND state='ready';
  IF NOT FOUND THEN RAISE EXCEPTION 'media_access_required' USING ERRCODE='42501';END IF;
  SELECT tc.branch_id INTO bid FROM tailo.training_lessons tl JOIN tailo.training_course_versions cv ON cv.boutique_id=tl.boutique_id AND cv.id=tl.version_id JOIN tailo.training_courses tc ON tc.boutique_id=cv.boutique_id AND tc.id=cv.course_id WHERE tl.boutique_id=b AND tl.id=m.lesson_id;
  IF NOT tailo.v104_branch_allowed(a,b,bid,false) THEN RAISE EXCEPTION 'media_access_required' USING ERRCODE='42501';END IF;
  RETURN jsonb_build_object('key',m.object_key,'bytes',m.bytes,'lessonId',m.lesson_id,'id',m.id);
 END IF;
 IF act='video_activate' THEN
  SELECT * INTO j FROM tailo.learning_video_jobs WHERE boutique_id=b AND id=mid;
  IF NOT FOUND THEN RAISE EXCEPTION 'media_access_required' USING ERRCODE='42501';END IF;
  IF j.state='active' AND EXISTS(SELECT 1 FROM tailo.learning_media WHERE boutique_id=b AND id=mid AND state='ready') THEN RETURN jsonb_build_object('ok',true,'cleanupIds','[]'::jsonb);END IF;
  IF j.state<>'staged' THEN RAISE EXCEPTION 'media_conflict' USING ERRCODE='22023';END IF;
  lid=j.lesson_id;kind_v=j.kind;expected=j.expected_id;bytes_v=j.bytes;dur=j.duration_ms;
 ELSIF act='video_remove' THEN
  SELECT * INTO m FROM tailo.learning_media WHERE boutique_id=b AND id=mid AND state='ready';
  IF NOT FOUND THEN RAISE EXCEPTION 'media_access_required' USING ERRCODE='42501';END IF;
  lid=m.lesson_id;kind_v=m.kind;expected=m.id;
 ELSE
  lid=(d->>'lessonId')::uuid;kind_v=d->>'kind';expected=(d->>'expectedMediaId')::uuid;
  bytes_v=(d->>'bytes')::int;dur=(d->>'durationMs')::int;
 END IF;
 SELECT * INTO l FROM tailo.training_lessons WHERE boutique_id=b AND id=lid AND kind='video';
 IF NOT FOUND THEN RAISE EXCEPTION 'lesson_access_required' USING ERRCODE='42501';END IF;
 SELECT * INTO v FROM tailo.training_course_versions WHERE boutique_id=b AND id=l.version_id;
 vid=v.id;SELECT branch_id INTO bid FROM tailo.training_courses WHERE boutique_id=b AND id=v.course_id;
 IF v.status<>'draft' OR NOT tailo.v104_branch_allowed(a,b,bid,act<>'video_remove') THEN RAISE EXCEPTION 'draft_required' USING ERRCODE='42501';END IF;
 IF act<>'video_remove' THEN PERFORM tailo.v112_guard(p_token,b,'training');END IF;
 IF kind_v IS NULL OR kind_v NOT IN ('full','preview') THEN RAISE EXCEPTION 'invalid_media' USING ERRCODE='22023';END IF;
 IF EXISTS(SELECT 1 FROM tailo.learning_media WHERE boutique_id=b AND lesson_id=lid AND state='pending') OR EXISTS(SELECT 1 FROM tailo.learning_video_jobs WHERE boutique_id=b AND lesson_id=lid AND state='staged' AND (act<>'video_activate' OR id<>mid)) THEN RAISE EXCEPTION 'upload_pending' USING ERRCODE='22023';END IF;
 SELECT * INTO old FROM tailo.learning_media WHERE boutique_id=b AND lesson_id=lid AND kind=kind_v AND state='ready';
 IF old.id IS DISTINCT FROM expected THEN RAISE EXCEPTION 'media_changed' USING ERRCODE='22023';END IF;
 IF act='video_remove' THEN
  IF d->'confirmed' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'confirmation_required' USING ERRCODE='22023';END IF;
  FOR m IN SELECT * FROM tailo.learning_media WHERE boutique_id=b AND lesson_id=lid AND (kind_v='full' OR kind=kind_v) LOOP
   PERFORM tailo.v123_queue(m,vid,bid,a,'draft removal');ids=ids||jsonb_build_array(m.id);
  END LOOP;
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(b,a,'learning.video_detached','lesson',lid,jsonb_build_object('kind',kind_v,'mediaId',mid));
  RETURN jsonb_build_object('ok',true,'cleanupIds',ids);
 END IF;
 IF act='video_check' THEN
  IF kind_v='preview' AND (coalesce(l.preview_override,v.preview_seconds)=0 OR NOT EXISTS(SELECT 1 FROM tailo.learning_media WHERE boutique_id=b AND lesson_id=lid AND kind='full' AND state='ready')) THEN RAISE EXCEPTION 'invalid_preview' USING ERRCODE='22023';END IF;
  RETURN '{"ok":true}';
 END IF;
 IF act NOT IN ('video_stage','video_activate') OR mid IS NULL OR bytes_v IS NULL OR bytes_v NOT BETWEEN 1 AND 26214400 OR dur IS NULL OR dur NOT BETWEEN 1 AND 14400000 THEN RAISE EXCEPTION 'invalid_media' USING ERRCODE='22023';END IF;
 preview=coalesce(l.preview_override,v.preview_seconds);
 IF kind_v='preview' AND (preview=0 OR dur>preview*1000 OR NOT EXISTS(SELECT 1 FROM tailo.learning_media WHERE boutique_id=b AND lesson_id=lid AND kind='full' AND state='ready' AND duration_ms>dur)) THEN RAISE EXCEPTION 'invalid_preview' USING ERRCODE='22023';END IF;
 IF act='video_stage' THEN
  IF EXISTS(SELECT 1 FROM tailo.learning_media WHERE id=mid) OR EXISTS(SELECT 1 FROM tailo.learning_video_jobs WHERE id=mid) THEN RAISE EXCEPTION 'media_conflict' USING ERRCODE='22023';END IF;
  IF tailo.v117_used(b)+bytes_v>coalesce((SELECT max_bytes FROM tailo.learning_storage_quota WHERE boutique_id=b),262144000) THEN RAISE EXCEPTION 'quota_exceeded' USING ERRCODE='22023';END IF;
  INSERT INTO tailo.learning_video_jobs(boutique_id,id,lesson_id,version_id,branch_id,kind,object_key,bytes,duration_ms,expected_id,state,actor)
  VALUES(b,mid,lid,vid,bid,kind_v,'training/'||b::text||'/'||lid::text||'/'||mid::text||'.mp4',bytes_v,dur,expected,'staged',a) RETURNING * INTO j;
  RETURN jsonb_build_object('key',j.object_key,'id',j.id,'lessonId',j.lesson_id);
 END IF;
 -- Activation occurs only after worker confirms matching R2 bytes. Retire the old preview when the full video changes.
 IF j.version_id<>vid OR j.branch_id<>bid THEN RAISE EXCEPTION 'media_changed' USING ERRCODE='22023';END IF;
 FOR m IN SELECT * FROM tailo.learning_media WHERE boutique_id=b AND lesson_id=lid AND (kind_v='full' OR kind=kind_v) LOOP
  PERFORM tailo.v123_queue(m,vid,bid,a,'draft replacement');ids=ids||jsonb_build_array(m.id);
 END LOOP;
 INSERT INTO tailo.learning_media(boutique_id,lesson_id,kind,id,object_key,bytes,duration_ms,state)
 VALUES(b,lid,kind_v,mid,j.object_key,j.bytes,j.duration_ms,'ready');
 UPDATE tailo.learning_video_jobs SET state='active',updated_at=clock_timestamp() WHERE boutique_id=b AND id=mid;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details) VALUES(b,a,'learning.video_activated','lesson',lid,jsonb_build_object('kind',kind_v,'id',mid,'replaced',expected,'retired',ids));
 RETURN jsonb_build_object('ok',true,'cleanupIds',ids);
END $$;

ALTER FUNCTION tailo.v107_manage(text,uuid,text,jsonb) RENAME TO v107_manage_pre123;
REVOKE ALL ON FUNCTION tailo.v107_manage_pre123(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v107_manage(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE r jsonb;vid uuid;
BEGIN
 IF p_action IN ('video_check','video_stage','video_activate','video_abort','video_remove','video_probe','video_cleanup_prepare','video_cleanup_complete') THEN
  RETURN tailo.v123_video(p_token,p_boutique,p_action,p_data);
 END IF;
 IF p_action IN ('media_reserve','media_ready','media_abort') THEN
  -- Preserve the old internal route for migration regressions, but never reuse a retired object reference or race a staged replacement.
  PERFORM tailo.v103_require(p_token,p_boutique);PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;PERFORM tailo.v103_require(p_token,p_boutique);
  IF EXISTS(SELECT 1 FROM tailo.learning_video_jobs WHERE boutique_id=p_boutique AND (id=(p_data->>'mediaId')::uuid OR (lesson_id=(p_data->>'lessonId')::uuid AND state='staged'))) THEN RAISE EXCEPTION 'upload_pending' USING ERRCODE='22023';END IF;
 END IF;
 r=tailo.v107_manage_pre123(p_token,p_boutique,p_action,p_data);
 IF p_action='media_list' THEN
  vid=(p_data->>'versionId')::uuid;
  r=r||jsonb_build_object('media',(SELECT coalesce(jsonb_agg(z ORDER BY z.lesson_id,z.kind),'[]') FROM (
   SELECT m.id,m.lesson_id,m.kind,m.bytes,m.duration_ms,m.state,m.created_at,(m.state='pending' AND m.created_at<=clock_timestamp()-interval '15 minutes') cleanup_allowed
   FROM tailo.learning_media m JOIN tailo.training_lessons l ON l.boutique_id=m.boutique_id AND l.id=m.lesson_id WHERE m.boutique_id=p_boutique AND l.version_id=vid) z),
   'jobs',(SELECT coalesce(jsonb_agg(z ORDER BY z.updated_at DESC),'[]') FROM (SELECT id,lesson_id,kind,bytes,state,reason,created_at,updated_at,(state='queued' OR (state='staged' AND created_at<=clock_timestamp()-interval '15 minutes')) cleanup_allowed
   FROM tailo.learning_video_jobs WHERE boutique_id=p_boutique AND version_id=vid AND state IN ('staged','queued') ORDER BY updated_at DESC LIMIT 100) z),
   'history',(SELECT coalesce(jsonb_agg(z ORDER BY z.updated_at DESC),'[]') FROM (SELECT id,lesson_id,kind,bytes,reason,updated_at FROM tailo.learning_video_jobs WHERE boutique_id=p_boutique AND version_id=vid AND state='removed' ORDER BY updated_at DESC LIMIT 20) z));
 END IF;
 RETURN r;
END $$;
REVOKE ALL ON FUNCTION tailo.v123_lesson_guard(),tailo.v123_queue(tailo.learning_media,uuid,uuid,uuid,text),tailo.v123_video(text,uuid,text,jsonb),tailo.v107_manage(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v107_manage(text,uuid,text,jsonb) TO tailo_boutique_runtime;

-- Retain every photo referenced by any saved design version or current/historical garment snapshot.
CREATE FUNCTION tailo.v123_photo_unused(b uuid,i uuid) RETURNS boolean LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT NOT EXISTS(SELECT 1 FROM tailo.stitching_design_versions d CROSS JOIN LATERAL jsonb_array_elements(d.parts) p CROSS JOIN LATERAL jsonb_array_elements(p.value->'options') o WHERE d.boutique_id=b AND lower(o.value->>'imageId')=i::text)
 AND NOT EXISTS(SELECT 1 FROM tailo.stitching_items x CROSS JOIN LATERAL jsonb_array_elements(coalesce(nullif(x.design_snapshot->'options','null'::jsonb),'[]'::jsonb)) o WHERE x.boutique_id=b AND lower(o.value->>'imageId')=i::text)
 AND NOT EXISTS(SELECT 1 FROM tailo.stitching_draft_amendments x CROSS JOIN LATERAL jsonb_array_elements(coalesce(nullif(x.before_item->'design_snapshot'->'options','null'::jsonb),'[]'::jsonb)||coalesce(nullif(x.after_item->'design_snapshot'->'options','null'::jsonb),'[]'::jsonb)) o WHERE x.boutique_id=b AND lower(o.value->>'imageId')=i::text)
$$;
ALTER FUNCTION tailo.v105_orders(text,uuid,text,jsonb) RENAME TO v105_orders_pre123;
REVOKE ALL ON FUNCTION tailo.v105_orders_pre123(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v105_orders(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;i uuid;
BEGIN
 IF p_action NOT IN ('unused_design_photos','unused_design_photo_delete') THEN RETURN tailo.v105_orders_pre123(p_token,p_boutique,p_action,p_data);END IF;
 a=tailo.v103_require(p_token,p_boutique);PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;a=tailo.v103_require(p_token,p_boutique);
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a AND status='active' AND membership_type='owner') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF p_action='unused_design_photos' THEN
  RETURN (SELECT coalesce(jsonb_agg(z ORDER BY z.created_at),'[]') FROM (SELECT id,created_at,length(jpeg) encoded_bytes FROM tailo.stitching_design_images WHERE boutique_id=p_boutique AND created_at<=clock_timestamp()-interval '24 hours' AND tailo.v123_photo_unused(p_boutique,id) ORDER BY created_at LIMIT 100) z);
 END IF;
 i=(p_data->>'imageId')::uuid;
 IF p_data->'confirmed' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'confirmation_required' USING ERRCODE='22023';END IF;
 DELETE FROM tailo.stitching_design_images WHERE boutique_id=p_boutique AND id=i AND created_at<=clock_timestamp()-interval '24 hours' AND tailo.v123_photo_unused(p_boutique,i);
 IF NOT FOUND THEN RAISE EXCEPTION 'photo_in_use_or_recent' USING ERRCODE='22023';END IF;
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(p_boutique,a,'stitching.unused_photo_removed','design_image',i);
 RETURN '{"ok":true}';
END $$;
REVOKE ALL ON FUNCTION tailo.v123_photo_unused(uuid,uuid),tailo.v105_orders(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v105_orders(text,uuid,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('023_safe_media_lifecycle');
COMMIT;
