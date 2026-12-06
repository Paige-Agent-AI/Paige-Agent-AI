-- Disposable runtime fixture. No appointment, signed evidence, or persisted result.
BEGIN;
DO $$
DECLARE
  observer uuid := '20000000-0000-4000-8000-000000000002';
  now_ms bigint := floor(extract(epoch FROM statement_timestamp()) * 1000)::bigint;
  sealed_case jsonb;
  denied jsonb;
  role_name text;
  original_runs bigint;
BEGIN
  FOREACH role_name IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
    IF has_function_privilege(role_name,'private._int280_seal_chat_diagnostic(jsonb)','EXECUTE') THEN
      RAISE EXCEPTION 'Seal exposed to %',role_name;
    END IF;
  END LOOP;
  SELECT count(*) INTO original_runs FROM public.paige_eval_run;
  PERFORM set_config('request.jwt.claim.sub',observer::text,true);
  sealed_case := jsonb_build_object(
    'v',1,'terminal_ref',gen_random_uuid(),'proposal_ref',gen_random_uuid(),'thread_ref',gen_random_uuid(),
    'tenant_ref',gen_random_uuid(),'actor_ref',gen_random_uuid(),'observer_ref',observer,
    'case_digest',repeat('a',64),'agent_ref','fixture-agent','build_digest',repeat('b',64),
    'connection_ref',gen_random_uuid(),'key_digest',repeat('c',64),
    'audience','fixture-audience','environment_ref','fixture-environment','scope_ref','fixture-scope',
    'doctrine_version',1,'doctrine_digest',repeat('d',64),'starts_at_ms',now_ms-1000,'expires_at_ms',now_ms+1000,
    'evaluator_digest','3436f3fd685d4d63260690464a6080d59074349a745d2dabd8619ebf296f1eb8');

  denied := private._int280_seal_chat_diagnostic(sealed_case||jsonb_build_object('expires_at_ms',now_ms));
  IF denied->>'reason' IS DISTINCT FROM 'case_window_inactive' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'Expired sealed case was not withheld';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case||jsonb_build_object('starts_at_ms',now_ms+1));
  IF denied->>'reason' IS DISTINCT FROM 'case_window_inactive' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'A future sealed case was not withheld';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case||jsonb_build_object('observer_ref',gen_random_uuid()));
  IF denied->>'reason' IS DISTINCT FROM 'observer_scope_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'Foreign observer reached the source';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case||jsonb_build_object('agent_ref',observer::text));
  IF denied->>'reason' IS DISTINCT FROM 'observer_scope_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'Self observer reached the source';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case||jsonb_build_object('agent_ref',upper(replace(observer::text,'-',''))));
  IF denied->>'reason' IS DISTINCT FROM 'observer_scope_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'An alternate UUID spelling bypassed self observer denial';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case||jsonb_build_object('connection_ref','wrong-shape'));
  IF denied->>'reason' IS DISTINCT FROM 'case_binding_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'Malformed connection reached the source';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case - 'key_digest');
  IF denied->>'reason' IS DISTINCT FROM 'case_binding_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'Missing registered key digest reached the source';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case||jsonb_build_object('key_digest',repeat('1',64)::numeric));
  IF denied->>'reason' IS DISTINCT FROM 'case_binding_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'Numeric key digest reached the source';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case||jsonb_build_object('connection_ref',replace(sealed_case->>'connection_ref','-','')));
  IF denied->>'reason' IS DISTINCT FROM 'case_binding_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'Noncanonical connection UUID reached the source';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case||jsonb_build_object('evaluator_digest',repeat('e',64)));
  IF denied->>'reason' IS DISTINCT FROM 'case_binding_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'Unregistered evaluator reached the source';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case||'{"complete":true}'::jsonb);
  IF denied->>'reason' IS DISTINCT FROM 'case_binding_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'Unexpected completeness field accepted';
  END IF;
  denied := private._int280_seal_chat_diagnostic('true'::jsonb);
  IF denied->>'reason' IS DISTINCT FROM 'case_binding_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'A scalar case was not withheld';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case||'{"agent_ref":{"not":"an identifier"}}'::jsonb);
  IF denied->>'reason' IS DISTINCT FROM 'case_binding_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'An object was accepted as the Agent identifier';
  END IF;
  denied := private._int280_seal_chat_diagnostic(sealed_case);
  IF denied->>'reason' IS DISTINCT FROM 'source_unavailable' OR denied ? 'evidence_snapshot' THEN
    RAISE EXCEPTION 'Missing native source produced a snapshot';
  END IF;
  IF denied->>'verdict' IS DISTINCT FROM 'indeterminate' OR denied ? 'evidence_ref'
    OR original_runs<>(SELECT count(*) FROM public.paige_eval_run) THEN
    RAISE EXCEPTION 'Denial produced an eligible or persisted result';
  END IF;
END $$;
ROLLBACK;
SELECT 'PASS: private Chat diagnostic sealing binds case authority and never promotes missing evidence';
