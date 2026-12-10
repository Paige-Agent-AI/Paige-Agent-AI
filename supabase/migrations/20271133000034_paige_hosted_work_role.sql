-- ANT-176 Phase B least-privilege runtime authority for hosted Ask Work.
-- Additive only. Creates NO credentials, JWTs, secrets or production data.
-- Pair a narrowly scoped Supabase JWT whose Postgres `role` claim is
-- `paige_hosted_work`, NOT `service_role`, when production supports it.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

DO $$
BEGIN
  CREATE ROLE paige_hosted_work NOLOGIN;
EXCEPTION
  WHEN duplicate_object THEN NULL;
END
$$;

-- Supabase API routing; if an older target lacks this shared role, grant it
-- in the environment bootstrap rather than widening `service_role`.
DO $$
BEGIN
  GRANT paige_hosted_work TO authenticator;
EXCEPTION
  WHEN undefined_object THEN NULL;
  WHEN insufficient_privilege THEN
    RAISE WARNING 'grant paige_hosted_work to authenticator requires environment admin';
END
$$;

GRANT USAGE ON SCHEMA public TO paige_hosted_work;

GRANT EXECUTE ON FUNCTION public.paige_work_replay_claim(text,text,text,text,text,text,text,text,text,integer)
  TO paige_hosted_work;
GRANT EXECUTE ON FUNCTION public.paige_work_replay_complete(text,text,text,text,text,text,text,text,text,jsonb)
  TO paige_hosted_work;
GRANT EXECUTE ON FUNCTION public.paige_work_replay_release(text,text,text,text,text,text,text,text,text)
  TO paige_hosted_work;
GRANT EXECUTE ON FUNCTION public.paige_work_replay_read(text,text,text,text,text,text,text,text,text)
  TO paige_hosted_work;
GRANT EXECUTE ON FUNCTION public.paige_hosted_identity_resolve(text,uuid,text,text,text,text,text)
  TO paige_hosted_work;

-- No table privileges. No service_role grant. No other RPCs. The replay
-- RPCs are SECURITY DEFINER; identity resolution re-proves current original
-- membership itself. Any caller-side lease/dispatch operations use a
-- separate genuine end-user credential, never this runtime key.

COMMIT;
