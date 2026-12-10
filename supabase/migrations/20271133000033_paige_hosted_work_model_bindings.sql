-- ANT-176/183 — bounded source implementation of the missing per-thread
-- AskModelBinding producer. NO binding row is created by this migration.
--
-- The recovered adapter ask-work-host.ts requires a binding containing
-- workId/workVersion/workAttempt plus turnId/requestId/contractRevision/
-- servingRelease/model/artifactDigest. No such producer exists in the
-- original tree. This migration derives EVERY identity field from original
-- records (durable work + chat turn + verified thread scope) and takes ONLY
-- serving facts (contract revision, serving release, model, artifact digest)
-- from a deployment-configured table under the FULL Cloud scope.
--
-- Callable by authenticated callers only: auth.uid() must equal the actor
-- and the thread's caller_user_id/tenant/audience are re-proved inside.
-- No service-role bypass of original authenticated execution.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

CREATE TABLE public.paige_hosted_work_model_config (
  organization      text        NOT NULL,
  project           text        NOT NULL,
  application       text        NOT NULL,
  environment       text        NOT NULL,
  contract_revision text        NOT NULL,
  serving_release   text        NOT NULL,
  model             text        NOT NULL,
  artifact_digest   text        NOT NULL,
  enabled           boolean     NOT NULL DEFAULT true,
  verified_at       timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (organization, project, application, environment),
  CONSTRAINT paige_hosted_work_model_config_format_ck CHECK (
    organization ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$' AND
    project ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$' AND
    application ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$' AND
    environment ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$' AND
    contract_revision ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$' AND
    serving_release ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$' AND
    model ~ '^[A-Za-z0-9][A-Za-z0-9_.:@/-]{0,191}$' AND
    artifact_digest ~ '^[0-9a-f]{64}$'
  )
);
COMMENT ON TABLE public.paige_hosted_work_model_config IS
  'ANT-183 deployment-supplied serving facts only; no identity, tenant or thread is stored here.';
ALTER TABLE public.paige_hosted_work_model_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.paige_hosted_work_model_config FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.paige_hosted_work_model_config FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.paige_hosted_work_binding(
  p_organization text, p_project text, p_application text, p_environment text,
  p_thread uuid, p_actor uuid, p_tenant uuid, p_intent uuid
)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $binding$
DECLARE
  caller uuid := auth.uid();
  thread_row record;
  work_row record;
  turn_row record;
  config_row record;
  request_id text;
BEGIN
  IF caller IS NULL OR caller <> p_actor OR p_thread IS NULL OR p_tenant IS NULL OR p_intent IS NULL THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;
  IF p_organization IS NULL OR p_project IS NULL OR p_application IS NULL OR p_environment IS NULL THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;

  SELECT t.tenant_id, t.caller_user_id, t.audience, t.is_archived INTO thread_row
    FROM public.paige_chat_threads t WHERE t.id = p_thread;
  IF NOT FOUND OR thread_row.tenant_id IS DISTINCT FROM p_tenant OR
     thread_row.tenant_id IS DISTINCT FROM public.current_user_tenant_id() OR
     thread_row.caller_user_id IS DISTINCT FROM p_actor OR
     thread_row.audience <> 'workspace' OR coalesce(thread_row.is_archived, false) THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;

  SELECT w.id, w.version, w.attempt_count, w.lease_until, w.status INTO work_row
    FROM public.paige_durable_work w
   WHERE w.tenant_id = p_tenant AND w.initiating_user_id = p_actor AND w.intent_id = p_intent;
  IF NOT FOUND OR work_row.status <> 'claimed' OR work_row.lease_until IS NULL OR
     work_row.lease_until <= now() THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;

  SELECT t.id, t.bundle_ref INTO turn_row
    FROM public.paige_chat_turns t
   WHERE t.thread_id = p_thread AND t.interactive_intent_id = p_intent
   ORDER BY t.seq DESC LIMIT 1;
  IF NOT FOUND OR turn_row.id IS NULL THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;
  request_id := coalesce(turn_row.bundle_ref -> 'interactive' ->> 'request_intent_id', p_intent::text);

  SELECT c.contract_revision, c.serving_release, c.model, c.artifact_digest INTO config_row
    FROM public.paige_hosted_work_model_config c
   WHERE c.organization = p_organization AND c.project = p_project
     AND c.application = p_application AND c.environment = p_environment
     AND c.enabled;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('outcome', 'needs_config');
  END IF;

  RETURN jsonb_build_object(
    'outcome', 'bound',
    'data', jsonb_build_object(
      'organization', p_organization, 'project', p_project,
      'application', p_application, 'environment', p_environment,
      'workId', work_row.id::text, 'workVersion', work_row.version,
      'workAttempt', work_row.attempt_count,
      'turnId', turn_row.id::text, 'requestId', request_id,
      'contractRevision', config_row.contract_revision,
      'servingRelease', config_row.serving_release,
      'model', config_row.model, 'artifactDigest', config_row.artifact_digest
    ),
    'expiresAt', extract(epoch from work_row.lease_until)::bigint
  );
END
$binding$;
REVOKE ALL ON FUNCTION public.paige_hosted_work_binding(text,text,text,text,uuid,uuid,uuid,uuid)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.paige_hosted_work_binding(text,text,text,text,uuid,uuid,uuid,uuid)
  TO authenticated;

-- readTurnLease binding variant: the adapter passes AskModelBinding, which
-- carries workId but no thread/intent. Derive ALL scope facts from the
-- original durable-work row itself; never trust caller-supplied identity.
CREATE OR REPLACE FUNCTION public.paige_hosted_work_binding_by_work(
  p_organization text, p_project text, p_application text, p_environment text,
  p_work uuid, p_actor uuid
)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $by_work$
DECLARE
  caller uuid := auth.uid();
  work_row record;
  thread_row record;
  turn_row record;
  config_row record;
  request_id text;
BEGIN
  IF caller IS NULL OR caller <> p_actor OR p_work IS NULL OR
     p_organization IS NULL OR p_project IS NULL OR p_application IS NULL OR p_environment IS NULL THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;
  SELECT * INTO work_row FROM public.paige_durable_work w WHERE w.id = p_work;
  IF NOT FOUND OR work_row.initiating_user_id IS DISTINCT FROM p_actor OR
     work_row.status <> 'claimed' OR work_row.lease_until IS NULL OR work_row.lease_until <= now() OR
     work_row.thread_id IS NULL THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;
  SELECT t.tenant_id, t.caller_user_id, t.audience, t.is_archived INTO thread_row
    FROM public.paige_chat_threads t WHERE t.id = work_row.thread_id;
  IF NOT FOUND OR thread_row.caller_user_id IS DISTINCT FROM p_actor OR
     work_row.tenant_id IS DISTINCT FROM thread_row.tenant_id OR
     thread_row.tenant_id IS DISTINCT FROM public.current_user_tenant_id() OR
     work_row.tenant_id IS DISTINCT FROM public.current_user_tenant_id() OR
     thread_row.audience <> 'workspace' OR coalesce(thread_row.is_archived, false) THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;
  SELECT t.id, t.bundle_ref INTO turn_row
    FROM public.paige_chat_turns t
   WHERE t.thread_id = work_row.thread_id AND t.interactive_intent_id = work_row.intent_id
   ORDER BY t.seq DESC LIMIT 1;
  IF NOT FOUND THEN RETURN jsonb_build_object('outcome', 'absent'); END IF;
  request_id := coalesce(turn_row.bundle_ref -> 'interactive' ->> 'request_intent_id', work_row.intent_id::text);
  SELECT c.contract_revision, c.serving_release, c.model, c.artifact_digest INTO config_row
    FROM public.paige_hosted_work_model_config c
   WHERE c.organization = p_organization AND c.project = p_project
     AND c.application = p_application AND c.environment = p_environment AND c.enabled;
  IF NOT FOUND THEN RETURN jsonb_build_object('outcome', 'needs_config'); END IF;
  RETURN jsonb_build_object(
    'outcome', 'bound',
    'data', jsonb_build_object(
      'organization', p_organization, 'project', p_project,
      'application', p_application, 'environment', p_environment,
      'workId', work_row.id::text, 'workVersion', work_row.version,
      'workAttempt', work_row.attempt_count,
      'turnId', turn_row.id::text, 'requestId', request_id,
      'contractRevision', config_row.contract_revision,
      'servingRelease', config_row.serving_release,
      'model', config_row.model, 'artifactDigest', config_row.artifact_digest
    ),
    'expiresAt', extract(epoch from work_row.lease_until)::bigint
  );
END
$by_work$;
REVOKE ALL ON FUNCTION public.paige_hosted_work_binding_by_work(text,text,text,text,uuid,uuid)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.paige_hosted_work_binding_by_work(text,text,text,text,uuid,uuid)
  TO authenticated;

-- readRecordedWork port: read-only reopen of the original recorded
-- conversation and its durable event source. No Work is created, no turn is
-- retried and no event is produced here; the adapter owns replay permission.
CREATE OR REPLACE FUNCTION public.paige_hosted_work_recorded(
  p_organization text, p_project text, p_application text, p_environment text,
  p_thread uuid, p_actor uuid, p_after text
)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $recorded$
DECLARE
  caller uuid := auth.uid();
  thread_row record;
  work_row record;
  after_row record;
  work_key jsonb;
  cursor_key jsonb;
  events jsonb;
  after_seq bigint;
BEGIN
  IF caller IS NULL OR caller <> p_actor OR p_thread IS NULL OR
     p_organization IS NULL OR p_project IS NULL OR p_application IS NULL OR p_environment IS NULL THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;
  SELECT t.tenant_id, t.caller_user_id, t.audience, t.is_archived INTO thread_row
    FROM public.paige_chat_threads t WHERE t.id = p_thread;
  IF NOT FOUND OR thread_row.caller_user_id IS DISTINCT FROM p_actor OR
     thread_row.tenant_id IS DISTINCT FROM public.current_user_tenant_id() OR
     thread_row.audience <> 'workspace' OR coalesce(thread_row.is_archived, false) THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;
  SELECT w.id, w.version, w.attempt_count, w.intent_id INTO work_row
    FROM public.paige_durable_work w
   WHERE w.tenant_id = thread_row.tenant_id AND w.initiating_user_id = p_actor AND w.thread_id = p_thread
   ORDER BY w.created_at DESC LIMIT 1;
  IF NOT FOUND THEN RETURN jsonb_build_object('outcome', 'absent'); END IF;

  work_key := jsonb_build_object(
    'scope', jsonb_build_object('organization', p_organization, 'project', p_project,
      'application', p_application, 'environment', p_environment),
    'actorId', p_actor::text, 'chatId', p_thread::text, 'workId', work_row.id::text,
    'workVersion', work_row.version, 'workAttempt', work_row.attempt_count);

  IF p_after IS NOT NULL THEN
    SELECT t.id, t.seq INTO after_row FROM public.paige_chat_turns t
     WHERE t.thread_id = p_thread AND t.id::text = p_after;
    IF NOT FOUND THEN RETURN jsonb_build_object('outcome', 'absent'); END IF;
    after_seq := after_row.seq;
    cursor_key := work_key || jsonb_build_object('workVersion', 1, 'workAttempt', 1);
  END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object('id', t.id::text,
      'data', jsonb_build_object('seq', t.seq, 'role', t.role, 'content', t.content,
                                 'bundle_ref', coalesce(t.bundle_ref, '{}'::jsonb)))
      ORDER BY t.seq ASC), '[]'::jsonb) INTO events
    FROM public.paige_chat_turns t
   WHERE t.thread_id = p_thread AND (after_seq IS NULL OR t.seq > after_seq);

  RETURN jsonb_build_object('outcome', 'recorded', 'work', work_key,
    'cursor', CASE WHEN p_after IS NULL THEN 'null'::jsonb
      ELSE jsonb_build_object('id', p_after, 'work', cursor_key) END,
    'events', events);
END
$recorded$;
REVOKE ALL ON FUNCTION public.paige_hosted_work_recorded(text,text,text,text,uuid,uuid,text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.paige_hosted_work_recorded(text,text,text,text,uuid,uuid,text)
  TO authenticated;

COMMIT;
