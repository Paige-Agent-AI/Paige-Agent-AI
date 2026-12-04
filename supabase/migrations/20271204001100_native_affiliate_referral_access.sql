-- Restore the columns used by the existing affiliate views and operator UI.
-- The original self and platform-owner row policies remain authoritative.
BEGIN;

GRANT SELECT (user_id, full_name) ON public.profiles TO authenticated;
GRANT SELECT (id, user_id, referral_code, commission_tier_id, active)
  ON public.affiliate_profiles TO authenticated;
GRANT SELECT (code) ON public.referral_codes TO authenticated;
GRANT SELECT (referral_code, affiliate_id, clicked_at)
  ON public.referral_clicks TO authenticated;
GRANT SELECT (id, affiliate_id, amount_cents, commission_cents, status, converted_at)
  ON public.referral_conversions TO authenticated;
GRANT SELECT (id, affiliate_id, amount_cents, status, paid_at, period_end)
  ON public.commission_payments TO authenticated;
GRANT SELECT (id, tier_key, display_name, commission_rate, is_recurring, duration_months)
  ON public.affiliate_commission_tiers TO authenticated;

GRANT UPDATE (commission_rate, is_recurring, duration_months)
  ON public.affiliate_commission_tiers TO authenticated;
GRANT INSERT (affiliate_id, amount_cents, status, paid_at, period_start, period_end, notes),
      UPDATE (amount_cents)
  ON public.commission_payments TO authenticated;

-- Count referred people inside the existing row policy without making their
-- user IDs readable in the affiliate REST or realtime surfaces.
DO $role$
DECLARE reader pg_roles;
BEGIN
  SELECT * INTO reader FROM pg_roles WHERE rolname = 'paige_affiliate_count';
  IF NOT FOUND THEN
    CREATE ROLE paige_affiliate_count NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
  ELSIF reader.rolcanlogin OR reader.rolsuper OR reader.rolcreatedb OR reader.rolcreaterole
      OR reader.rolreplication OR reader.rolbypassrls OR NOT reader.rolinherit
      OR EXISTS (SELECT 1 FROM pg_shdepend WHERE refclassid = 'pg_authid'::regclass AND refobjid = reader.oid)
      OR EXISTS (SELECT 1 FROM pg_auth_members
        WHERE (roleid = reader.oid AND (set_option OR inherit_option OR (admin_option AND member <> current_user::regrole)))
           OR (member = reader.oid AND (roleid <> 'authenticated'::regrole OR admin_option OR set_option OR NOT inherit_option))) THEN
    RAISE EXCEPTION 'AFFILIATE_COUNT_ROLE_UNSAFE';
  END IF;
END $role$;

GRANT authenticated TO paige_affiliate_count WITH ADMIN FALSE, INHERIT TRUE, SET FALSE;
CREATE SCHEMA paige_affiliate_read;
REVOKE ALL ON SCHEMA paige_affiliate_read FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE, CREATE ON SCHEMA paige_affiliate_read TO paige_affiliate_count;
GRANT SELECT (referred_user_id) ON public.referral_conversions TO paige_affiliate_count;

CREATE FUNCTION paige_affiliate_read.signup_count(p_affiliate_id uuid, p_day date)
RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = ''
SET row_security = on
RETURN (
  SELECT count(DISTINCT r.referred_user_id)
  FROM public.referral_conversions r
  WHERE auth.uid() IS NOT NULL
    AND (
      (p_day IS NULL AND r.affiliate_id = p_affiliate_id)
      OR (p_affiliate_id IS NULL AND date_trunc('day', r.converted_at)::date = p_day)
    )
);

REVOKE ALL ON FUNCTION paige_affiliate_read.signup_count(uuid, date) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION paige_affiliate_read.signup_count(uuid, date) TO authenticated;

DO $owner$
DECLARE temporary_set boolean := NOT pg_has_role(current_user, 'paige_affiliate_count', 'SET');
BEGIN
  IF temporary_set THEN
    EXECUTE format('GRANT paige_affiliate_count TO %I WITH INHERIT FALSE, SET TRUE', current_user);
  END IF;
  ALTER FUNCTION paige_affiliate_read.signup_count(uuid, date) OWNER TO paige_affiliate_count;
  IF temporary_set THEN
    EXECUTE format('REVOKE SET OPTION FOR paige_affiliate_count FROM %I', current_user);
    IF pg_has_role(current_user, 'paige_affiliate_count', 'SET') THEN
      RAISE EXCEPTION 'AFFILIATE_COUNT_TEMPORARY_SET_RETAINED';
    END IF;
  END IF;
END $owner$;
REVOKE CREATE ON SCHEMA paige_affiliate_read FROM paige_affiliate_count;

-- Keep both view identities, column contracts and caller-scoped RLS.
CREATE OR REPLACE VIEW public.v_affiliate_stats
WITH (security_invoker = on) AS
SELECT
  ap.id AS affiliate_id,
  ap.user_id,
  p.full_name,
  NULL::text AS email,  -- intentionally null; do not expose auth.users emails via view
  ap.referral_code,
  t.tier_key,
  t.display_name AS tier_name,
  t.commission_rate,
  ap.active,
  COALESCE(clicks.n, 0::bigint) AS clicks,
  paige_affiliate_read.signup_count(ap.id, NULL) AS signups,
  COALESCE(paid.n, 0::bigint) AS paid_conversions,
  COALESCE(paid.commission_owed_cents, 0::bigint) AS commission_owed_cents,
  COALESCE(payments.paid_ytd_cents, 0::bigint) AS commission_paid_ytd_cents
FROM public.affiliate_profiles ap
LEFT JOIN public.profiles p ON p.user_id = ap.user_id
LEFT JOIN public.affiliate_commission_tiers t ON t.id = ap.commission_tier_id
LEFT JOIN LATERAL (
  SELECT count(*) AS n
  FROM public.referral_clicks rc
  WHERE rc.affiliate_id = ap.id
) clicks ON true
LEFT JOIN LATERAL (
  SELECT
    count(*) AS n,
    COALESCE(sum(rv.commission_cents) FILTER (WHERE rv.status = 'attributed'::text), 0::bigint) AS commission_owed_cents
  FROM public.referral_conversions rv
  WHERE rv.affiliate_id = ap.id
) paid ON true
LEFT JOIN LATERAL (
  SELECT COALESCE(sum(cp.amount_cents), 0::bigint) AS paid_ytd_cents
  FROM public.commission_payments cp
  WHERE cp.affiliate_id = ap.id
    AND cp.status = 'paid'::text
    AND cp.period_end >= date_trunc('year'::text, now())
) payments ON true;

create or replace view public.v_referral_funnel_daily
with (security_invoker = true) as
with days as (
  select generate_series(
    date_trunc('day', now() - interval '90 days'),
    date_trunc('day', now()),
    interval '1 day'
  )::date as day
)
select
  d.day,
  coalesce((select count(*) from public.referral_clicks
            where date_trunc('day', clicked_at)::date = d.day), 0) as clicks,
  paige_affiliate_read.signup_count(NULL, d.day) as signups,
  coalesce((select count(*) from public.referral_conversions
            where date_trunc('day', converted_at)::date = d.day
              and status = 'attributed'), 0) as paid
from days d
order by d.day;

GRANT SELECT ON public.v_affiliate_stats, public.v_referral_funnel_daily TO authenticated;

COMMIT;
