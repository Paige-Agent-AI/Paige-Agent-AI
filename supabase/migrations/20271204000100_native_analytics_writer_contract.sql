-- Preserve the original Analytics writers without provider-default privileges.
BEGIN;

GRANT INSERT (user_id, session_id, event_name, event_category, properties, page_path,
              referrer, utm_source, utm_medium, utm_campaign, referral_code, device_type)
  ON public.analytics_events TO authenticated, service_role;

-- The existing restrictive and permissive Analytics policies allow only the
-- platform owner to read these fields, as used by the operator dashboards.
GRANT SELECT (id, user_id, event_name, event_category, properties, page_path,
              utm_source, referral_code, created_at)
  ON public.analytics_events TO authenticated;

-- The referral writer resolves only the code, its owner and active state.
GRANT SELECT (code, affiliate_id, active) ON public.referral_codes TO service_role;
GRANT INSERT (referral_code, affiliate_id, ip_hash, user_agent, landing_path,
              utm_source, utm_medium, utm_campaign, country)
  ON public.referral_clicks TO service_role;
GRANT USAGE ON SEQUENCE public.referral_clicks_id_seq TO service_role;

COMMIT;
