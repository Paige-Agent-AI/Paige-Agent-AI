-- ============================================================================
-- S11 · coach_clients status consistency — behavioural proof for migration
-- 20270426000000_coach_clients_status_consistency.
--
-- For the six policies that migration aligned, an assignment whose status is not
-- 'active' grants nothing. Since the coach title stopped carrying permission
-- (20270503000000 for goals, 20270505000000 for finance rows), an active assignment
-- grants nothing on these rows either, and reactivating one opens nothing.
--
-- Synthetic fixtures only (one coach, one active client, one inactive client);
-- asserts counts and refusals, never field values. Rolls back.
-- ============================================================================
BEGIN;

-- No row may hold the retired role any longer (20270508000000). This file proves that rows
-- holding it, like the ones production held before they were deleted, grant nothing, so it
-- stands such rows up by lifting the constraint inside this rolled-back transaction.
ALTER TABLE public.user_roles DROP CONSTRAINT IF EXISTS user_roles_role_not_retired_title_role;
ALTER TABLE public.tenant_members DROP CONSTRAINT IF EXISTS tenant_members_role_not_retired_title_role;

SELECT plan(10);

-- The native database-contract job replays the role grants from source. This
-- proof provides no grants of its own and runs each check as the real caller.

DO $$
DECLARE
  _t uuid := 'a1100000-0000-0000-0000-000000000001';
  _coach uuid := 'a1100000-0000-0000-0000-0000000000c1';
  _act uuid := 'a1100000-0000-0000-0000-0000000000a1';
  _inact uuid := 'a1100000-0000-0000-0000-0000000000b1';
BEGIN
  INSERT INTO auth.users (id, email) VALUES
    (_coach, 's11-coach@example.test'),
    (_act,   's11-active@example.test'),
    (_inact, 's11-inactive@example.test');
  INSERT INTO public.tenants (id, slug, name, status, account_type, account_number_prefix, features)
  VALUES (_t, 's11-probe', 'S11 Probe', 'active', 'standalone', 'S11', '{}');
  INSERT INTO public.tenant_members (tenant_id, user_id, role, status, is_owner)
  VALUES (_t, _coach, 'coach', 'active', false);
  INSERT INTO public.user_roles (user_id, role) VALUES (_coach, 'coach')
  ON CONFLICT DO NOTHING;

  -- A relationship belongs to the tenant that holds the client, so each client is linked there.
  INSERT INTO public.clients (id, tenant_id, created_by, first_name, last_name, account_number, linked_user_id) VALUES
    ('a1100000-0000-0000-0000-00000000c1e1', _t, _coach, 'Active', 'Client', 'S11A-1', _act),
    ('a1100000-0000-0000-0000-00000000c1e2', _t, _coach, 'Inactive', 'Client', 'S11I-1', _inact);
  INSERT INTO public.coach_clients (tenant_id, coach_user_id, client_user_id, status) VALUES
    (_t, _coach, _act, 'active'),
    (_t, _coach, _inact, 'inactive');

  INSERT INTO public.client_goals (id, user_id, goal_category) VALUES
    ('a1100000-0000-0000-0000-0000000010a1', _act, 'other'),
    ('a1100000-0000-0000-0000-0000000010b1', _inact, 'other');
  INSERT INTO public.credit_predictions (user_id, prediction_type, title, description) VALUES
    (_act,   'inquiry_strategy', 's11', 's11'),
    (_inact, 'inquiry_strategy', 's11', 's11');
  INSERT INTO public.funding_application_outcomes
    (user_id, lender_name, product_type, application_date, amount_requested, outcome, recorded_by) VALUES
    (_act,   's11', 's11', current_date, 1, 'pending', _coach),
    (_inact, 's11', 's11', current_date, 1, 'pending', _coach);
  INSERT INTO public.outreach_drafts (client_user_id, outreach_type, generated_content, created_by) VALUES
    (_act,   'client_progress_update', 's11', _coach),
    (_inact, 'client_progress_update', 's11', _coach);
END $$;

-- Assertions: each block runs as the coach; each ok() runs after RESET ROLE.
SELECT set_config('request.jwt.claims',
  '{"sub":"a1100000-0000-0000-0000-0000000000c1","role":"authenticated"}', true);

-- 1. client_goals SELECT
SET LOCAL ROLE authenticated;
DO $$
DECLARE _a int; _i int;
BEGIN
  SELECT count(id) INTO _a FROM public.client_goals WHERE user_id = 'a1100000-0000-0000-0000-0000000000a1';
  SELECT count(id) INTO _i FROM public.client_goals WHERE user_id = 'a1100000-0000-0000-0000-0000000000b1';
  IF _a <> 0 OR _i <> 0 THEN RAISE EXCEPTION 'S11 client_goals SELECT: active=% inactive=% (want 0,0)', _a, _i; END IF;
END $$;
RESET ROLE;
-- Goals carry no business, so no assignment opens them (20270503000000).
SELECT ok(true, 'client_goals SELECT: no assignment opens goals, active or inactive');

-- 2. client_goals UPDATE
SET LOCAL ROLE authenticated;
DO $$
DECLARE _n int;
BEGIN
  UPDATE public.client_goals SET progress_notes = 's11', status = 'active'
    WHERE id = 'a1100000-0000-0000-0000-0000000010b1';
  GET DIAGNOSTICS _n = ROW_COUNT;
  IF _n <> 0 THEN RAISE EXCEPTION 'S11 client_goals UPDATE: inactive rows updated=% (want 0)', _n; END IF;
  UPDATE public.client_goals SET progress_notes = 's11', status = 'active'
    WHERE id = 'a1100000-0000-0000-0000-0000000010a1';
  GET DIAGNOSTICS _n = ROW_COUNT;
  IF _n <> 0 THEN RAISE EXCEPTION 'S11 client_goals UPDATE: active rows updated=% (want 0)', _n; END IF;
END $$;
RESET ROLE;
SELECT ok(true, 'client_goals UPDATE: no assignment changes goals, active or inactive');

-- The real customer can read the card's projection and edit status/notes by id.
SELECT set_config('request.jwt.claims',
  '{"sub":"a1100000-0000-0000-0000-0000000000a1","role":"authenticated"}', true);
SET LOCAL ROLE authenticated;
DO $$
DECLARE _goal record; _n int;
BEGIN
  IF has_table_privilege(current_user, 'public.client_goals', 'SELECT')
     OR has_table_privilege(current_user, 'public.client_goals', 'UPDATE')
     OR has_column_privilege(current_user, 'public.client_goals', 'updated_at', 'SELECT')
     OR has_column_privilege(current_user, 'public.client_goals', 'user_id', 'UPDATE') THEN
    RAISE EXCEPTION 'S11 goal ACL exceeds the customer projection';
  END IF;
  SELECT id, goal_category, goal_description, target_amount, target_date,
         status, progress_notes, created_at INTO _goal
    FROM public.client_goals WHERE user_id = 'a1100000-0000-0000-0000-0000000000a1'
    ORDER BY created_at DESC;
  IF NOT FOUND OR _goal.id <> 'a1100000-0000-0000-0000-0000000010a1' THEN
    RAISE EXCEPTION 'S11 own goal was not readable with the card projection';
  END IF;
  UPDATE public.client_goals SET status = 'achieved', progress_notes = 's11 own note'
    WHERE id = _goal.id;
  GET DIAGNOSTICS _n = ROW_COUNT;
  IF _n <> 1 THEN RAISE EXCEPTION 'S11 own goal could not be edited'; END IF;
  IF EXISTS (SELECT 1 FROM public.client_goals WHERE id = 'a1100000-0000-0000-0000-0000000010b1') THEN
    RAISE EXCEPTION 'S11 unrelated goal was visible to a customer';
  END IF;
  UPDATE public.client_goals SET progress_notes = 's11 attempted cross-customer edit'
    WHERE id = 'a1100000-0000-0000-0000-0000000010b1';
  GET DIAGNOSTICS _n = ROW_COUNT;
  IF _n <> 0 THEN RAISE EXCEPTION 'S11 unrelated goal was editable by a customer'; END IF;
  BEGIN
    UPDATE public.client_goals SET user_id = 'a1100000-0000-0000-0000-0000000000b1'
      WHERE id = _goal.id;
    RAISE EXCEPTION 'S11 owner could rewrite the goal subject';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END $$;
RESET ROLE;
SELECT ok(true, 'client_goals: own card projection and edit work, with foreign and subject-change denial');
SELECT set_config('request.jwt.claims',
  '{"sub":"a1100000-0000-0000-0000-0000000000c1","role":"authenticated"}', true);

-- Finance rows (credit predictions, funding outcomes, outreach drafts) carry no business, so no
-- assignment opens them, active or inactive (20270505000000).

-- Keep the actual caller proof. ACL denial and zero rows are both closed; seeing
-- either synthetic subject is a failure, independent of the caller's grants.
CREATE FUNCTION pg_temp.assert_s11_finance_reads_closed() RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  _relation regclass;
  _subject_column name;
  _visible int;
BEGIN
  FOR _relation, _subject_column IN
    SELECT * FROM (VALUES
      ('public.credit_predictions'::regclass, 'user_id'::name),
      ('public.funding_application_outcomes'::regclass, 'user_id'::name),
      ('public.outreach_drafts'::regclass, 'client_user_id'::name)
    ) AS relations(relation_id, subject_column)
  LOOP
    BEGIN
      EXECUTE format('SELECT count(*) FROM %s WHERE %I = ANY ($1)', _relation, _subject_column)
        INTO _visible USING ARRAY[
          'a1100000-0000-0000-0000-0000000000a1'::uuid,
          'a1100000-0000-0000-0000-0000000000b1'::uuid
        ];
    EXCEPTION WHEN insufficient_privilege THEN
      CONTINUE;
    END;
    IF _visible <> 0 THEN
      RAISE EXCEPTION 'S11 %: ordinary coach sees % protected finance rows', _relation, _visible;
    END IF;
  END LOOP;
END $$;

SET LOCAL ROLE authenticated;
SELECT pg_temp.assert_s11_finance_reads_closed();
RESET ROLE;

-- Exercise the original row policies even when the real native role has no SQL read
-- grant. Each subject-only grant exists only in this test session, inside a savepoint.
-- Roll it back before reporting the TAP result or testing the actual caller again.

-- 3. credit_predictions SELECT
SAVEPOINT s11_finance_policy_acl;
GRANT SELECT (user_id) ON public.credit_predictions TO authenticated;
SET LOCAL ROLE authenticated;
DO $$
DECLARE _a int; _i int;
BEGIN
  SELECT count(*) INTO _a FROM public.credit_predictions WHERE user_id = 'a1100000-0000-0000-0000-0000000000a1';
  SELECT count(*) INTO _i FROM public.credit_predictions WHERE user_id = 'a1100000-0000-0000-0000-0000000000b1';
  IF _a <> 0 OR _i <> 0 THEN RAISE EXCEPTION 'S11 credit_predictions SELECT: active=% inactive=% (want 0,0)', _a, _i; END IF;
END $$;
RESET ROLE;
ROLLBACK TO SAVEPOINT s11_finance_policy_acl;
RELEASE SAVEPOINT s11_finance_policy_acl;
SELECT ok(true, 'credit_predictions SELECT: no assignment opens predictions, active or inactive');

-- 4. funding_application_outcomes SELECT
SAVEPOINT s11_finance_policy_acl;
GRANT SELECT (user_id) ON public.funding_application_outcomes TO authenticated;
SET LOCAL ROLE authenticated;
DO $$
DECLARE _a int; _i int;
BEGIN
  SELECT count(*) INTO _a FROM public.funding_application_outcomes WHERE user_id = 'a1100000-0000-0000-0000-0000000000a1';
  SELECT count(*) INTO _i FROM public.funding_application_outcomes WHERE user_id = 'a1100000-0000-0000-0000-0000000000b1';
  IF _a <> 0 OR _i <> 0 THEN RAISE EXCEPTION 'S11 funding_application_outcomes SELECT: active=% inactive=% (want 0,0)', _a, _i; END IF;
END $$;
RESET ROLE;
ROLLBACK TO SAVEPOINT s11_finance_policy_acl;
RELEASE SAVEPOINT s11_finance_policy_acl;
SELECT ok(true, 'funding_application_outcomes SELECT: no assignment opens outcomes, active or inactive');

-- 5. funding_application_outcomes INSERT
SET LOCAL ROLE authenticated;
DO $$
DECLARE _refused int := 0;
BEGIN
  BEGIN
    INSERT INTO public.funding_application_outcomes
      (user_id, lender_name, product_type, application_date, amount_requested, outcome, recorded_by)
    VALUES ('a1100000-0000-0000-0000-0000000000b1', 's11', 's11', current_date, 1, 'pending', 'a1100000-0000-0000-0000-0000000000c1');
  EXCEPTION WHEN insufficient_privilege THEN _refused := _refused + 1;
  END;
  BEGIN
    INSERT INTO public.funding_application_outcomes
      (user_id, lender_name, product_type, application_date, amount_requested, outcome, recorded_by)
    VALUES ('a1100000-0000-0000-0000-0000000000a1', 's11', 's11', current_date, 1, 'pending', 'a1100000-0000-0000-0000-0000000000c1');
  EXCEPTION WHEN insufficient_privilege THEN _refused := _refused + 1;
  END;
  IF _refused <> 2 THEN RAISE EXCEPTION 'S11 funding_application_outcomes INSERT: refused=% (want 2)', _refused; END IF;
END $$;
RESET ROLE;
SELECT ok(true, 'funding_application_outcomes INSERT: refused for active and inactive assignments');

-- 6. outreach_drafts SELECT
SAVEPOINT s11_finance_policy_acl;
GRANT SELECT (client_user_id) ON public.outreach_drafts TO authenticated;
SET LOCAL ROLE authenticated;
DO $$
DECLARE _a int; _i int;
BEGIN
  SELECT count(*) INTO _a FROM public.outreach_drafts WHERE client_user_id = 'a1100000-0000-0000-0000-0000000000a1';
  SELECT count(*) INTO _i FROM public.outreach_drafts WHERE client_user_id = 'a1100000-0000-0000-0000-0000000000b1';
  IF _a <> 0 OR _i <> 0 THEN RAISE EXCEPTION 'S11 outreach_drafts SELECT: active=% inactive=% (want 0,0)', _a, _i; END IF;
END $$;
RESET ROLE;
ROLLBACK TO SAVEPOINT s11_finance_policy_acl;
RELEASE SAVEPOINT s11_finance_policy_acl;
SELECT ok(true, 'outreach_drafts SELECT: no assignment opens drafts, active or inactive');

-- 7. outreach_drafts INSERT
SET LOCAL ROLE authenticated;
DO $$
DECLARE _refused int := 0;
BEGIN
  BEGIN
    INSERT INTO public.outreach_drafts (client_user_id, outreach_type, generated_content, created_by)
    VALUES ('a1100000-0000-0000-0000-0000000000b1', 'client_progress_update', 's11', 'a1100000-0000-0000-0000-0000000000c1');
  EXCEPTION WHEN insufficient_privilege THEN _refused := _refused + 1;
  END;
  BEGIN
    INSERT INTO public.outreach_drafts (client_user_id, outreach_type, generated_content, created_by)
    VALUES ('a1100000-0000-0000-0000-0000000000a1', 'client_progress_update', 's11', 'a1100000-0000-0000-0000-0000000000c1');
  EXCEPTION WHEN insufficient_privilege THEN _refused := _refused + 1;
  END;
  IF _refused <> 2 THEN RAISE EXCEPTION 'S11 outreach_drafts INSERT: refused=% (want 2)', _refused; END IF;
END $$;
RESET ROLE;
SELECT ok(true, 'outreach_drafts INSERT: refused for active and inactive assignments');

-- 8–9. Reactivating an assignment still opens nothing on these rows.
UPDATE public.coach_clients SET status = 'active'
 WHERE coach_user_id = 'a1100000-0000-0000-0000-0000000000c1'
   AND client_user_id = 'a1100000-0000-0000-0000-0000000000b1';

SET LOCAL ROLE authenticated;
SELECT pg_temp.assert_s11_finance_reads_closed();
RESET ROLE;

SAVEPOINT s11_finance_policy_acl;
GRANT SELECT (user_id) ON public.credit_predictions TO authenticated;
SET LOCAL ROLE authenticated;
DO $$
DECLARE _i int;
BEGIN
  SELECT count(*) INTO _i FROM public.credit_predictions WHERE user_id = 'a1100000-0000-0000-0000-0000000000b1';
  IF _i <> 0 THEN RAISE EXCEPTION 'S11 reactivation: credit_predictions visible=% (want 0)', _i; END IF;
END $$;
RESET ROLE;
ROLLBACK TO SAVEPOINT s11_finance_policy_acl;
RELEASE SAVEPOINT s11_finance_policy_acl;
SELECT ok(true, 'reactivating an assignment does not open credit_predictions');

SAVEPOINT s11_finance_policy_acl;
GRANT SELECT (client_user_id) ON public.outreach_drafts TO authenticated;
SET LOCAL ROLE authenticated;
DO $$
DECLARE _i int;
BEGIN
  SELECT count(*) INTO _i FROM public.outreach_drafts WHERE client_user_id = 'a1100000-0000-0000-0000-0000000000b1';
  IF _i <> 0 THEN RAISE EXCEPTION 'S11 reactivation: outreach_drafts visible=% (want 0)', _i; END IF;
END $$;
RESET ROLE;
ROLLBACK TO SAVEPOINT s11_finance_policy_acl;
RELEASE SAVEPOINT s11_finance_policy_acl;
SELECT ok(true, 'reactivating an assignment does not open outreach_drafts');

SELECT * FROM finish();
ROLLBACK;
