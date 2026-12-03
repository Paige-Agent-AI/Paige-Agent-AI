-- Private Cloud adapter for the original Rail event ledger. The existing
-- record_capability_run function remains the only capability-event writer.
BEGIN;

CREATE FUNCTION public.read_cloud_source_admission_rail_v1(
  _tenant_id uuid, _actor_id uuid, _operation_id uuid
) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  rows jsonb;
  receipt jsonb;
BEGIN
  IF _operation_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.tenant_members AS member
    WHERE member.tenant_id = _tenant_id AND member.user_id = _actor_id AND member.status = 'active'
  ) THEN
    RETURN jsonb_build_object('state', 'denied');
  END IF;

  SELECT coalesce(jsonb_agg(to_jsonb(event)), '[]'::jsonb) INTO rows
  FROM (
    SELECT id, tenant_id, actor_id, source_kind, source_id, source_revision,
      capability_key, outcome, detail
    FROM public.paige_workspace_events
    WHERE tenant_id = _tenant_id AND source_kind = 'capability_run' AND source_id = _operation_id
    LIMIT 2
  ) AS event;

  IF jsonb_array_length(rows) = 0 THEN
    RETURN jsonb_build_object('state', 'not_found');
  END IF;
  receipt := rows->0;
  IF jsonb_array_length(rows) <> 1
    OR receipt->>'actor_id' IS DISTINCT FROM _actor_id::text
    OR receipt->>'capability_key' IS DISTINCT FROM 'cloud_source_admission'
    OR receipt->'source_revision' IS DISTINCT FROM '0'::jsonb
    OR jsonb_typeof(receipt->'detail') IS DISTINCT FROM 'object'
    OR (receipt->'detail') - ARRAY['contract', 'evidenceSha256'] <> '{}'::jsonb
    OR receipt#>>'{detail,contract}' IS DISTINCT FROM 'paige.cloud.repository-source-admission.v1'
    OR jsonb_typeof(receipt#>'{detail,evidenceSha256}') IS DISTINCT FROM 'string'
    OR coalesce(receipt#>>'{detail,evidenceSha256}', '') !~ '^[a-f0-9]{64}$' THEN
    RETURN jsonb_build_object('state', 'conflict');
  END IF;

  RETURN jsonb_build_object(
    'state', CASE WHEN receipt->>'outcome' = 'capability_succeeded' THEN 'recorded' ELSE 'not_succeeded' END,
    'receipt', receipt
  );
END
$$;

CREATE FUNCTION public.record_cloud_source_admission_rail_v1(
  _tenant_id uuid, _actor_id uuid, _operation_id uuid, _outcome text, _evidence_sha256 text
) RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  prior jsonb;
BEGIN
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RETURN jsonb_build_object('state', 'unavailable');
  END IF;
  IF _tenant_id IS NULL OR _actor_id IS NULL OR _operation_id IS NULL
    OR _outcome IS NULL OR _outcome NOT IN (
      'capability_succeeded', 'capability_failed', 'capability_refused',
      'capability_unreachable', 'capability_outcome_unknown', 'capability_completed_unrecorded'
    )
    OR coalesce(_evidence_sha256, '') !~ '^[a-f0-9]{64}$' THEN
    RETURN jsonb_build_object('state', 'invalid');
  END IF;

  -- Serialize this operation across the original service's retries, then hold
  -- the current authoritative membership while filing its outcome.
  PERFORM pg_advisory_xact_lock(hashtextextended(
    'cloud_source_admission:' || _tenant_id::text || ':' || _operation_id::text, 0
  ));
  PERFORM 1 FROM public.tenant_members AS member
  WHERE member.tenant_id = _tenant_id AND member.user_id = _actor_id AND member.status = 'active'
  FOR SHARE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('state', 'denied');
  END IF;

  prior := public.read_cloud_source_admission_rail_v1(_tenant_id, _actor_id, _operation_id);
  IF prior->>'state' = 'not_found' THEN
    PERFORM public.record_capability_run(
      _tenant_id, _actor_id, 'cloud_source_admission', _outcome, _operation_id,
      _detail => jsonb_build_object(
        'contract', 'paige.cloud.repository-source-admission.v1',
        'evidenceSha256', _evidence_sha256
      )
    );
    prior := public.read_cloud_source_admission_rail_v1(_tenant_id, _actor_id, _operation_id);
  END IF;
  IF prior->>'state' IN ('recorded', 'not_succeeded')
    AND prior#>>'{receipt,outcome}' = _outcome
    AND prior#>>'{receipt,detail,evidenceSha256}' = _evidence_sha256 THEN
    RETURN prior;
  END IF;
  RETURN jsonb_build_object('state', 'conflict');
END
$$;

REVOKE ALL ON FUNCTION public.read_cloud_source_admission_rail_v1(uuid, uuid, uuid)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.record_cloud_source_admission_rail_v1(uuid, uuid, uuid, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.read_cloud_source_admission_rail_v1(uuid, uuid, uuid)
  TO service_role;
GRANT EXECUTE ON FUNCTION public.record_cloud_source_admission_rail_v1(uuid, uuid, uuid, text, text)
  TO service_role;

COMMIT;
