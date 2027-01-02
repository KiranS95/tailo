-- Tailo V120: bounded product thumbnails, explicit public approval and localized public catalogue.
BEGIN;
DO $$ BEGIN IF NOT EXISTS(SELECT 1 FROM tailo.schema_migrations WHERE version='023_safe_media_lifecycle') THEN RAISE EXCEPTION 'Migration 023 required';END IF;END $$;
CREATE TABLE tailo.shop_product_photos(
 boutique_id uuid NOT NULL,product_id uuid NOT NULL,revision int NOT NULL CHECK(revision>0),
 jpeg text CHECK(jpeg IS NULL OR (length(jpeg) BETWEEN 16 AND 40000 AND length(jpeg)%4=0 AND left(jpeg,4)='/9j/' AND jpeg~'^[A-Za-z0-9+/]+={0,2}$')),
 published boolean NOT NULL DEFAULT false,updated_by uuid NOT NULL REFERENCES tailo.platform_users(id),
 updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(boutique_id,product_id),
 FOREIGN KEY(boutique_id,product_id) REFERENCES tailo.shop_products(boutique_id,id),
 CHECK(NOT published OR jpeg IS NOT NULL)
);
ALTER TABLE tailo.shop_product_photos ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE tailo.shop_product_photos FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
-- Retain a revision tombstone after deletion: an old public URL can never address a replacement photo.
CREATE FUNCTION tailo.v124_photo_state(b uuid,p uuid) RETURNS jsonb
LANGUAGE sql SET search_path=pg_catalog,tailo,pg_temp AS $$
 SELECT jsonb_build_object('productId',p,'revision',coalesce(ph.revision,0),'image',ph.jpeg,'published',coalesce(ph.published,false),
 'eligible',pr.active AND ca.active AND EXISTS(SELECT 1 FROM tailo.shop_variants va WHERE va.boutique_id=b AND va.product_id=p AND va.active))
 FROM tailo.shop_products pr JOIN tailo.shop_categories ca ON ca.boutique_id=pr.boutique_id AND ca.id=pr.category_id
 LEFT JOIN tailo.shop_product_photos ph ON ph.boutique_id=pr.boutique_id AND ph.product_id=pr.id
 WHERE pr.boutique_id=b AND pr.id=p
$$;
-- All new photo mutations are owner only. Other shop actions continue through unchanged V119 code.
ALTER FUNCTION tailo.v110_shop(text,uuid,text,jsonb) RENAME TO v110_shop_pre124;
REVOKE ALL ON FUNCTION tailo.v110_shop_pre124(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
CREATE FUNCTION tailo.v110_shop(p_token text,p_boutique uuid,p_action text,p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE a uuid;p uuid;old jsonb;rev int;photo text;pub boolean;event_v text;raw bytea;
BEGIN
 IF p_action NOT IN ('photo_get','photo_save','photo_publish','photo_remove') THEN
  RETURN tailo.v110_shop_pre124(p_token,p_boutique,p_action,p_data);
 END IF;
 a=tailo.v103_require(p_token,p_boutique);PERFORM 1 FROM tailo.boutiques WHERE id=p_boutique FOR UPDATE;a=tailo.v103_require(p_token,p_boutique);
 IF NOT EXISTS(SELECT 1 FROM tailo.boutique_memberships WHERE boutique_id=p_boutique AND user_id=a AND membership_type='owner' AND status='active') THEN RAISE EXCEPTION 'owner_required' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_data) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'invalid_data' USING ERRCODE='22023';END IF;
 p=(p_data->>'productId')::uuid;old=tailo.v124_photo_state(p_boutique,p);
 IF old IS NULL THEN RAISE EXCEPTION 'product_access_required' USING ERRCODE='42501';END IF;
 IF p_action='photo_get' THEN RETURN old;END IF;
 rev=(old->>'revision')::int;
 IF rev IS DISTINCT FROM (p_data->>'revision')::int THEN RAISE EXCEPTION 'photo_changed' USING ERRCODE='22023';END IF;
 photo=old->>'image';pub=(old->>'published')::boolean;
 IF p_action='photo_save' THEN
  PERFORM tailo.v112_guard(p_token,p_boutique,'shop');
  photo=p_data->>'image';
  IF jsonb_typeof(p_data->'image') IS DISTINCT FROM 'string' OR coalesce(length(photo),0) NOT BETWEEN 16 AND 40000 OR length(photo)%4<>0 OR left(photo,4)<>'/9j/' OR photo!~'^[A-Za-z0-9+/]+={0,2}$' THEN RAISE EXCEPTION 'invalid_image' USING ERRCODE='22023';END IF;
  BEGIN raw=decode(photo,'base64'); EXCEPTION WHEN OTHERS THEN RAISE EXCEPTION 'invalid_image' USING ERRCODE='22023';END;
  IF right(encode(raw,'hex'),4)<>'ffd9' THEN RAISE EXCEPTION 'invalid_image' USING ERRCODE='22023';END IF;
  IF old->>'image' IS NULL AND (SELECT count(*) FROM tailo.shop_product_photos WHERE boutique_id=p_boutique AND jpeg IS NOT NULL)>=500 THEN RAISE EXCEPTION 'product_photo_limit' USING ERRCODE='22023';END IF;
  -- A fresh or replaced photo is private until separately approved.
  pub=false;event_v='shop.product_photo_saved';
 ELSIF p_action='photo_publish' THEN
  IF photo IS NULL OR jsonb_typeof(p_data->'published') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'invalid_photo_publication' USING ERRCODE='22023';END IF;
  pub=(p_data->>'published')::boolean;
  IF pub THEN
   PERFORM tailo.v112_guard(p_token,p_boutique,'shop');
   IF old->'eligible' IS DISTINCT FROM 'true'::jsonb OR p_data->'publicConsent' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'invalid_photo_publication' USING ERRCODE='22023';END IF;
  END IF;
  IF pub=(old->>'published')::boolean THEN RETURN old;END IF;
  event_v=CASE WHEN pub THEN 'shop.product_photo_published' ELSE 'shop.product_photo_withdrawn' END;
 ELSE
  IF p_data->'confirmed' IS DISTINCT FROM 'true'::jsonb THEN RAISE EXCEPTION 'photo_confirmation_required' USING ERRCODE='22023';END IF;
  IF photo IS NULL THEN RETURN old;END IF;
  photo=NULL;pub=false;event_v='shop.product_photo_removed';
 END IF;
 INSERT INTO tailo.shop_product_photos(boutique_id,product_id,revision,jpeg,published,updated_by)
 VALUES(p_boutique,p,rev+1,photo,pub,a)
 ON CONFLICT(boutique_id,product_id) DO UPDATE SET revision=excluded.revision,jpeg=excluded.jpeg,published=excluded.published,updated_by=excluded.updated_by,updated_at=clock_timestamp();
 INSERT INTO tailo.audit_events(boutique_id,actor_user_id,event_type,entity_type,entity_id,details)
 VALUES(p_boutique,a,event_v,'shop_product',p,jsonb_build_object('revision',rev+1,'published',pub));
 RETURN tailo.v124_photo_state(p_boutique,p);
END $$;
-- Photo delivery requires public storefront, active boutique/branch/variant/product/category, shop feature,
-- approved current photo revision. The branch is explicitly validated, and unlisted stores remain shareable.
CREATE FUNCTION tailo.v124_public_product_photo(sl text,br uuid,variant uuid,rev int) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,tailo,pg_temp AS $$
DECLARE b uuid;v jsonb;result jsonb;
BEGIN
 SELECT bt.id INTO b FROM tailo.boutiques bt JOIN tailo.storefront_settings st ON st.boutique_id=bt.id AND st.published AND st.shop WHERE bt.slug=sl AND bt.status='active';
 IF b IS NULL OR NOT EXISTS(SELECT 1 FROM tailo.branches WHERE boutique_id=b AND id=br AND is_active) THEN RETURN NULL;END IF;
 v=tailo.v112_state(b);
 IF v->>'state'='expired' OR NOT(v->'features'?'shop') THEN RETURN NULL;END IF;
 SELECT jsonb_build_object('image',ph.jpeg) INTO result
 FROM tailo.shop_variants va JOIN tailo.shop_products pr ON pr.boutique_id=va.boutique_id AND pr.id=va.product_id AND pr.active
 JOIN tailo.shop_categories ca ON ca.boutique_id=pr.boutique_id AND ca.id=pr.category_id AND ca.active
 JOIN tailo.shop_product_photos ph ON ph.boutique_id=pr.boutique_id AND ph.product_id=pr.id AND ph.published AND ph.revision=rev
 WHERE va.boutique_id=b AND va.id=variant AND va.active;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION tailo.v124_photo_state(uuid,uuid),tailo.v124_public_product_photo(text,uuid,uuid,int),tailo.v110_shop(text,uuid,text,jsonb) FROM PUBLIC,tailo_admin_runtime,tailo_boutique_runtime;
GRANT EXECUTE ON FUNCTION tailo.v124_public_product_photo(text,uuid,uuid,int),tailo.v110_shop(text,uuid,text,jsonb) TO tailo_boutique_runtime;
-- Use narrow checked patches rather than replacing the storefront's existing design and commerce rules.
DO $patch$ DECLARE original text;changed text;BEGIN
 SELECT pg_get_functiondef('tailo.v113_public(text,uuid,text)'::regprocedure) INTO original;
 changed=replace(original,$$p.name product,p.description,c.name category,$$,$$p.name product,p.name_kn product_kn,p.description,p.description_kn,c.name category,c.name_kn category_kn,CASE WHEN ph.published THEN ph.revision ELSE NULL END image_revision,$$);
 IF changed=original THEN RAISE EXCEPTION 'Public product select mismatch';END IF;
 original=changed;
 changed=replace(original,$$AND c.id=p.category_id WHERE v.boutique_id=b$$,$$AND c.id=p.category_id LEFT JOIN tailo.shop_product_photos ph ON ph.boutique_id=p.boutique_id AND ph.product_id=p.id WHERE v.boutique_id=b$$);
 IF changed=original THEN RAISE EXCEPTION 'Public product join mismatch';END IF;
 original=changed;
 changed=replace(original,$$OR strpos(lower(c.name),lower(coalesce(p_search,'')))>0) ORDER BY p.name,v.label$$,$$OR strpos(lower(c.name),lower(coalesce(p_search,'')))>0 OR strpos(lower(p.name_kn),lower(coalesce(p_search,'')))>0 OR strpos(lower(c.name_kn),lower(coalesce(p_search,'')))>0 OR strpos(lower(p.description),lower(coalesce(p_search,'')))>0 OR strpos(lower(p.description_kn),lower(coalesce(p_search,'')))>0) ORDER BY p.name,v.label$$);
 IF changed=original THEN RAISE EXCEPTION 'Public product search mismatch';END IF;
 EXECUTE changed;
END $patch$;
INSERT INTO tailo.schema_migrations(version) VALUES('024_product_catalogue_media');
COMMIT;
