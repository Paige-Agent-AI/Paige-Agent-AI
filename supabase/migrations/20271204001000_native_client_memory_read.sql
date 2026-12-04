BEGIN;

DO $contract$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_policy p ON p.polrelid = c.oid
    WHERE c.oid = 'public.client_memory'::regclass
      AND c.relrowsecurity
      AND p.polname = 'tenant_isolation'
      AND NOT p.polpermissive
      AND p.polcmd = '*'
      AND 'authenticated'::regrole::oid = ANY (p.polroles)
  ) THEN
    RAISE EXCEPTION 'Native Client Memory reads require the original tenant isolation policy';
  END IF;
END
$contract$;

-- Keep the existing admin, assignment and subject policies as the row authority.
-- Browser reads also require the explicitly selected and currently authorized workspace.
CREATE POLICY client_memory_workspace_read ON public.client_memory
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING (
    auth.uid() IS NOT NULL
    AND tenant_id = public.current_user_tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.user_id = auth.uid() AND p.active_tenant_id = client_memory.tenant_id
    )
    AND (
      public.is_tenant_member(tenant_id)
      OR public.is_tenant_owner(auth.uid(), tenant_id)
      OR public.agency_can_manage_child(tenant_id, auth.uid())
    )
  );

GRANT SELECT (id, client_user_id, client_id, memory_type, content, is_active, created_at)
  ON public.client_memory TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
