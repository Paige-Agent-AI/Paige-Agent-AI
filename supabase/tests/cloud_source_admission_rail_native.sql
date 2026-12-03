-- Synthetic source-first Rail scope and receipt proof in a fresh cluster.
INSERT INTO public.tenants(id,slug,name) VALUES 
 ('10000000-0000-4000-8000-000000000001','rail-proof-a','Rail proof A'),
 ('10000000-0000-4000-8000-000000000005','rail-proof-b','Rail proof B');
INSERT INTO auth.users(id) VALUES
 ('10000000-0000-4000-8000-000000000002'),('10000000-0000-4000-8000-000000000003'),
 ('10000000-0000-4000-8000-000000000004'),('10000000-0000-4000-8000-000000000006');
INSERT INTO public.tenant_members(tenant_id,user_id,status) VALUES
 ('10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000002','active'),
 ('10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000003','active'),
 ('10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000004','revoked'),
 ('10000000-0000-4000-8000-000000000005','10000000-0000-4000-8000-000000000006','active');

-- Model the AWS-private workload grant without giving it a Supabase service role.
-- Existing original ledger/role definitions above remain intact.
CREATE ROLE paige_rail_runtime NOLOGIN NOSUPERUSER NOBYPASSRLS;
GRANT EXECUTE ON FUNCTION public.read_cloud_source_admission_rail_v1(uuid,uuid,uuid) TO paige_rail_runtime;
GRANT EXECUTE ON FUNCTION public.record_cloud_source_admission_rail_v1(uuid,uuid,uuid,text,text) TO paige_rail_runtime;

DO $$
BEGIN
  IF (SELECT count(*) FROM pg_proc WHERE pronamespace='public'::regnamespace AND proname='record_capability_run')<>1
    OR NOT EXISTS(SELECT FROM pg_class WHERE oid='public.paige_workspace_events'::regclass AND relrowsecurity AND relforcerowsecurity)
    OR has_table_privilege('paige_rail_runtime','public.paige_workspace_events','SELECT')
    OR has_table_privilege('paige_rail_runtime','public.paige_workspace_events','INSERT')
    OR has_function_privilege('paige_rail_runtime','public.record_capability_run(uuid,uuid,text,text,uuid,text,text,uuid,text,jsonb)','execute')
    OR (public._workspace_event_display('capability_run','capability_succeeded','cloud_source_admission') ? 'title') IS NOT TRUE THEN
    RAISE EXCEPTION 'canonical ledger/formatter and scoped private runtime contract mismatch';
  END IF;
END
$$;
SET ROLE paige_rail_runtime;
DO $$
DECLARE
  t uuid := '10000000-0000-4000-8000-000000000001';
  a uuid := '10000000-0000-4000-8000-000000000003';
  op uuid := '10000000-0000-4000-8000-000000000025';
  result jsonb;
BEGIN
  result := public.record_cloud_source_admission_rail_v1(t,a,op,'capability_succeeded',repeat('a',64));
  IF result->>'state' IS DISTINCT FROM 'recorded' OR result IS DISTINCT FROM public.read_cloud_source_admission_rail_v1(t,a,op)
      OR public.read_cloud_source_admission_rail_v1('10000000-0000-4000-8000-000000000005',
           '10000000-0000-4000-8000-000000000006',op)->>'state' IS DISTINCT FROM 'not_found' THEN
    RAISE EXCEPTION 'scoped private Rail readback did not match the original receipt';
  END IF;
END
$$;
RESET ROLE;

DO $$
BEGIN
  IF has_function_privilege('authenticated', 'public.record_cloud_source_admission_rail_v1(uuid,uuid,uuid,text,text)', 'execute')
     OR has_function_privilege('anon', 'public.read_cloud_source_admission_rail_v1(uuid,uuid,uuid)', 'execute')
     OR NOT has_function_privilege('service_role', 'public.record_cloud_source_admission_rail_v1(uuid,uuid,uuid,text,text)', 'execute') THEN
     RAISE EXCEPTION 'unexpected receipt privileges';
  END IF;
END
$$;

SET ROLE service_role;
DO $$
DECLARE
  tenant uuid := '10000000-0000-4000-8000-000000000001';
  actor uuid := '10000000-0000-4000-8000-000000000002';
  other_actor uuid := '10000000-0000-4000-8000-000000000003';
  revoked uuid := '10000000-0000-4000-8000-000000000004';
  foreign_tenant uuid := '10000000-0000-4000-8000-000000000005';
  foreign_actor uuid := '10000000-0000-4000-8000-000000000006';
  operation uuid := '10000000-0000-4000-8000-000000000011';
  ambiguous uuid := '10000000-0000-4000-8000-000000000012';
  unrelated uuid := '10000000-0000-4000-8000-000000000013';
  malformed uuid := '10000000-0000-4000-8000-000000000016';
  multi uuid := '10000000-0000-4000-8000-000000000014';
  digest text := repeat('a',64);
  original_detail jsonb := jsonb_build_object('contract','paige.cloud.repository-source-admission.v1',
    'evidenceSha256',digest);
  seen jsonb;
BEGIN
  IF public.read_cloud_source_admission_rail_v1(tenant, actor, operation)->>'state' IS DISTINCT FROM 'not_found'
    OR public.record_cloud_source_admission_rail_v1(tenant, actor, operation, 'capability_succeeded', 'untrusted')->>'state' IS DISTINCT FROM 'invalid'
    OR public.record_cloud_source_admission_rail_v1(tenant, revoked, operation, 'capability_succeeded', digest)->>'state' IS DISTINCT FROM 'denied' THEN
    RAISE EXCEPTION 'missing, invalid or revoked intent';
  END IF;
  seen := public.record_cloud_source_admission_rail_v1(tenant, actor, operation, 'capability_succeeded', digest);
  IF seen->>'state' IS DISTINCT FROM 'recorded' OR nullif(seen#>>'{receipt,id}','') IS NULL
    OR seen IS DISTINCT FROM public.read_cloud_source_admission_rail_v1(tenant, actor, operation)
    OR seen IS DISTINCT FROM public.record_cloud_source_admission_rail_v1(tenant, actor, operation, 'capability_succeeded', digest)
    OR public.record_cloud_source_admission_rail_v1(tenant, actor, operation, 'capability_succeeded', repeat('b',64))->>'state' IS DISTINCT FROM 'conflict'
    OR public.read_cloud_source_admission_rail_v1(tenant, other_actor, operation) IS DISTINCT FROM '{"state":"conflict"}'
    OR public.read_cloud_source_admission_rail_v1(foreign_tenant, foreign_actor, operation) IS DISTINCT FROM '{"state":"not_found"}' THEN
    RAISE EXCEPTION 'exact read, replay, changed digest or scope denial';
  END IF;
  IF public.record_cloud_source_admission_rail_v1(tenant, actor, ambiguous, 'capability_outcome_unknown', digest)->>'state' IS DISTINCT FROM 'not_succeeded'
    OR public.record_cloud_source_admission_rail_v1(tenant, actor, ambiguous, 'capability_succeeded', digest)->>'state' IS DISTINCT FROM 'conflict' THEN
    RAISE EXCEPTION 'ambiguous outcome overwritten';
  END IF;
  PERFORM public.record_capability_run(tenant, actor, 'cloud_source_admission', 'capability_succeeded', malformed,
    _detail => jsonb_build_object('contract','paige.cloud.repository-source-admission.v1',
      'evidenceSha256',repeat('1',64)::numeric));
  IF public.read_cloud_source_admission_rail_v1(tenant, actor, malformed) IS DISTINCT FROM '{"state":"conflict"}' THEN
    RAISE EXCEPTION 'non-text original digest accepted';
  END IF;
  PERFORM public.record_capability_run(tenant, actor, 'crm_task_update', 'capability_succeeded', unrelated);
  IF public.read_cloud_source_admission_rail_v1(tenant, actor, unrelated) IS DISTINCT FROM '{"state":"conflict"}' THEN
    RAISE EXCEPTION 'unrelated outcome exposed';
  END IF;
  PERFORM public.record_capability_run(tenant, actor, 'cloud_source_admission', 'capability_succeeded', multi, _detail => original_detail);
  PERFORM public.record_capability_run(tenant, actor, 'cloud_source_admission', 'capability_outcome_unknown', multi, _detail => original_detail);
  IF public.read_cloud_source_admission_rail_v1(tenant, actor, multi) IS DISTINCT FROM '{"state":"conflict"}' THEN
    RAISE EXCEPTION 'multiple original outcomes accepted';
  END IF;
END
$$;
RESET ROLE;

UPDATE public.tenant_members SET status='revoked' WHERE user_id='10000000-0000-4000-8000-000000000002';
SET ROLE service_role;
DO $$
BEGIN
  IF public.read_cloud_source_admission_rail_v1('10000000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000011') IS DISTINCT FROM '{"state":"denied"}' THEN
    RAISE EXCEPTION 'receipt visible following revocation';
  END IF;
END
$$;
RESET ROLE;
