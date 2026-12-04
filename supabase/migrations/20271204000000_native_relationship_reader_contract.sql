-- Source-declared read columns for existing policy joins and the event claimant.
BEGIN;

DO $contract$
BEGIN
  IF NOT (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid = 'public.clients'::regclass)
     OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_policy
       WHERE polrelid = 'public.clients'::regclass
         AND polname = 'clients_customer_raw_boundary'
         AND NOT polpermissive
         AND polcmd = '*'
         AND 'authenticated'::regrole::oid = ANY (polroles)
     )
     OR NOT (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid = 'public.credit_report_uploads'::regclass)
  THEN
    RAISE EXCEPTION 'Native relationship readers require the original CRM and credit upload row policies';
  END IF;
END
$contract$;

-- Contact, agreement and Storage policies read these relationship fields.
GRANT SELECT (id, tenant_id, linked_user_id, assigned_coach_user_id, created_by, portal_access_state)
  ON public.clients TO authenticated;

-- Existing credit file policies join to the authoritative upload row.
GRANT SELECT (id, file_path, tenant_id, user_id)
  ON public.credit_report_uploads TO authenticated;

-- The dispatcher independently verifies the subject tenant. The original
-- service-only Skill reader also checks assignment and the actor's current scope.
GRANT SELECT (id, tenant_id, assigned_coach_user_id) ON public.clients TO service_role;
GRANT SELECT (user_id, active_tenant_id) ON public.profiles TO service_role;

COMMIT;
