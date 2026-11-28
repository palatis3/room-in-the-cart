-- Install on the managed Auth database while new signup is closed.
-- Select pg-functions://postgres/ritc_auth_admission/before_user_created in Supabase Auth.
BEGIN;
CREATE SCHEMA IF NOT EXISTS ritc_auth_admission;
REVOKE ALL ON SCHEMA ritc_auth_admission FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA ritc_auth_admission TO supabase_auth_admin;

CREATE OR REPLACE FUNCTION ritc_auth_admission.before_user_created(event jsonb)
RETURNS jsonb
LANGUAGE sql IMMUTABLE SECURITY INVOKER SET search_path = pg_catalog
AS $$
  SELECT CASE
    WHEN event #>> '{user,app_metadata,provider}' = 'email'
      AND length(trim(event #>> '{user,email}')) > 0
      AND event #> '{user,user_metadata,ritc_adult_signup}' = '"adult-18-v1"'::jsonb
    THEN '{}'::jsonb
    ELSE '{"error":{"http_code":403,"message":"To create an account, confirm that you are 18 or older. Para crear una cuenta, confirma que tienes 18 años o más."}}'::jsonb
  END;
$$;
REVOKE ALL ON FUNCTION ritc_auth_admission.before_user_created(jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION ritc_auth_admission.before_user_created(jsonb) TO supabase_auth_admin;
COMMIT;
