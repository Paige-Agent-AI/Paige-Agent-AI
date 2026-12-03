-- Restore the source-declared privilege needed by the workspace selector.
-- Existing profile RLS and the active-tenant guard still decide row and target access.
GRANT SELECT (user_id, active_tenant_id, agency_login_default) ON public.profiles TO authenticated;
GRANT UPDATE (active_tenant_id) ON public.profiles TO authenticated;
