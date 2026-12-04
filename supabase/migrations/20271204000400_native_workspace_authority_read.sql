-- Original workspace authority resolves an explicit actor through the service identity.
-- The canary uses the same role lookup. The anonymizer reads only the display name.
-- Existing membership checks and actor-explicit RPCs remain authoritative.
BEGIN;
GRANT SELECT (user_id, role) ON public.user_roles TO service_role;
GRANT SELECT (full_name) ON public.profiles TO service_role;
COMMIT;
