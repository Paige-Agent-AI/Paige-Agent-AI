\set ON_ERROR_STOP on

-- Check effective identities, role memberships, ownership and ACLs after restore.
DO $catalog$
DECLARE
  login name;
  other_login name;
  owner name;
BEGIN
  IF NOT EXISTS (SELECT FROM pg_class WHERE oid = 'public.paige_workspace_events'::regclass
    AND relrowsecurity AND relforcerowsecurity) THEN
    RAISE EXCEPTION 'original ledger does not enforce RLS for owners';
  END IF;

  IF NOT EXISTS (SELECT FROM pg_proc WHERE
      oid = 'public.record_cloud_source_admission_rail_v1(uuid,uuid,uuid,text,text)'::regprocedure
      AND prosecdef AND proowner = 'rail_split_writer_owner'::regrole)
    OR NOT EXISTS (SELECT FROM pg_proc WHERE
      oid = 'public.read_cloud_source_admission_rail_v1(uuid,uuid,uuid)'::regprocedure
      AND prosecdef AND proowner = 'rail_split_reader_owner'::regrole) THEN
    RAISE EXCEPTION 'restorable adapter definer ownership was not preserved';
  END IF;

  FOREACH owner IN ARRAY ARRAY['rail_split_writer_owner', 'rail_split_reader_owner']::name[] LOOP
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = owner
      AND NOT (rolcanlogin OR rolinherit OR rolsuper OR rolbypassrls OR rolcreatedb OR rolcreaterole OR rolreplication)) THEN
      RAISE EXCEPTION 'adapter owner exceeds its authorization boundary: %', owner;
    END IF;
  END LOOP;

  FOREACH login IN ARRAY ARRAY['paige_rail_runtime', 'paige_rail_readback']::name[] LOOP
    other_login := CASE WHEN login = 'paige_rail_runtime' THEN 'paige_rail_readback' ELSE 'paige_rail_runtime' END;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = login AND rolcanlogin
      AND NOT (rolinherit OR rolsuper OR rolbypassrls OR rolcreatedb OR rolcreaterole OR rolreplication))
      OR EXISTS (SELECT FROM pg_roles WHERE rolname IN ('service_role', 'postgres', 'rds_superuser',
          'rdsadmin', 'pg_read_all_data', 'pg_write_all_data', 'rail_split_writer_owner', 'rail_split_reader_owner', other_login)
        AND pg_has_role(login, oid, 'MEMBER'))
      OR has_table_privilege(login, 'public.paige_workspace_events',
        'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
      OR has_any_column_privilege(login, 'public.paige_workspace_events', 'SELECT, INSERT, UPDATE, REFERENCES')
      OR has_any_column_privilege(login, 'public.tenant_members', 'SELECT, INSERT, UPDATE, REFERENCES')
      OR has_function_privilege(login, 'public.record_capability_run(uuid,uuid,text,text,uuid,text,text,uuid,text,jsonb)', 'EXECUTE')
      OR EXISTS (SELECT FROM pg_proc WHERE pronamespace = 'public'::regnamespace
        AND proname = '_record_workspace_rail_event' AND has_function_privilege(login, oid, 'EXECUTE')) THEN
      RAISE EXCEPTION 'login exceeds its authorization boundary: %', login;
    END IF;
  END LOOP;

  IF NOT has_function_privilege('paige_rail_runtime',
         'public.record_cloud_source_admission_rail_v1(uuid,uuid,uuid,text,text)', 'EXECUTE')
    OR has_function_privilege('paige_rail_runtime',
         'public.read_cloud_source_admission_rail_v1(uuid,uuid,uuid)', 'EXECUTE')
    OR NOT has_function_privilege('paige_rail_readback',
         'public.read_cloud_source_admission_rail_v1(uuid,uuid,uuid)', 'EXECUTE')
    OR has_function_privilege('paige_rail_readback',
         'public.record_cloud_source_admission_rail_v1(uuid,uuid,uuid,text,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'writer and reader adapter grants are not disjoint';
  END IF;
END
$catalog$;
