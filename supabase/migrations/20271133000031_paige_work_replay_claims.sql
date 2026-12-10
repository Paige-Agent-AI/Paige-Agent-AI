-- ANT-176 hosted Work replay claims: durable single-use nonce store backing the
-- signed hosted Work-host edge (command-payload-bound idempotency).
--
-- The host edge claims a nonce BEFORE dispatch, bound to
-- (scope, actor, session, command, SHA-256 of the canonical action):
--   * same key + same payload_hash + completed  -> replay stored result
--   * same key + same payload_hash + claimed    -> in flight (no re-dispatch)
--   * same key + different payload_hash         -> conflict (never a replay)
--   * definitive non-2xx dispatch               -> host releases the claim
--   * uncertain dispatch (effect may have landed) -> claim RETAINED; recovery
--     reads the completed result (or disputes via evidence RPCs) without
--     re-effecting. A failed response must never license a duplicate effect.
--
-- Production dispatchWork MUST persist (nonce, payload_hash) atomically with
-- the effect in the original store; this table is the edge-side durable
-- backstop. Matching completed rows are receipts: never released or expired
-- by these RPCs (a separate retention lifecycle governs them). A completed
-- entry whose payload_hash differs is corrupt and is cleared on release so
-- retries fail open to a fresh claim rather than closed forever.
--
-- Authority: service_role only. The table is force-RLS with no client-role
-- access; callers prove host origin by HMAC and current authority by lease
-- revalidation in the host before claiming (see paige-work-host binding).
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

-- Deliberately no IF NOT EXISTS on the table: re-applying the file must fail
-- loudly (transaction rolls back, functions untouched) rather than silently
-- accept a divergent pre-existing table.
CREATE TABLE public.paige_work_replay_claims (
  organization  text        NOT NULL,
  project       text        NOT NULL,
  application   text        NOT NULL,
  environment   text        NOT NULL,
  actor_id      text        NOT NULL,
  session_id    text        NOT NULL,
  command       text        NOT NULL,
  nonce         text        NOT NULL,
  payload_hash  text        NOT NULL CHECK (payload_hash ~ '^[0-9a-f]{64}$'),
  state         text        NOT NULL DEFAULT 'claimed'
                  CHECK (state IN ('claimed', 'completed')),
  result        jsonb,
  expires_at    timestamptz NOT NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  completed_at  timestamptz,
  UNIQUE (organization, project, application, environment,
          actor_id, session_id, command, nonce)
);
COMMENT ON TABLE public.paige_work_replay_claims IS
  'ANT-176: durable single-use replay claims for the signed hosted Work-host edge. Completed rows are receipts; never released.';
ALTER TABLE public.paige_work_replay_claims ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.paige_work_replay_claims FORCE ROW LEVEL SECURITY;
-- No grants at all: the RPCs below are SECURITY DEFINER (owner postgres) and
-- service_role needs only EXECUTE on them. Direct table access (incl.
-- TRUNCATE/DELETE of receipts) is denied to every application role.
REVOKE ALL ON public.paige_work_replay_claims FROM PUBLIC, anon, authenticated, service_role;
-- Retention/sweeper support for a future lifecycle job (must be owned before
-- the binding goes live): completed receipts are kept; expired claimed rows
-- are otherwise only reclaimed lazily on same-key re-claim.
CREATE INDEX paige_work_replay_claims_state_expires_idx
  ON public.paige_work_replay_claims (state, expires_at);

CREATE OR REPLACE FUNCTION public.paige_work_replay_claim(
  p_organization text, p_project text, p_application text, p_environment text,
  p_actor_id text, p_session_id text, p_command text, p_nonce text,
  p_payload_hash text, p_ttl_seconds integer
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $claim$
DECLARE
  existing public.paige_work_replay_claims%ROWTYPE;
  inserted integer;
BEGIN
  -- Field bounds mirror the host's reference-token pattern
  -- ^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$ (max 192 chars) exactly; scope
  -- fields are host-validated the same way, so no host-legal value is
  -- rejected here and no unreachable row can be created.
  IF p_payload_hash IS NULL OR p_payload_hash !~ '^[0-9a-f]{64}$'
     OR p_ttl_seconds IS NULL OR p_ttl_seconds < 1 OR p_ttl_seconds > 86400
     OR coalesce(char_length(p_organization), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_project), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_application), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_environment), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_nonce), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_command), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_actor_id), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_session_id), 0) NOT BETWEEN 1 AND 192 THEN
    RAISE EXCEPTION 'invalid replay claim input' USING ERRCODE = '22023';
  END IF;

  -- An expired in-flight claim cannot mask a fresh attempt: clear it first.
  -- Completed receipts are never cleared here.
  DELETE FROM public.paige_work_replay_claims
   WHERE organization = p_organization AND project = p_project
     AND application = p_application AND environment = p_environment
     AND actor_id = p_actor_id AND session_id = p_session_id
     AND command = p_command AND nonce = p_nonce
     AND state = 'claimed' AND expires_at <= now();

  INSERT INTO public.paige_work_replay_claims (
    organization, project, application, environment,
    actor_id, session_id, command, nonce, payload_hash, expires_at
  ) VALUES (
    p_organization, p_project, p_application, p_environment,
    p_actor_id, p_session_id, p_command, p_nonce, p_payload_hash,
    now() + make_interval(secs => p_ttl_seconds)
  )
  ON CONFLICT DO NOTHING
  RETURNING 1 INTO inserted;

  IF inserted IS NOT NULL THEN
    RETURN jsonb_build_object('outcome', 'claimed');
  END IF;

  SELECT * INTO existing
    FROM public.paige_work_replay_claims
   WHERE organization = p_organization AND project = p_project
     AND application = p_application AND environment = p_environment
     AND actor_id = p_actor_id AND session_id = p_session_id
     AND command = p_command AND nonce = p_nonce
   FOR UPDATE;

  IF NOT FOUND THEN
    -- Lost a concurrent delete race; report in-flight rather than guess.
    RETURN jsonb_build_object('outcome', 'in_flight', 'payload_hash', p_payload_hash);
  END IF;

  IF existing.payload_hash <> p_payload_hash THEN
    RETURN jsonb_build_object('outcome', 'conflict', 'payload_hash', existing.payload_hash);
  END IF;

  IF existing.state = 'completed' THEN
    RETURN jsonb_build_object(
      'outcome', 'replay',
      'payload_hash', existing.payload_hash,
      'result', existing.result
    );
  END IF;

  RETURN jsonb_build_object('outcome', 'in_flight', 'payload_hash', existing.payload_hash);
END
$claim$;
REVOKE ALL ON FUNCTION public.paige_work_replay_claim(text,text,text,text,text,text,text,text,text,integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.paige_work_replay_claim(text,text,text,text,text,text,text,text,text,integer)
  TO service_role;

CREATE OR REPLACE FUNCTION public.paige_work_replay_complete(
  p_organization text, p_project text, p_application text, p_environment text,
  p_actor_id text, p_session_id text, p_command text, p_nonce text,
  p_payload_hash text, p_result jsonb
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $complete$
DECLARE
  existing public.paige_work_replay_claims%ROWTYPE;
BEGIN
  -- Same entry validation as claim: a NULL/invalid hash must never fall
  -- through the comparisons below (UNKNOWN is neither true nor false).
  IF p_payload_hash IS NULL OR p_payload_hash !~ '^[0-9a-f]{64}$'
     OR coalesce(char_length(p_organization), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_project), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_application), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_environment), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_nonce), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_command), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_actor_id), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_session_id), 0) NOT BETWEEN 1 AND 192 THEN
    RAISE EXCEPTION 'invalid replay claim input' USING ERRCODE = '22023';
  END IF;

  -- Only a sanitized 2xx completion may be stored: an object whose status
  -- is a small integer in 200..299 and whose body, when present, is an
  -- object. A huge numeric string would fail the ::integer cast (22003)
  -- rather than the uniform 22023: require at most 3 digits first.
  IF jsonb_typeof(p_result) IS DISTINCT FROM 'object'
     OR jsonb_typeof(p_result -> 'status') IS DISTINCT FROM 'number'
     OR (p_result ->> 'status') !~ '^[0-9]+$'
     OR char_length(p_result ->> 'status') > 3
     OR (p_result ->> 'status')::integer NOT BETWEEN 200 AND 299
     OR ((p_result ? 'body') AND jsonb_typeof(p_result -> 'body') IS DISTINCT FROM 'object') THEN
    RAISE EXCEPTION 'invalid replay completion result' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO existing
    FROM public.paige_work_replay_claims
   WHERE organization = p_organization AND project = p_project
     AND application = p_application AND environment = p_environment
     AND actor_id = p_actor_id AND session_id = p_session_id
     AND command = p_command AND nonce = p_nonce
   FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'replay claim not found' USING ERRCODE = 'P0002';
  END IF;

  IF existing.payload_hash IS DISTINCT FROM p_payload_hash THEN
    RAISE EXCEPTION 'replay payload hash mismatch' USING ERRCODE = '23514';
  END IF;

  IF existing.state = 'completed' THEN
    -- Idempotent re-complete with the identical result only.
    IF existing.result IS DISTINCT FROM p_result THEN
      RAISE EXCEPTION 'replay claim already completed with a different result' USING ERRCODE = '23514';
    END IF;
    RETURN jsonb_build_object('outcome', 'replay', 'result', existing.result);
  END IF;

  UPDATE public.paige_work_replay_claims
     SET state = 'completed', result = p_result, completed_at = now()
   WHERE organization = p_organization AND project = p_project
     AND application = p_application AND environment = p_environment
     AND actor_id = p_actor_id AND session_id = p_session_id
     AND command = p_command AND nonce = p_nonce;

  RETURN jsonb_build_object('outcome', 'completed', 'result', p_result);
END
$complete$;
REVOKE ALL ON FUNCTION public.paige_work_replay_complete(text,text,text,text,text,text,text,text,text,jsonb)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.paige_work_replay_complete(text,text,text,text,text,text,text,text,text,jsonb)
  TO service_role;

CREATE OR REPLACE FUNCTION public.paige_work_replay_release(
  p_organization text, p_project text, p_application text, p_environment text,
  p_actor_id text, p_session_id text, p_command text, p_nonce text,
  p_payload_hash text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $release$
DECLARE
  existing public.paige_work_replay_claims%ROWTYPE;
BEGIN
  -- Same entry validation as claim/complete: without it, a NULL hash makes
  -- every comparison UNKNOWN and release would delete receipts.
  IF p_payload_hash IS NULL OR p_payload_hash !~ '^[0-9a-f]{64}$'
     OR coalesce(char_length(p_organization), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_project), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_application), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_environment), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_nonce), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_command), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_actor_id), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_session_id), 0) NOT BETWEEN 1 AND 192 THEN
    RAISE EXCEPTION 'invalid replay claim input' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO existing
    FROM public.paige_work_replay_claims
   WHERE organization = p_organization AND project = p_project
     AND application = p_application AND environment = p_environment
     AND actor_id = p_actor_id AND session_id = p_session_id
     AND command = p_command AND nonce = p_nonce
   FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;

  IF existing.state = 'completed' THEN
    -- A matching completion is a receipt and is never released. A completed
    -- entry whose hash differs is corrupt (foreign/legacy): clear it so a
    -- retry can proceed fresh instead of failing closed forever.
    IF existing.payload_hash IS NOT DISTINCT FROM p_payload_hash THEN
      RETURN jsonb_build_object('outcome', 'replay', 'result', existing.result);
    END IF;
    DELETE FROM public.paige_work_replay_claims
     WHERE organization = p_organization AND project = p_project
       AND application = p_application AND environment = p_environment
       AND actor_id = p_actor_id AND session_id = p_session_id
       AND command = p_command AND nonce = p_nonce;
    RETURN jsonb_build_object('outcome', 'released_corrupt');
  END IF;

  -- Claimed rows release only for their own payload: a hash mismatch means
  -- the entry may have been reclaimed by a newer attempt; never delete it.
  IF existing.payload_hash IS DISTINCT FROM p_payload_hash THEN
    RETURN jsonb_build_object('outcome', 'conflict', 'payload_hash', existing.payload_hash);
  END IF;

  DELETE FROM public.paige_work_replay_claims
   WHERE organization = p_organization AND project = p_project
     AND application = p_application AND environment = p_environment
     AND actor_id = p_actor_id AND session_id = p_session_id
     AND command = p_command AND nonce = p_nonce AND state = 'claimed';

  RETURN jsonb_build_object('outcome', 'released');
END
$release$;
REVOKE ALL ON FUNCTION public.paige_work_replay_release(text,text,text,text,text,text,text,text,text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.paige_work_replay_release(text,text,text,text,text,text,text,text,text)
  TO service_role;

-- Read-only outcome lookup for the host's recoverOutcome port: resolves the
-- recorded 2xx result by the exact (key, payloadHash) WITHOUT claiming,
-- inserting, completing or releasing anything. This is the durable backstop
-- for an uncertain dispatch outcome (effect may have landed, response lost).
CREATE OR REPLACE FUNCTION public.paige_work_replay_read(
  p_organization text, p_project text, p_application text, p_environment text,
  p_actor_id text, p_session_id text, p_command text, p_nonce text,
  p_payload_hash text
)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $read$
DECLARE
  existing public.paige_work_replay_claims%ROWTYPE;
BEGIN
  IF p_payload_hash IS NULL OR p_payload_hash !~ '^[0-9a-f]{64}$'
     OR coalesce(char_length(p_organization), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_project), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_application), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_environment), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_nonce), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_command), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_actor_id), 0) NOT BETWEEN 1 AND 192
     OR coalesce(char_length(p_session_id), 0) NOT BETWEEN 1 AND 192 THEN
    RAISE EXCEPTION 'invalid replay claim input' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO existing
    FROM public.paige_work_replay_claims
   WHERE organization = p_organization AND project = p_project
     AND application = p_application AND environment = p_environment
     AND actor_id = p_actor_id AND session_id = p_session_id
     AND command = p_command AND nonce = p_nonce;

  IF NOT FOUND OR existing.state <> 'completed' OR
     existing.payload_hash IS DISTINCT FROM p_payload_hash THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;

  RETURN jsonb_build_object('outcome', 'replay', 'payload_hash', existing.payload_hash,
                            'result', existing.result);
END
$read$;
REVOKE ALL ON FUNCTION public.paige_work_replay_read(text,text,text,text,text,text,text,text,text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.paige_work_replay_read(text,text,text,text,text,text,text,text,text)
  TO service_role;

COMMIT;
