-- V115: verified-recipient event inbox, per-portal session revocation, scoped audit metadata.
BEGIN;
SET LOCAL search_path=tailo,pg_catalog,pg_temp;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='018_advanced_commerce') THEN RAISE EXCEPTION 'Migration 018 required';END IF;END $$;
CREATE TABLE tailo.event_notice_settings(
 boutique_id uuid PRIMARY KEY REFERENCES tailo.boutiques(id),
 customer_enabled boolean NOT NULL DEFAULT true,student_enabled boolean NOT NULL DEFAULT true,
 revision integer NOT NULL DEFAULT 1 CHECK(revision>0),actor uuid NOT NULL REFERENCES tailo.platform_users(id),updated_at timestamptz NOT NULL DEFAULT now()
);
-- Recipient AND tenant profile are captured, so linking a different account does not transfer notices.
CREATE TABLE tailo.event_notices(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),boutique_id uuid NOT NULL REFERENCES tailo.boutiques(id),
 recipient uuid NOT NULL REFERENCES tailo.platform_users(id),portal text NOT NULL CHECK(portal IN ('customer','student')),
 profile_id uuid, event_code text NOT NULL CHECK(event_code IN ('registration_pending','registration_approved','registration_rejected','registration_revoked','request_accepted','request_rejected','request_withdrawn','stitch_confirmed','stitch_cancelled','stitch_reopened','stitch_progress','stitch_delivered','stitch_rescheduled','stitch_hold','shop_reserved','shop_paid','shop_collected','shop_cancelled','shop_returned','shop_refund','customer_payment','customer_refund','enrolled','enrollment_changed','fee_payment','fee_refund','assessment_graded','assessment_returned','certificate_issued','certificate_revoked')),
 entity_type text NOT NULL CHECK(entity_type IN ('registration','request','stitching','shop','enrollment','assessment','certificate')),
 entity_id uuid NOT NULL,occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),read_at timestamptz,
 CHECK((profile_id IS NULL)=(entity_type='registration')),CHECK(entity_type<>'registration' OR portal='customer')
);
CREATE INDEX event_notice_inbox ON tailo.event_notices(recipient,portal,boutique_id,occurred_at DESC,id);
CREATE INDEX event_notice_history ON tailo.event_notices(boutique_id,portal,occurred_at DESC);
CREATE INDEX event_notice_unread ON tailo.event_notices(recipient,portal,boutique_id,occurred_at DESC) WHERE read_at IS NULL;
CREATE INDEX v119_learner_session_user ON tailo.learner_sessions(user_id);
CREATE INDEX v119_customer_session_user ON tailo.customer_sessions(user_id);
ALTER TABLE tailo.event_notice_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE tailo.event_notices ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON tailo.event_notices,tailo.event_notice_settings FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
-- Internal insert helpers; never granted to runtime. No amounts, notes, grades, links or contact details in notices.
CREATE FUNCTION tailo.v119_customer_notice(b uuid,c uuid,code text,et text,eid uuid) RETURNS void
 LANGUAGE sql SET search_path=pg_catalog,tailo,pg_temp AS $$
 INSERT INTO tailo.event_notices(boutique_id,recipient,portal,profile_id,event_code,entity_type,entity_id)
 SELECT $1,r.user_id,'customer',$2,$3,$4,$5 FROM tailo.customer_registrations r
 JOIN tailo.boutique_customers bc ON bc.boutique_id=r.boutique_id AND bc.id=r.customer_id AND bc.user_id=r.user_id AND bc.status='active'
 JOIN tailo.platform_users u ON u.id=r.user_id AND u.status='active'
 WHERE r.boutique_id=$1 AND r.customer_id=$2 AND r.state='approved'
 AND coalesce((SELECT customer_enabled FROM tailo.event_notice_settings WHERE boutique_id=$1),true)
$$;
CREATE FUNCTION tailo.v119_student_notice(b uuid,e uuid,code text,et text,eid uuid) RETURNS void
 LANGUAGE sql SET search_path=pg_catalog,tailo,pg_temp AS $$
 INSERT INTO tailo.event_notices(boutique_id,recipient,portal,profile_id,event_code,entity_type,entity_id)
 SELECT $1,la.user_id,'student',en.student_id,$3,$4,$5 FROM tailo.training_enrollments en
 JOIN tailo.training_students st ON st.boutique_id=en.boutique_id AND st.id=en.student_id AND st.active
 JOIN tailo.learner_access la ON la.boutique_id=en.boutique_id AND la.student_id=en.student_id AND la.state='accepted'
 JOIN tailo.platform_users u ON u.id=la.user_id AND u.status='active'
 WHERE en.boutique_id=$1 AND en.id=$2
 AND coalesce((SELECT student_enabled FROM tailo.event_notice_settings WHERE boutique_id=$1),true)
$$;
-- Row triggers run within existing authorized business writes, and insert only on actual transitions.
CREATE FUNCTION tailo.v119_event_trigger() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE n jsonb:=to_jsonb(NEW);o jsonb; b uuid:=(n->>'boutique_id')::uuid;c uuid;e uuid; xid uuid;code text;et text;
BEGIN
 IF TG_OP='UPDATE' THEN o=to_jsonb(OLD);END IF;
 IF TG_TABLE_NAME='customer_registrations' THEN
  IF TG_OP='INSERT' OR n->>'state' IS DISTINCT FROM o->>'state' THEN
   IF coalesce((SELECT customer_enabled FROM tailo.event_notice_settings WHERE boutique_id=b),true) THEN
    INSERT INTO tailo.event_notices(boutique_id,recipient,portal,profile_id,event_code,entity_type,entity_id)
    VALUES(b,(n->>'user_id')::uuid,'customer',NULL,'registration_'||(n->>'state'),'registration',(n->>'user_id')::uuid);
   END IF;
  END IF;
  RETURN NEW;
 ELSIF TG_TABLE_NAME='customer_requests' THEN
  IF TG_OP='UPDATE' AND n->>'state' IS DISTINCT FROM o->>'state' AND n->>'state' IN ('accepted','rejected','withdrawn') THEN
   c=(n->>'customer_id')::uuid;code='request_'||(n->>'state');et='request';xid=(n->>'id')::uuid;
  END IF;
 ELSIF TG_TABLE_NAME='stitching_orders' THEN
  c=(n->>'customer_id')::uuid;xid=(n->>'id')::uuid;et='stitching';
  IF TG_OP='INSERT' AND (n->>'confirmed')::boolean THEN code='stitch_confirmed';
  ELSIF TG_OP='UPDATE' THEN
   IF n->>'cancelled' IS DISTINCT FROM o->>'cancelled' THEN code=CASE WHEN (n->>'cancelled')::boolean THEN 'stitch_cancelled' ELSE 'stitch_reopened' END;
   ELSIF (n->>'confirmed')::boolean AND n->>'confirmed' IS DISTINCT FROM o->>'confirmed' THEN code='stitch_confirmed';END IF;
  END IF;
 ELSIF TG_TABLE_NAME='stitching_items' THEN
  IF TG_OP='UPDATE' THEN
   c=(n->>'customer_id')::uuid;xid=(n->>'order_id')::uuid;et='stitching';
   IF (n->>'delivered')::boolean AND n->>'delivered' IS DISTINCT FROM o->>'delivered' THEN code='stitch_delivered';
   ELSIF n->>'due' IS DISTINCT FROM o->>'due' THEN code='stitch_rescheduled';
   ELSIF n->>'on_hold' IS DISTINCT FROM o->>'on_hold' THEN code='stitch_hold';
   ELSIF n->>'stage' IS DISTINCT FROM o->>'stage' THEN code='stitch_progress';END IF;
  END IF;
 ELSIF TG_TABLE_NAME='stitching_payments' THEN
  xid=(n->>'order_id')::uuid;et='stitching';SELECT customer_id INTO c FROM tailo.stitching_orders WHERE boutique_id=b AND id=xid;
  code=CASE WHEN (n->>'amount')::bigint>0 THEN 'customer_payment' ELSE 'customer_refund' END;
 ELSIF TG_TABLE_NAME='shop_orders' THEN
  c=(n->>'customer_id')::uuid;xid=(n->>'id')::uuid;et='shop';
  IF TG_OP='INSERT' OR n->>'state' IS DISTINCT FROM o->>'state' THEN code='shop_'||(n->>'state');END IF;
 ELSIF TG_TABLE_NAME='shop_returns' THEN
  -- Trigger on total finalization, including zero-price return (UPDATE always issued).
  xid=(n->>'order_id')::uuid;et='shop';SELECT customer_id INTO c FROM tailo.shop_orders WHERE boutique_id=b AND id=xid;code='shop_refund';
 ELSIF TG_TABLE_NAME='training_enrollments' THEN
  e=(n->>'id')::uuid;xid=e;et='enrollment';
  IF TG_OP='INSERT' THEN code='enrolled';
  ELSIF n->>'state' IS DISTINCT FROM o->>'state' OR n->>'start_date' IS DISTINCT FROM o->>'start_date' OR n->>'end_date' IS DISTINCT FROM o->>'end_date' OR n->>'batch_id' IS DISTINCT FROM o->>'batch_id' THEN code='enrollment_changed';END IF;
 ELSIF TG_TABLE_NAME='training_payments' THEN
  e=(n->>'enrollment_id')::uuid;xid=e;et='enrollment';code=CASE WHEN (n->>'amount')::bigint>0 THEN 'fee_payment' ELSE 'fee_refund' END;
 ELSIF TG_TABLE_NAME='learning_submissions' THEN
  e=(n->>'enrollment_id')::uuid;xid=e;et='assessment';
  IF n->>'state' IN ('graded','returned') AND (TG_OP='INSERT' OR n->>'state' IS DISTINCT FROM o->>'state' OR n->>'score' IS DISTINCT FROM o->>'score' OR n->>'feedback' IS DISTINCT FROM o->>'feedback') THEN code='assessment_'||(n->>'state');END IF;
 ELSIF TG_TABLE_NAME='training_certificates' THEN
  e=(n->>'enrollment_id')::uuid;xid=e;et='certificate';
  IF TG_OP='INSERT' THEN code='certificate_issued';
  ELSIF n->>'revoked_at' IS NOT NULL AND o->>'revoked_at' IS NULL THEN code='certificate_revoked';END IF;
 END IF;
 IF c IS NOT NULL AND code IS NOT NULL THEN PERFORM tailo.v119_customer_notice(b,c,code,et,xid);
 ELSIF e IS NOT NULL AND code IS NOT NULL THEN PERFORM tailo.v119_student_notice(b,e,code,et,xid);END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER v119_registration AFTER INSERT OR UPDATE ON tailo.customer_registrations FOR EACH ROW EXECUTE FUNCTION tailo.v119_event_trigger();
CREATE TRIGGER v119_requests AFTER UPDATE ON tailo.customer_requests FOR EACH ROW EXECUTE FUNCTION tailo.v119_event_trigger();
CREATE TRIGGER v119_stitch_order AFTER INSERT OR UPDATE ON tailo.stitching_orders FOR EACH ROW EXECUTE FUNCTION tailo.v119_event_trigger();
CREATE TRIGGER v119_stitch_item AFTER UPDATE ON tailo.stitching_items FOR EACH ROW EXECUTE FUNCTION tailo.v119_event_trigger();
CREATE TRIGGER v119_stitch_payment AFTER INSERT ON tailo.stitching_payments FOR EACH ROW EXECUTE FUNCTION tailo.v119_event_trigger();
CREATE TRIGGER v119_shop_order AFTER INSERT OR UPDATE ON tailo.shop_orders FOR EACH ROW EXECUTE FUNCTION tailo.v119_event_trigger();
CREATE TRIGGER v119_shop_return AFTER UPDATE OF total ON tailo.shop_returns FOR EACH ROW EXECUTE FUNCTION tailo.v119_event_trigger();
CREATE TRIGGER v119_enrollment AFTER INSERT OR UPDATE ON tailo.training_enrollments FOR EACH ROW EXECUTE FUNCTION tailo.v119_event_trigger();
CREATE TRIGGER v119_fee AFTER INSERT ON tailo.training_payments FOR EACH ROW EXECUTE FUNCTION tailo.v119_event_trigger();
CREATE TRIGGER v119_assessment AFTER INSERT OR UPDATE ON tailo.learning_submissions FOR EACH ROW EXECUTE FUNCTION tailo.v119_event_trigger();
CREATE TRIGGER v119_certificate AFTER INSERT OR UPDATE ON tailo.training_certificates FOR EACH ROW EXECUTE FUNCTION tailo.v119_event_trigger();

-- Session controls are restricted to the authenticated portal and current user, not arbitrary account IDs.
CREATE FUNCTION tailo.v119_session_control(a uuid,p_token text,p_portal text,act text) RETURNS jsonb
 LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE tbl text;n bigint;ex timestamptz;
BEGIN
 tbl=CASE p_portal WHEN 'admin' THEN 'admin_sessions' WHEN 'boutique' THEN 'boutique_sessions' WHEN 'student' THEN 'learner_sessions' WHEN 'customer' THEN 'customer_sessions' END;
 IF a IS NULL OR tbl IS NULL THEN RAISE EXCEPTION 'session_required' USING ERRCODE='28000';END IF;
 IF act='revoke_others' THEN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_portal||':'||a::text,119));
  EXECUTE format('SELECT expires_at FROM tailo.%I WHERE user_id=$1 AND token_hash=$2 AND expires_at>clock_timestamp()',tbl) INTO ex USING a,p_token;
  IF ex IS NULL THEN RAISE EXCEPTION 'session_required' USING ERRCODE='28000';END IF;
  EXECUTE format('DELETE FROM tailo.%I WHERE user_id=$1 AND token_hash<>$2 AND expires_at>clock_timestamp()',tbl) USING a,p_token;
  GET DIAGNOSTICS n=ROW_COUNT;
  INSERT INTO tailo.audit_events(actor_user_id,event_type,entity_type,entity_id,details) VALUES(a,p_portal||'.sessions_revoked','platform_user',a,jsonb_build_object('count',n));
  RETURN jsonb_build_object('revoked',n);
 ELSIF act='sessions' THEN
  EXECUTE format('SELECT count(*) FILTER(WHERE token_hash<>$2),max(expires_at) FILTER(WHERE token_hash=$2) FROM tailo.%I WHERE user_id=$1 AND expires_at>clock_timestamp()',tbl) INTO n,ex USING a,p_token;
  RETURN jsonb_build_object('otherSessions',n,'currentExpires',ex);
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
-- Audit metadata only: no token hashes, request bodies, audit details or free-text reasons.
CREATE FUNCTION tailo.v119_audit(b uuid, data jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE d1 date;d2 date;off_v int;q text;today date:=(now() at time zone 'Asia/Kolkata')::date;
BEGIN
 d1=coalesce((data->>'from')::date,today-30);d2=coalesce((data->>'to')::date,today);off_v=coalesce((data->>'offset')::int,0);q=lower(coalesce(data->>'search',''));
 IF d1>d2 OR d2>today OR d1<date '2000-01-01' OR d2-d1>366 OR off_v NOT BETWEEN 0 AND 1000000 OR length(q)>100 THEN RAISE EXCEPTION 'invalid_filter' USING ERRCODE='22023';END IF;
 RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT ev.id,ev.event_type,ev.entity_type,ev.entity_id,ev.occurred_at,bu.name boutique,u.display_name actor
 FROM tailo.audit_events ev LEFT JOIN tailo.boutiques bu ON bu.id=ev.boutique_id LEFT JOIN tailo.platform_users u ON u.id=ev.actor_user_id
 WHERE (b IS NULL OR ev.boutique_id=b) AND ev.occurred_at>=d1::timestamp at time zone 'Asia/Kolkata' AND ev.occurred_at<(d2+1)::timestamp at time zone 'Asia/Kolkata'
 AND (strpos(lower(ev.event_type),q)>0 OR strpos(lower(ev.entity_type),q)>0) ORDER BY ev.occurred_at DESC,ev.id LIMIT 101 OFFSET off_v) z);
END $$;
CREATE FUNCTION tailo.v119_admin(p_token text,act text,d jsonb) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;BEGIN
 a=tailo.v102_require_admin(p_token);
 IF act IN ('sessions','revoke_others') THEN RETURN tailo.v119_session_control(a,p_token,'admin',act);END IF;
 IF act='audit' THEN RETURN tailo.v119_audit(nullif(d->>'boutiqueId','')::uuid,d);END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';END $$;
CREATE FUNCTION tailo.v119_workspace(p_token text,b uuid,act text,d jsonb) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;own boolean;v int;ce boolean;se boolean;
BEGIN
 a=tailo.v103_require(p_token,b);
 IF act IN ('sessions','revoke_others') THEN RETURN tailo.v119_session_control(a,p_token,'boutique',act);END IF;
 SELECT membership_type='owner' INTO own FROM tailo.boutique_memberships WHERE boutique_id=b AND user_id=a AND status='active';
 IF own IS DISTINCT FROM true THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF act='audit' THEN RETURN tailo.v119_audit(b,d);END IF;
 IF act='notice_settings' THEN
  RETURN coalesce((SELECT jsonb_build_object('customer',customer_enabled,'student',student_enabled,'revision',revision) FROM tailo.event_notice_settings WHERE boutique_id=b),jsonb_build_object('customer',true,'student',true,'revision',0));
 ELSIF act='notice_save' THEN
  PERFORM 1 FROM tailo.boutiques WHERE id=b FOR UPDATE;a=tailo.v103_require(p_token,b);
  IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=b AND user_id=a AND status='active' AND membership_type='owner') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
  SELECT revision INTO v FROM tailo.event_notice_settings WHERE boutique_id=b;
  IF (d->>'revision')::int IS DISTINCT FROM coalesce(v,0) THEN RAISE EXCEPTION 'settings_changed' USING ERRCODE='22023';END IF;
  IF jsonb_typeof(d->'customer') IS DISTINCT FROM 'boolean' OR jsonb_typeof(d->'student') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_settings' USING ERRCODE='22023';END IF;
  ce=(d->>'customer')::boolean;se=(d->>'student')::boolean;
  INSERT INTO tailo.event_notice_settings VALUES(b,ce,se,1,a,clock_timestamp()) ON CONFLICT(boutique_id) DO UPDATE SET customer_enabled=excluded.customer_enabled,student_enabled=excluded.student_enabled,revision=tailo.event_notice_settings.revision+1,actor=a,updated_at=clock_timestamp();
  INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id) VALUES(b,a,'platform.notification_settings','boutique',b);
  RETURN jsonb_build_object('customer',ce,'student',se,'revision',coalesce(v,0)+1);
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
-- Read eligibility is evaluated AGAIN on every request, so unlinking, revoking or deactivation removes access.
CREATE FUNCTION tailo.v119_notice_visible(a uuid,portal_v text,b uuid)
 RETURNS SETOF tailo.event_notices LANGUAGE sql STABLE SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT n.* FROM tailo.event_notices n JOIN tailo.boutiques bt ON bt.id=n.boutique_id AND bt.status='active'
 WHERE n.recipient=a AND n.portal=portal_v AND (b IS NULL OR n.boutique_id=b) AND (
 (portal_v='customer' AND EXISTS(SELECT 1 FROM tailo.customer_registrations r WHERE r.boutique_id=n.boutique_id AND r.user_id=a AND (
 n.entity_type='registration' OR (r.state='approved' AND r.customer_id=n.profile_id AND EXISTS(SELECT 1 FROM tailo.boutique_customers bc WHERE bc.boutique_id=r.boutique_id AND bc.id=r.customer_id AND bc.user_id=a AND bc.status='active')))))
 OR (portal_v='student' AND EXISTS(SELECT 1 FROM tailo.learner_access la JOIN tailo.training_students st ON st.boutique_id=la.boutique_id AND st.id=la.student_id AND st.active
 WHERE la.boutique_id=n.boutique_id AND la.student_id=n.profile_id AND la.user_id=a AND la.state='accepted')))
$$;
CREATE FUNCTION tailo.v119_inbox(a uuid,portal_v text,b uuid,act text,d jsonb) RETURNS jsonb
 LANGUAGE plpgsql SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE off_v int; x uuid;n bigint;
BEGIN
 IF a IS NULL THEN RAISE EXCEPTION 'session_required' USING ERRCODE='28000';END IF;
 IF act='notices' THEN
  off_v=coalesce((d->>'offset')::int,0);
  IF off_v NOT BETWEEN 0 AND 1000000 THEN RAISE EXCEPTION 'invalid_filter' USING ERRCODE='22023';END IF;
  RETURN jsonb_build_object('unread',(SELECT count(*) FROM tailo.v119_notice_visible(a,portal_v,b) v WHERE v.read_at IS NULL),
  'items',(SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT v.id,v.event_code,v.entity_type,v.occurred_at,v.read_at,bt.name boutique FROM tailo.v119_notice_visible(a,portal_v,b) v JOIN tailo.boutiques bt ON bt.id=v.boutique_id ORDER BY occurred_at DESC,id DESC LIMIT 51 OFFSET off_v) z));
 ELSIF act='read_notice' THEN
  x=(d->>'id')::uuid;
  IF NOT EXISTS(SELECT 1 FROM tailo.v119_notice_visible(a,portal_v,b) v WHERE v.id=x) THEN RAISE EXCEPTION 'notice_access_required' USING ERRCODE='42501';END IF;
  UPDATE tailo.event_notices SET read_at=coalesce(read_at,clock_timestamp()) WHERE id=x AND recipient=a AND portal=portal_v;
  RETURN '{"ok":true}';
 ELSIF act='read_all' THEN
  UPDATE tailo.event_notices SET read_at=clock_timestamp() WHERE id IN (SELECT v.id FROM tailo.v119_notice_visible(a,portal_v,b) v WHERE v.read_at IS NULL);
  GET DIAGNOSTICS n=ROW_COUNT;RETURN jsonb_build_object('marked',n);
 END IF;
 RAISE EXCEPTION 'invalid_action' USING ERRCODE='22023';
END $$;
CREATE FUNCTION tailo.v119_student(p_token text,act text,d jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;BEGIN a=tailo.v107_user(p_token);IF a IS NULL THEN RAISE EXCEPTION 'session_required' USING ERRCODE='28000';END IF;
 IF act IN ('sessions','revoke_others') THEN RETURN tailo.v119_session_control(a,p_token,'student',act);END IF;
 RETURN tailo.v119_inbox(a,'student',NULL,act,d);END $$;
CREATE FUNCTION tailo.v119_customer(p_token text,slug_v text,act text,d jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;b uuid;BEGIN a=tailo.v113_customer_user(p_token);IF a IS NULL THEN RAISE EXCEPTION 'session_required' USING ERRCODE='28000';END IF;
 IF act IN ('sessions','revoke_others') THEN RETURN tailo.v119_session_control(a,p_token,'customer',act);END IF;
 SELECT id INTO b FROM tailo.boutiques WHERE slug=slug_v AND status='active';IF b IS NULL THEN RAISE EXCEPTION 'store_not_available' USING ERRCODE='42501';END IF;
 RETURN tailo.v119_inbox(a,'customer',b,act,d);END $$;
-- Limit public function execution; roles only receive their own authentication-mediated entry points.
REVOKE ALL ON FUNCTION tailo.v119_customer_notice(uuid,uuid,text,text,uuid),tailo.v119_student_notice(uuid,uuid,text,text,uuid),tailo.v119_event_trigger(),tailo.v119_session_control(uuid,text,text,text),tailo.v119_audit(uuid,jsonb),tailo.v119_notice_visible(uuid,text,uuid),tailo.v119_inbox(uuid,text,uuid,text,jsonb),tailo.v119_admin(text,text,jsonb),tailo.v119_workspace(text,uuid,text,jsonb),tailo.v119_student(text,text,jsonb),tailo.v119_customer(text,text,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v119_admin(text,text,jsonb) TO tailo_admin_runtime;
GRANT EXECUTE ON FUNCTION tailo.v119_workspace(text,uuid,text,jsonb),tailo.v119_student(text,text,jsonb),tailo.v119_customer(text,text,text,jsonb) TO tailo_boutique_runtime;
INSERT INTO tailo.schema_migrations(version) VALUES('019_platform_enhancements');
COMMIT;
