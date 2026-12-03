-- Exact source identity and version reads used by original Studio and Growth.
-- Studio's invoker and workspace RLS remain the caller boundary.
BEGIN;
GRANT SELECT (entity_name, entity_type, status, merged_into_contact_id, merged_at, updated_at)
  ON public.clients TO authenticated;
GRANT SELECT (updated_at) ON public.clients TO service_role;
COMMIT;
