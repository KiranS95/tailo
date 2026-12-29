-- Tailo foundation V101. Run once as the migration OWNER on a NEW development database/branch.
-- Do not run with your application runtime credential. No customer or staff accounts are seeded.
BEGIN;
CREATE SCHEMA tailo;
REVOKE ALL ON SCHEMA tailo FROM PUBLIC;
SET LOCAL search_path = tailo, pg_catalog;

CREATE TABLE schema_migrations (
  version text PRIMARY KEY,
  applied_at timestamptz NOT NULL DEFAULT now()
);

-- A logical platform identity, not a login. Provider, credential and claim schema follows auth approval.
CREATE TABLE platform_users (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  display_name text NOT NULL CHECK (length(btrim(display_name)) BETWEEN 1 AND 200),
  preferred_language text NOT NULL DEFAULT 'en' CHECK (preferred_language ~ '^[a-z]{2,3}(-[A-Z]{2})?$'),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','suspended','inactive')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE platform_super_admins (
  user_id uuid PRIMARY KEY REFERENCES platform_users(id),
  granted_at timestamptz NOT NULL DEFAULT now(),
  granted_by uuid REFERENCES platform_users(id)
);
CREATE TABLE boutiques (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND length(slug) BETWEEN 3 AND 80),
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','active','rejected','suspended','inactive')),
  directory_visible boolean NOT NULL DEFAULT false,
  timezone text NOT NULL DEFAULT 'Asia/Kolkata',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE branches (
  boutique_id uuid NOT NULL REFERENCES boutiques(id),
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  code text NOT NULL CHECK (length(btrim(code)) BETWEEN 1 AND 40),
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 200),
  is_default boolean NOT NULL DEFAULT false,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (boutique_id,id),
  UNIQUE (boutique_id,code)
);
CREATE UNIQUE INDEX one_default_branch ON branches(boutique_id) WHERE is_default;
-- Membership is operations staff/owner access; customer and student relationships are separate.
CREATE TABLE boutique_memberships (
  boutique_id uuid NOT NULL REFERENCES boutiques(id),
  user_id uuid NOT NULL REFERENCES platform_users(id),
  membership_type text NOT NULL CHECK (membership_type IN ('owner','staff')),
  status text NOT NULL DEFAULT 'invited' CHECK (status IN ('invited','active','revoked')),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (boutique_id,user_id)
);
CREATE TABLE permissions (
  code text PRIMARY KEY,
  description text NOT NULL
);
CREATE TABLE boutique_roles (
  boutique_id uuid NOT NULL REFERENCES boutiques(id),
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  code text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY (boutique_id,id),
  UNIQUE (boutique_id,code)
);
CREATE TABLE role_permissions (
  boutique_id uuid NOT NULL,
  role_id uuid NOT NULL,
  permission_code text NOT NULL REFERENCES permissions(code),
  PRIMARY KEY (boutique_id,role_id,permission_code),
  FOREIGN KEY (boutique_id,role_id) REFERENCES boutique_roles(boutique_id,id)
);
CREATE TABLE membership_roles (
  boutique_id uuid NOT NULL,
  user_id uuid NOT NULL,
  role_id uuid NOT NULL,
  PRIMARY KEY (boutique_id,user_id,role_id),
  FOREIGN KEY (boutique_id,user_id) REFERENCES boutique_memberships(boutique_id,user_id),
  FOREIGN KEY (boutique_id,role_id) REFERENCES boutique_roles(boutique_id,id)
);
CREATE TABLE membership_branches (
  boutique_id uuid NOT NULL,
  user_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  PRIMARY KEY (boutique_id,user_id,branch_id),
  FOREIGN KEY (boutique_id,user_id) REFERENCES boutique_memberships(boutique_id,user_id),
  FOREIGN KEY (boutique_id,branch_id) REFERENCES branches(boutique_id,id)
);
-- Independent tenant-local relationships may exist before a verified platform account is linked.
-- Claiming rules and contact/PII fields are deliberately deferred to the auth/customer SRS.
CREATE TABLE boutique_customers (
  boutique_id uuid NOT NULL REFERENCES boutiques(id),
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES platform_users(id),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','inactive')),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (boutique_id,id),
  UNIQUE (boutique_id,user_id)
);
CREATE TABLE boutique_students (
  boutique_id uuid NOT NULL REFERENCES boutiques(id),
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES platform_users(id),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','inactive')),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (boutique_id,id),
  UNIQUE (boutique_id,user_id)
);
-- About content has immutable-at-API published versions; admin publishing endpoint still pending.
CREATE TABLE about_versions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  state text NOT NULL DEFAULT 'draft' CHECK (state IN ('draft','published','archived')),
  company_name text NOT NULL CHECK (length(btrim(company_name)) BETWEEN 1 AND 200),
  tagline text NOT NULL,
  created_by uuid REFERENCES platform_users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  published_at timestamptz,
  CHECK (state <> 'published' OR published_at IS NOT NULL)
);
CREATE UNIQUE INDEX one_published_about ON about_versions((1)) WHERE state='published';
CREATE TABLE about_translations (
  version_id uuid NOT NULL REFERENCES about_versions(id),
  language text NOT NULL CHECK (language ~ '^[a-z]{2,3}(-[A-Z]{2})?$'),
  heading text NOT NULL,
  body text NOT NULL,
  PRIMARY KEY (version_id,language)
);
-- Only this read-only projection is exposed to the foundation runtime role.
CREATE VIEW public_about AS
SELECT v.company_name, v.tagline, t.language, t.heading, t.body, v.published_at
FROM about_versions v JOIN about_translations t ON t.version_id=v.id
WHERE v.state='published';

CREATE TABLE audit_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  boutique_id uuid REFERENCES boutiques(id),
  actor_user_id uuid REFERENCES platform_users(id),
  event_type text NOT NULL,
  entity_type text NOT NULL,
  entity_id uuid,
  reason text,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  occurred_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX audit_tenant_time ON audit_events(boutique_id,occurred_at DESC);
-- Deny-by-default while server auth and tenant-specific RLS policies are not implemented.
-- Table owner/migration role can still administer migrations. Never use that role in the app.
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['schema_migrations','platform_users','platform_super_admins','boutiques','branches',
    'boutique_memberships','permissions','boutique_roles','role_permissions','membership_roles','membership_branches',
    'boutique_customers','boutique_students','about_versions','about_translations','audit_events']
  LOOP
    EXECUTE format('ALTER TABLE tailo.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
END $$;
REVOKE ALL ON ALL TABLES IN SCHEMA tailo FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA tailo FROM PUBLIC;
INSERT INTO about_versions(id,state,company_name,tagline,published_at)
VALUES ('00000000-0000-4000-8000-000000000001','published','KiMis Digital','Big presence for small businesses',now());
INSERT INTO about_translations(version_id,language,heading,body) VALUES
('00000000-0000-4000-8000-000000000001','en','About KiMis Digital','Big presence for small businesses.'),
('00000000-0000-4000-8000-000000000001','kn','KiMis Digital ಬಗ್ಗೆ','ಸಣ್ಣ ವ್ಯವಹಾರಗಳಿಗೆ ದೊಡ್ಡ ಉಪಸ್ಥಿತಿ.');
INSERT INTO schema_migrations(version) VALUES ('001_foundation');
COMMIT;
