-- Restore the original readiness projection under its existing contact and
-- tenant row policies. Joined source columns stay out of browser table grants.
BEGIN;

DO $role$
DECLARE reader pg_roles;
BEGIN
  SELECT * INTO reader FROM pg_roles WHERE rolname = 'paige_readiness_projector';
  IF NOT FOUND THEN
    CREATE ROLE paige_readiness_projector NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
  ELSIF reader.rolcanlogin OR reader.rolsuper OR reader.rolcreatedb OR reader.rolcreaterole
      OR reader.rolreplication OR reader.rolbypassrls OR NOT reader.rolinherit
      OR EXISTS (SELECT 1 FROM pg_shdepend WHERE refclassid = 'pg_authid'::regclass AND refobjid = reader.oid)
      OR EXISTS (SELECT 1 FROM pg_auth_members
        WHERE (roleid = reader.oid AND (set_option OR inherit_option OR (admin_option AND member <> current_user::regrole)))
           OR (member = reader.oid AND (roleid <> 'authenticated'::regrole OR admin_option OR set_option OR NOT inherit_option))) THEN
    RAISE EXCEPTION 'READINESS_PROJECTOR_ROLE_UNSAFE';
  END IF;
END $role$;

GRANT authenticated TO paige_readiness_projector WITH ADMIN FALSE, INHERIT TRUE, SET FALSE;
CREATE SCHEMA paige_readiness_private;
REVOKE ALL ON SCHEMA paige_readiness_private FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE, CREATE ON SCHEMA paige_readiness_private TO paige_readiness_projector;

-- Keep the underlying invoker joins and scoped scorer from the original view.
GRANT SELECT (first_name, last_name, entity_name, lifecycle_stage, funding_goal, tags, last_contacted_at)
  ON public.clients TO paige_readiness_projector;
GRANT SELECT (contact_id, period_start, period_end, total_deposits_cents,
              total_withdrawals_cents, avg_daily_balance_cents, runway_days,
              funding_readiness_score, generated_at)
  ON public.paige_cash_flow_snapshots TO paige_readiness_projector;
GRANT SELECT (contact_id, bureau, score, pulled_at)
  ON public.paige_owner_credit_snapshots TO paige_readiness_projector;
GRANT SELECT (contact_id, status, signed_at)
  ON public.paige_signature_envelopes TO paige_readiness_projector;
GRANT SELECT (contact_id, status, last_synced_at)
  ON public.paige_bank_connections TO paige_readiness_projector;
GRANT SELECT (contact_id, scores, last_pulled_at)
  ON public.paige_business_credit_profiles TO paige_readiness_projector;
GRANT SELECT (user_id, overall_score, last_calculated_at)
  ON public.funding_readiness_scores TO paige_readiness_projector;
GRANT SELECT (client_id, kind, value, is_primary, position)
  ON public.client_contact_methods TO paige_readiness_projector;

-- The four original helper queries are kept inline so the dedicated, RLS-bound
-- owner remains authoritative for all joins and PostgreSQL can optimize the
-- whole result used by the ordered Funding Lens list.
-- security-invoker-exempt: private projection with a NOLOGIN NOBYPASSRLS owner; browser roles have no schema usage.
CREATE VIEW paige_readiness_private.original_row
WITH (security_invoker = false) AS
 SELECT c.id AS contact_id,
    c.linked_user_id,
    c.assigned_coach_user_id,
    c.first_name,
    c.last_name,
    (SELECT m.value FROM public.client_contact_methods m
      WHERE m.client_id = c.id AND m.kind = 'email' AND m.is_primary
      ORDER BY m.position LIMIT 1) AS email,
    c.entity_name,
    c.lifecycle_stage,
    c.funding_goal,
    c.tags,
    c.last_contacted_at,
    oc.bureau AS owner_bureau,
    oc.score AS owner_fico,
    oc.pulled_at AS owner_pulled_at,
    bc.scores AS business_scores,
    bc.last_pulled_at AS business_pulled_at,
    cf.avg_daily_balance_cents,
    cf.runway_days,
    cf.funding_readiness_score AS cash_flow_readiness,
    cf.period_end AS cash_flow_period_end,
    COALESCE(b.bank_connections, (0)::bigint) AS bank_connections,
    COALESCE(b.bank_connections_active, (0)::bigint) AS bank_connections_active,
    b.last_bank_sync_at,
    COALESCE(s.envelopes_total, (0)::bigint) AS envelopes_total,
    COALESCE(s.envelopes_completed, (0)::bigint) AS envelopes_completed,
    COALESCE(s.envelopes_pending, (0)::bigint) AS envelopes_pending,
    s.last_signed_at,
    frs.overall_score AS stored_overall_score,
    frs.last_calculated_at AS stored_score_at,
    public.compute_contact_readiness(c.id) AS readiness_score
   FROM ((((((public.clients c
     LEFT JOIN (
    SELECT DISTINCT ON (contact_id)
      contact_id,
      bureau,
      score,
      pulled_at
    FROM public.paige_owner_credit_snapshots
    ORDER BY contact_id, pulled_at DESC NULLS LAST
   ) oc ON ((oc.contact_id = c.id)))
     LEFT JOIN public.paige_business_credit_profiles bc ON ((bc.contact_id = c.id)))
     LEFT JOIN (
    SELECT DISTINCT ON (contact_id)
      contact_id,
      period_start,
      period_end,
      total_deposits_cents,
      total_withdrawals_cents,
      avg_daily_balance_cents,
      runway_days,
      funding_readiness_score,
      generated_at
    FROM public.paige_cash_flow_snapshots
    ORDER BY contact_id, generated_at DESC NULLS LAST
   ) cf ON ((cf.contact_id = c.id)))
     LEFT JOIN (
    SELECT
      contact_id,
      COUNT(*)                                          AS bank_connections,
      COUNT(*) FILTER (WHERE status = 'active')         AS bank_connections_active,
      MAX(last_synced_at)                               AS last_bank_sync_at
    FROM public.paige_bank_connections
    GROUP BY contact_id
   ) b ON ((b.contact_id = c.id)))
     LEFT JOIN (
    SELECT
      contact_id,
      COUNT(*) FILTER (WHERE status IN ('sent','delivered'))               AS envelopes_pending,
      COUNT(*) FILTER (WHERE status = 'completed')                         AS envelopes_completed,
      COUNT(*)                                                             AS envelopes_total,
      MAX(signed_at)                                                       AS last_signed_at
    FROM public.paige_signature_envelopes
    WHERE contact_id IS NOT NULL
    GROUP BY contact_id
   ) s ON ((s.contact_id = c.id)))
     LEFT JOIN public.funding_readiness_scores frs ON ((frs.user_id = c.linked_user_id)));


-- Grant while the migration role still owns the private view. A hosted
-- non-superuser cannot grant this after transferring ownership and revoking SET.
-- Direct access still requires private-schema USAGE, which callers do not receive.
GRANT SELECT ON paige_readiness_private.original_row TO authenticated, service_role;
CREATE OR REPLACE VIEW public.contact_readiness_rollup
WITH (security_invoker = true) AS
SELECT * FROM paige_readiness_private.original_row;

DO $owner$
DECLARE temporary_set boolean := NOT pg_has_role(current_user, 'paige_readiness_projector', 'SET');
BEGIN
  IF temporary_set THEN
    EXECUTE format('GRANT paige_readiness_projector TO %I WITH INHERIT FALSE, SET TRUE', current_user);
  END IF;
  ALTER VIEW paige_readiness_private.original_row OWNER TO paige_readiness_projector;
  IF temporary_set THEN
    EXECUTE format('REVOKE SET OPTION FOR paige_readiness_projector FROM %I', current_user);
    IF pg_has_role(current_user, 'paige_readiness_projector', 'SET') THEN
      RAISE EXCEPTION 'READINESS_PROJECTOR_TEMPORARY_SET_RETAINED';
    END IF;
  END IF;
END $owner$;
REVOKE CREATE ON SCHEMA paige_readiness_private FROM paige_readiness_projector;

DO $access$
BEGIN
  IF NOT has_table_privilege('authenticated', 'paige_readiness_private.original_row', 'SELECT')
     OR NOT has_table_privilege('service_role', 'paige_readiness_private.original_row', 'SELECT')
     OR has_schema_privilege('authenticated', 'paige_readiness_private', 'USAGE')
     OR has_schema_privilege('service_role', 'paige_readiness_private', 'USAGE') THEN
    RAISE EXCEPTION 'READINESS_PROJECTION_ACCESS_MISMATCH';
  END IF;
END $access$;

COMMIT;
