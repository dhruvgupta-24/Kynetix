-- New objects in public are no longer granted to client roles by default,
-- and the public-pages bucket gets upload limits.
--
-- (a) Default privileges.
-- Until now every table, sequence and function that postgres creates in
-- public was granted to anon / authenticated automatically (Supabase's
-- platform defaults), so a new table was reachable through the Data API the
-- moment it existed, guarded only by RLS. From here on, a migration that
-- creates an object must grant it explicitly; every migration since
-- 20261020090000 already revokes and grants per object. Existing grants are
-- not touched. service_role keeps its defaults (edge functions use it).
--
-- Live defaults before this migration (pg_default_acl, owner postgres,
-- schema public, read 2026-12-20):
--   tables     anon=rDxtm, authenticated=arwdDxtm, service_role=arwdDxtm
--   sequences  anon=rwU,   authenticated=rwU,      service_role=rwU
--   functions  authenticated=X, service_role=X (anon and the global PUBLIC
--              grant were revoked in 20261106120000_hardening.sql)
--
-- Per-schema default privileges cannot take away a global grant, so the
-- PUBLIC revoke for functions is restated globally (a no-op on the live
-- project, kept so a fresh database ends up the same).
--
-- Objects created by supabase_admin (platform extensions) follow that role's
-- own defaults, which only supabase_admin can change.

alter default privileges for role postgres in schema public
  revoke all on tables from anon, authenticated;

alter default privileges for role postgres in schema public
  revoke all on sequences from anon, authenticated;

alter default privileges for role postgres in schema public
  revoke execute on functions from anon, authenticated;

alter default privileges for role postgres
  revoke execute on functions from public;

-- (b) public-pages bucket.
-- A public bucket with no limits: anyone with the service key or dashboard
-- access could put a file of any size or type at a public URL. It holds
-- (read 2026-12-20, metadata only) brand/kynetix-wordmark-email-v1.png
-- (image/png, 6 KB), openai-helper.html (text/html, 7 KB, not referenced by
-- the app or site) and the dashboard's .emptyFolderPlaceholder. No storage
-- policy lets anon or authenticated upload here.
--
-- Limits apply to new uploads only; the existing files stay as they are.
-- HTML and SVG are left out on purpose: either one served from a public URL
-- on the project's domain is a hosted page that can run script. Add
-- 'text/html' only if openai-helper.html ever has to be re-uploaded.
update storage.buckets
   set file_size_limit    = 1048576,  -- 1 MiB
       allowed_mime_types = array['image/png', 'image/jpeg', 'image/webp']
 where id = 'public-pages';

-- (c) Existing user tables: anon never needed them.
-- Every policy on these tables matches rows by auth.uid(), which is null for
-- anon, so anon could already read nothing; the grant itself is removed so a
-- future policy mistake can't expose them. Signed-in access is unchanged.
revoke select on table
  public.day_logs,
  public.profiles,
  public.user_achievements,
  public.user_eating_patterns,
  public.user_insights_cache,
  public.user_meal_contexts,
  public.user_nutrition_memory,
  public.user_quick_adds,
  public.workout_sessions,
  public.workout_splits,
  public.global_food_defaults
  from anon;
