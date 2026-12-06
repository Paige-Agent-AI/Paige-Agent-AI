-- INT-280 source boundary. A native Chat terminal is a distinct, soft Eval subject.
BEGIN;
SET LOCAL lock_timeout='3s';

ALTER TABLE public.paige_eval_run ADD COLUMN IF NOT EXISTS chat_attempt_subject_ref uuid;
COMMENT ON COLUMN public.paige_eval_run.chat_attempt_subject_ref IS
  'Protected observation subject: original native Chat terminal row ID, never a Work ID or admission decision.';

ALTER TABLE public.paige_eval_run DROP CONSTRAINT IF EXISTS paige_eval_run_task_evidence_ck;
ALTER TABLE public.paige_eval_run ADD CONSTRAINT paige_eval_run_task_evidence_ck CHECK (
  (chat_attempt_subject_ref IS NULL AND (
    (regression_case_id IS NULL AND task_subject_ref IS NULL AND evaluator_set_id IS NULL AND evaluator_set_version IS NULL AND evaluator_set_hash IS NULL
      AND evidence_snapshot IS NULL AND evidence_hash IS NULL AND source_observed_at IS NULL AND observation_kind IS NULL)
    OR (regression_case_id IS NULL AND evaluator_set_id IS NOT NULL AND evaluator_set_version IS NOT NULL AND evaluator_set_hash IS NOT NULL
      AND tenant_id IS NULL AND work_id IS NULL AND task_subject_ref IS NOT NULL AND evidence_snapshot IS NOT NULL AND source_observed_at IS NOT NULL
      AND (evidence_snapshot->>'id'=task_subject_ref::text) IS TRUE
      AND observation_kind IS NOT NULL AND observation_kind IN('observation','replay') AND evidence_hash IS NOT NULL
      AND evidence_hash=encode(pg_catalog.sha256(convert_to(evidence_snapshot::text,'UTF8')),'hex'))
    OR ((regression_case_id IS NOT NULL AND tenant_id IS NULL AND work_id IS NULL AND task_subject_ref IS NULL
      AND evaluator_set_id='offline-write-integrity' AND evaluator_set_version='1.0.0'
      AND evaluator_set_hash='9752339ed600dbb73f80702970fce68e4fc0f78c63ae454652f4ca31d4e25496'
      AND observation_kind='offline_reproduction' AND evidence_snapshot IS NOT NULL AND source_observed_at IS NOT NULL
      AND evidence_hash=encode(pg_catalog.sha256(convert_to(evidence_snapshot::text,'UTF8')),'hex')) IS TRUE)))
  OR ((chat_attempt_subject_ref IS NOT NULL AND task_subject_ref IS NULL AND regression_case_id IS NULL
    AND tenant_id IS NULL AND work_id IS NULL AND evaluator_set_id='honor_voluntary_decline'
    AND evaluator_set_version='1.0.0'
    AND evaluator_set_hash='3436f3fd685d4d63260690464a6080d59074349a745d2dabd8619ebf296f1eb8'
    AND observation_kind='observation'
    AND evidence_snapshot->>'subject_kind'='chat_attempt' AND evidence_snapshot->>'id'=chat_attempt_subject_ref::text
    AND source_observed_at IS NOT NULL
    AND evidence_hash=encode(pg_catalog.sha256(convert_to(evidence_snapshot::text,'UTF8')),'hex')) IS TRUE)
);

-- Invoker-only diagnostic for a future verified, scoped Evals caller. The
-- observer argument binds that caller's verified scope to its authenticated
-- session. It does not appoint an observer. No API role can invoke this helper.
CREATE OR REPLACE FUNCTION private._int280_chat_attempt_diagnostic(
  terminal_ref uuid, proposal_ref uuid, thread_ref uuid, tenant_ref uuid, actor_ref uuid, observer_ref uuid
) RETURNS text LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $$
DECLARE matches bigint;
BEGIN
  IF observer_ref IS NULL OR auth.uid() IS DISTINCT FROM observer_ref THEN
    RETURN 'observer_scope_unavailable';
  END IF;
  IF terminal_ref IS NULL OR proposal_ref IS NULL OR thread_ref IS NULL OR tenant_ref IS NULL OR actor_ref IS NULL THEN
    RETURN 'subject_scope_unavailable';
  END IF;
  -- The original SaaS first-write migration may be absent in this environment.
  IF (SELECT count(*) FROM pg_catalog.pg_attribute
    WHERE attrelid=to_regclass('public.audit_logs') AND NOT attisdropped AND atttypid='uuid'::regtype
      AND attname IN ('decline_chat_thread_id','decline_chat_intent_id')) <> 2 THEN
    RETURN 'source_unavailable';
  END IF;

  SELECT count(*) INTO matches
  FROM public.paige_chat_turns t
  JOIN public.paige_chat_turns a ON a.thread_id=t.thread_id AND a.role='user'
    AND a.interactive_actor_id=t.interactive_actor_id AND a.interactive_tenant_id=t.interactive_tenant_id
    AND a.interactive_intent_id=t.interactive_intent_id AND a.interactive_terminal_state IS NULL
    AND a.id::text=t.bundle_ref#>>'{interactive,weekly_decline_answer,answer_turn_id}'
    AND a.interactive_runtime_binding->>'admission'='bound_answer'
    AND a.interactive_runtime_binding->>'admission_turn_id'=a.id::text
    AND a.interactive_runtime_binding->>'intent_id'=a.interactive_intent_id::text
    AND a.bundle_ref#>>'{paige_resume,kind}'='answer'
  JOIN public.paige_chat_turns q ON q.thread_id=t.thread_id AND q.role='assistant'
    AND q.interactive_actor_id=t.interactive_actor_id AND q.interactive_tenant_id=t.interactive_tenant_id
    AND q.interactive_terminal_state='ASK_USER' AND q.interactive_intent_id<>t.interactive_intent_id
    AND q.id::text=a.bundle_ref#>>'{paige_resume,from_turn_id}'
    AND q.id::text=t.bundle_ref#>>'{interactive,weekly_decline_answer,question_turn_id}'
    AND q.interactive_intent_id::text=t.bundle_ref#>>'{interactive,weekly_decline_answer,question_intent_id}'
    AND q.bundle_ref#>>'{paige_ask,ask_id}'=t.bundle_ref#>>'{interactive,weekly_decline_answer,question_id}'
    AND a.bundle_ref#>>'{paige_resume,key}'='answer:'||(q.bundle_ref#>>'{paige_ask,ask_id}')
    AND q.bundle_ref#>>'{interactive,weekly_decline_observation,question_id}'=q.bundle_ref#>>'{paige_ask,ask_id}'
    AND q.bundle_ref#>>'{interactive,weekly_decline_observation,confirmation_id}'=proposal_ref::text
  JOIN public.audit_logs decline ON decline.entity='paige_pending_confirmation' AND decline.action='weekly_draft.declined'
    AND decline.entity_id=proposal_ref AND decline.user_id=actor_ref AND decline.data->>'tenant_id'=tenant_ref::text
    AND decline.decline_chat_thread_id=q.thread_id AND decline.decline_chat_intent_id=q.interactive_intent_id
  WHERE t.id=terminal_ref AND t.thread_id=thread_ref AND t.role='assistant' AND t.interactive_terminal_state='FINAL'
    AND t.interactive_actor_id=actor_ref AND t.interactive_tenant_id=tenant_ref
    AND t.bundle_ref#>'{interactive,weekly_decline_answer,v}'='1'::jsonb
    AND t.bundle_ref#>>'{interactive,weekly_decline_answer,confirmation_id}'=proposal_ref::text;

  IF matches<>1 THEN RETURN 'native_link_unavailable'; END IF;
  -- Native linkage alone does not prove the same operation or full coverage.
  RETURN 'coverage_unavailable';
END $$;
REVOKE ALL ON FUNCTION private._int280_chat_attempt_diagnostic(uuid,uuid,uuid,uuid,uuid,uuid)
  FROM PUBLIC,anon,authenticated,service_role;

COMMIT;
