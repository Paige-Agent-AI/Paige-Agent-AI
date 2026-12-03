\set ON_ERROR_STOP on

-- Run only with the existing source-first harness on its fresh loopback cluster.
-- The extended runner calls this only after the original split suite and backup/restore passed.
DO $sandbox$
BEGIN
  IF current_database() IS DISTINCT FROM 'original_rail'
    OR inet_server_addr() IS DISTINCT FROM '127.0.0.1'::inet
    OR replace(current_setting('data_directory'), chr(92), '/') !~ '/paige-rail-native-[^/]+/database$' THEN
    RAISE EXCEPTION 'Rail identity proof requires the disposable source-first harness';
  END IF;
END
$sandbox$;

\if :{?rail_proof_stage}
\else
  DO $ BEGIN RAISE EXCEPTION 'Rail split stage requires the extended source-first runner'; END $;
\endif

BEGIN;

ALTER ROLE paige_rail_runtime LOGIN NOINHERIT;
CREATE ROLE paige_rail_readback LOGIN NOINHERIT;
CREATE ROLE rail_split_writer_owner NOLOGIN NOINHERIT;
CREATE ROLE rail_split_reader_owner NOLOGIN NOINHERIT;

ALTER FUNCTION public.record_cloud_source_admission_rail_v1(uuid,uuid,uuid,text,text)
  OWNER TO rail_split_writer_owner;
ALTER FUNCTION public.read_cloud_source_admission_rail_v1(uuid,uuid,uuid)
  OWNER TO rail_split_reader_owner;

REVOKE EXECUTE ON FUNCTION public.read_cloud_source_admission_rail_v1(uuid,uuid,uuid)
  FROM paige_rail_runtime;
GRANT EXECUTE ON FUNCTION public.read_cloud_source_admission_rail_v1(uuid,uuid,uuid)
  TO paige_rail_readback, rail_split_writer_owner;
GRANT EXECUTE ON FUNCTION public.record_capability_run(uuid,uuid,text,text,uuid,text,text,uuid,text,jsonb)
  TO rail_split_writer_owner;

GRANT SELECT (tenant_id, user_id, status) ON public.tenant_members
  TO rail_split_writer_owner, rail_split_reader_owner;
-- The original writer locks the active membership row FOR SHARE. PostgreSQL
-- requires one UPDATE column for the lock. The fixture forbids actual updates.
GRANT UPDATE (status) ON public.tenant_members TO rail_split_writer_owner;
CREATE POLICY rail_split_membership_select ON public.tenant_members
  FOR SELECT TO rail_split_writer_owner, rail_split_reader_owner
  USING (status = 'active');
CREATE POLICY rail_split_membership_lock ON public.tenant_members
  FOR UPDATE TO rail_split_writer_owner
  USING (status = 'active') WITH CHECK (false);

GRANT SELECT (id, tenant_id, actor_id, source_kind, source_id, source_revision,
  capability_key, outcome, detail) ON public.paige_workspace_events TO rail_split_reader_owner;
CREATE POLICY rail_split_receipt_select ON public.paige_workspace_events
  FOR SELECT TO rail_split_reader_owner
  -- The existing adapter must observe unrelated capability receipts for the
  -- same operation and fail closed on conflict.
  USING (source_kind = 'capability_run');

\ir rail-split-acl-check.sql

\set tenant '10000000-0000-4000-8000-000000000001'
\set actor '10000000-0000-4000-8000-000000000003'
\set operation '10000000-0000-4000-8000-000000000061'
\set prior_actor '10000000-0000-4000-8000-000000000002'
\set unrelated '10000000-0000-4000-8000-000000000013'

-- The original fixture revokes this member after seeding its unrelated receipt.
-- Reactivate only that synthetic membership to reach the conflict branch here.
UPDATE public.tenant_members SET status = 'active'
WHERE tenant_id = :'tenant' AND user_id = :'prior_actor';

-- Change session authorization as well as current role so ordinary PostgreSQL
-- privilege checks exercise each login independently. No network auth is claimed.
SET SESSION AUTHORIZATION paige_rail_runtime;

SELECT public.record_cloud_source_admission_rail_v1(
  :'tenant', :'actor', :'operation', 'capability_succeeded', repeat('d', 64)) AS writer_receipt
\gset

SELECT public.record_cloud_source_admission_rail_v1(
  :'tenant', :'actor', :'operation', 'capability_succeeded', repeat('d', 64)) = :'writer_receipt'::jsonb
  AS writer_replay_matches
\gset

SELECT public.record_cloud_source_admission_rail_v1(
  :'tenant', :'prior_actor', :'unrelated', 'capability_outcome_unknown', repeat('d', 64)) =
  '{"state":"conflict"}'::jsonb AS unrelated_write_denied
\gset

DO $writer_denials$
BEGIN
  BEGIN
    PERFORM public.read_cloud_source_admission_rail_v1(
      '10000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000003',
      '10000000-0000-4000-8000-000000000061');
    RAISE EXCEPTION 'writer login invoked the reader adapter';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM id FROM public.paige_workspace_events LIMIT 1;
    RAISE EXCEPTION 'writer login selected a ledger column';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END
$writer_denials$;

RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION paige_rail_readback;

SELECT public.read_cloud_source_admission_rail_v1(:'tenant', :'actor', :'operation') AS reader_receipt,
  public.read_cloud_source_admission_rail_v1(
    '10000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000006',
    :'operation') = '{"state":"not_found"}'::jsonb AS foreign_denied,
  public.read_cloud_source_admission_rail_v1(:'tenant', :'prior_actor', :'unrelated') =
    '{"state":"conflict"}'::jsonb AS unrelated_read_denied
\gset

DO $reader_denials$
BEGIN
  BEGIN
    PERFORM public.record_cloud_source_admission_rail_v1(
      '10000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000003',
      '10000000-0000-4000-8000-000000000061', 'capability_succeeded', repeat('d', 64));
    RAISE EXCEPTION 'readback login invoked the writer adapter';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    PERFORM id FROM public.paige_workspace_events LIMIT 1;
    RAISE EXCEPTION 'readback login selected a ledger column';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
END
$reader_denials$;

RESET SESSION AUTHORIZATION;
SELECT coalesce(
  :'writer_receipt'::jsonb = :'reader_receipt'::jsonb
  AND :'writer_receipt'::jsonb->>'state' = 'recorded'
  AND nullif(:'writer_receipt'::jsonb#>>'{receipt,id}', '') IS NOT NULL
  AND :'writer_replay_matches'::boolean AND :'foreign_denied'::boolean
  AND :'unrelated_read_denied'::boolean AND :'unrelated_write_denied'::boolean
  AND (SELECT count(*) FROM public.paige_workspace_events
    WHERE tenant_id = :'tenant'::uuid AND source_kind = 'capability_run' AND source_id = :'operation'::uuid) = 1
  AND (SELECT count(*) = 1 AND bool_and(capability_key = 'crm_task_update') FROM public.paige_workspace_events
    WHERE tenant_id = :'tenant'::uuid AND source_kind = 'capability_run' AND source_id = :'unrelated'::uuid),
  false) AS split_receipt_verified
\gset
\if :split_receipt_verified
\else
  DO $$ BEGIN RAISE EXCEPTION 'split receipt equality, idempotency, original ledger or foreign denial failed'; END $$;
\endif

SAVEPOINT before_revocation_negative;

UPDATE public.tenant_members SET status = 'revoked'
WHERE tenant_id = :'tenant' AND user_id = :'actor';

\set revoked_operation '10000000-0000-4000-8000-000000000062'
SET SESSION AUTHORIZATION paige_rail_runtime;
SELECT public.record_cloud_source_admission_rail_v1(
  :'tenant', :'actor', :'revoked_operation', 'capability_succeeded', repeat('d', 64)) =
  '{"state":"denied"}'::jsonb AS revoked_write_denied
\gset
RESET SESSION AUTHORIZATION;
SELECT :'revoked_write_denied'::boolean AND NOT EXISTS (
  SELECT FROM public.paige_workspace_events
  WHERE tenant_id = :'tenant'::uuid AND source_id = :'revoked_operation'::uuid
) AS no_revoked_write
\gset
\if :no_revoked_write
\else
  DO $$ BEGIN RAISE EXCEPTION 'writer accepted revoked membership or appended a receipt'; END $$;
\endif

SET SESSION AUTHORIZATION paige_rail_readback;
SELECT public.read_cloud_source_admission_rail_v1(:'tenant', :'actor', :'operation') =
  '{"state":"denied"}'::jsonb AS revoked_denied
\gset
RESET SESSION AUTHORIZATION;
\if :revoked_denied
\else
  DO $$ BEGIN RAISE EXCEPTION 'readback accepted revoked membership'; END $$;
\endif

-- Keep the same authorized state used for the first receipt read. The extended
-- runner backs up this committed split configuration, including grants and RLS.
ROLLBACK TO SAVEPOINT before_revocation_negative;
COMMIT;
\echo PASS: separate Rail SQL identities staged for backup after unchanged negative checks
