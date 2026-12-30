-- Tailo V106.2. Apply after 008. Returns stable opaque platform user ID only to the authenticated learner.
BEGIN;
DO $patch$
DECLARE definition text;
BEGIN
  SELECT pg_get_functiondef('tailo.v107_learner(text,text,jsonb)'::regprocedure) INTO definition;
  IF strpos(definition, $old$jsonb_build_object('state','authenticated','name',p.display_name,'email',i.email)$old$) = 0 THEN
    RAISE EXCEPTION 'Expected learner session definition not found; stop and inspect';
  END IF;
  EXECUTE replace(definition,
    $old$jsonb_build_object('state','authenticated','name',p.display_name,'email',i.email)$old$,
    $new$jsonb_build_object('state','authenticated','name',p.display_name,'email',i.email,'viewerId',p.id)$new$);
END $patch$;
INSERT INTO tailo.schema_migrations(version) VALUES ('009_learner_viewer_id');
COMMIT;
