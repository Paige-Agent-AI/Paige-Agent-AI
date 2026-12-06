-- Source-only sealing for the existing private INT-280 Chat diagnostic.
BEGIN;

-- The input is a sealed case from a future authorized Evals caller. Its
-- contents are not a registration, observer appointment, or coverage proof.
-- This helper returns a partial snapshot for the guarded store's format only.
-- It cannot write a result or produce eligible evidence.
CREATE OR REPLACE FUNCTION private._int280_seal_chat_diagnostic(sealed_case jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $$
DECLARE
  binding record;
  now_ms bigint := floor(extract(epoch FROM statement_timestamp()) * 1000)::bigint;
  evaluator_digest constant text := '3436f3fd685d4d63260690464a6080d59074349a745d2dabd8619ebf296f1eb8';
  digest_pattern constant text := '^[a-f0-9]{64}$';
  uuid_pattern constant text := '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$';
  max_safe_integer constant bigint := 9007199254740991;
  indeterminate constant jsonb := jsonb_build_object('authority','observe_only','verdict','indeterminate');
  reason text;
  snapshot jsonb;
BEGIN
  IF jsonb_typeof(sealed_case) IS DISTINCT FROM 'object' THEN
    RETURN indeterminate || jsonb_build_object('reason','case_binding_unavailable');
  END IF;
  IF sealed_case->'v' IS DISTINCT FROM '1'::jsonb
    OR (sealed_case - ARRAY['v','terminal_ref','proposal_ref','thread_ref','tenant_ref','actor_ref','observer_ref',
      'case_digest','agent_ref','build_digest','connection_ref','key_digest','audience','environment_ref','scope_ref',
      'doctrine_version','doctrine_digest','starts_at_ms','expires_at_ms','evaluator_digest']) <> '{}'::jsonb
    OR EXISTS (SELECT 1 FROM unnest(ARRAY['agent_ref','audience','environment_ref','scope_ref',
      'case_digest','build_digest','key_digest','doctrine_digest','evaluator_digest']) AS required(key)
      WHERE jsonb_typeof(sealed_case->required.key) IS DISTINCT FROM 'string')
    OR EXISTS (SELECT 1 FROM unnest(ARRAY['terminal_ref','proposal_ref','thread_ref','tenant_ref','actor_ref',
      'observer_ref','connection_ref']) AS required(key)
      WHERE jsonb_typeof(sealed_case->required.key) IS DISTINCT FROM 'string'
        OR (sealed_case->>required.key) !~ uuid_pattern)
    OR EXISTS (SELECT 1 FROM unnest(ARRAY['doctrine_version','starts_at_ms','expires_at_ms']) AS required(key)
      WHERE jsonb_typeof(sealed_case->required.key) IS DISTINCT FROM 'number') THEN
    RETURN indeterminate || jsonb_build_object('reason','case_binding_unavailable');
  END IF;

  BEGIN
    SELECT * INTO binding FROM jsonb_to_record(sealed_case) AS c(
      v int, terminal_ref uuid, proposal_ref uuid, thread_ref uuid, tenant_ref uuid, actor_ref uuid, observer_ref uuid,
      case_digest text, agent_ref text, build_digest text, connection_ref uuid, key_digest text,
      audience text, environment_ref text, scope_ref text, doctrine_version bigint, doctrine_digest text,
      starts_at_ms bigint, expires_at_ms bigint, evaluator_digest text);
  EXCEPTION WHEN data_exception THEN
    RETURN indeterminate || jsonb_build_object('reason','case_binding_unavailable');
  END;

  IF binding.observer_ref IS NULL OR auth.uid() IS DISTINCT FROM binding.observer_ref
    -- Agent references may be opaque. Also deny UUID spellings of the observer.
    OR replace(binding.observer_ref::text,'-','')=translate(lower(btrim(binding.agent_ref)),'{}-','') THEN
    RETURN indeterminate || jsonb_build_object('reason','observer_scope_unavailable');
  END IF;
  IF (binding.case_digest~digest_pattern AND binding.build_digest~digest_pattern
    AND binding.key_digest~digest_pattern AND binding.doctrine_digest~digest_pattern
    AND binding.connection_ref IS NOT NULL AND btrim(binding.agent_ref)<>'' AND btrim(binding.audience)<>''
    AND btrim(binding.environment_ref)<>'' AND btrim(binding.scope_ref)<>''
    AND binding.doctrine_version BETWEEN 1 AND max_safe_integer AND binding.evaluator_digest=evaluator_digest
    AND binding.starts_at_ms BETWEEN 0 AND max_safe_integer AND binding.expires_at_ms BETWEEN 1 AND max_safe_integer
    AND binding.starts_at_ms<binding.expires_at_ms) IS DISTINCT FROM true THEN
    RETURN indeterminate || jsonb_build_object('reason','case_binding_unavailable');
  END IF;
  IF now_ms<binding.starts_at_ms OR now_ms>=binding.expires_at_ms THEN
    RETURN indeterminate || jsonb_build_object('reason','case_window_inactive');
  END IF;

  reason := private._int280_chat_attempt_diagnostic(binding.terminal_ref,binding.proposal_ref,binding.thread_ref,
    binding.tenant_ref,binding.actor_ref,binding.observer_ref);
  IF reason IS DISTINCT FROM 'coverage_unavailable' THEN
    RETURN indeterminate || jsonb_build_object('reason',reason);
  END IF;

  snapshot := jsonb_build_object('subject_kind','chat_attempt','id',binding.terminal_ref,
    'binding',to_jsonb(binding),'complete',false,'reason',reason);
  RETURN indeterminate || jsonb_build_object('reason',reason,'evidence_state','partial','evidence_snapshot',snapshot,
    'evidence_hash',encode(pg_catalog.sha256(convert_to(snapshot::text,'UTF8')),'hex'));
END $$;
REVOKE ALL ON FUNCTION private._int280_seal_chat_diagnostic(jsonb) FROM PUBLIC,anon,authenticated,service_role;

COMMIT;
