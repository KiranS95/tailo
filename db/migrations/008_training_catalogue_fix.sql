-- Tailo V106.1 course catalogue hotfix. Apply after migration 007.
BEGIN;
DO $patch$
DECLARE definition text;
BEGIN
  SELECT pg_get_functiondef('tailo.v106_training(text,uuid,text,jsonb)'::regprocedure)
    INTO definition;
  IF strpos(definition, $old$RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT v0.*,c.branch_id,c.code,br.name branch FROM tailo.training_course_versions v0 JOIN tailo.training_courses c ON c.boutique_id=v0.boutique_id AND c.id=v0.course_id JOIN tailo.branches br ON br.boutique_id=c.boutique_id AND br.id=c.branch_id WHERE v0.boutique_id=p_boutique AND tailo.v104_branch_allowed(a,p_boutique,c.branch_id,false) AND (strpos(lower(v0.title),q)>0 OR strpos(lower(c.code),q)>0) ORDER BY v0.created_at DESC,v0.id LIMIT 51 OFFSET off) z);$old$) = 0 THEN
    RAISE EXCEPTION 'Expected course catalogue definition not found; stop and inspect';
  END IF;
  EXECUTE replace(definition, $old$RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT v0.*,c.branch_id,c.code,br.name branch FROM tailo.training_course_versions v0 JOIN tailo.training_courses c ON c.boutique_id=v0.boutique_id AND c.id=v0.course_id JOIN tailo.branches br ON br.boutique_id=c.boutique_id AND br.id=c.branch_id WHERE v0.boutique_id=p_boutique AND tailo.v104_branch_allowed(a,p_boutique,c.branch_id,false) AND (strpos(lower(v0.title),q)>0 OR strpos(lower(c.code),q)>0) ORDER BY v0.created_at DESC,v0.id LIMIT 51 OFFSET off) z);$old$,
    $new$RETURN (SELECT coalesce(jsonb_agg(z),'[]') FROM (SELECT v0.*,co.branch_id,co.code,br.name branch FROM tailo.training_course_versions v0 JOIN tailo.training_courses co ON co.boutique_id=v0.boutique_id AND co.id=v0.course_id JOIN tailo.branches br ON br.boutique_id=co.boutique_id AND br.id=co.branch_id WHERE v0.boutique_id=p_boutique AND tailo.v104_branch_allowed(a,p_boutique,co.branch_id,false) AND (strpos(lower(v0.title),q)>0 OR strpos(lower(co.code),q)>0) ORDER BY v0.created_at DESC,v0.id LIMIT 51 OFFSET off) z);$new$);
END $patch$;
INSERT INTO tailo.schema_migrations(version) VALUES ('008_training_catalogue_fix');
COMMIT;
