-- ANT-183/176/178/186/168 — governed identity federation for hosted PAIGE Cloud.
--
-- BOUNDED SOURCE IMPLEMENTATION ONLY. Inert until a separate, authorized
-- activation writes a binding through the verified admin path below. This
-- migration creates NO bindings, grants no client-role access, and changes
-- no RLS policy or existing object.
--
-- A binding is an explicit, independently attributable association between
-- a VERIFIED external identity (Cognito issuer + subject, proven by a short
-- lived signed token) and an EXISTING original user/tenant/application.
-- It is never inferred from email equality. The original user/tenant must
-- already exist and must be ordinarily entitled: the bind RPC re-proves
-- tenant membership inside the original records before storing anything.
-- Resolution is service_role-only and returns only the bound original
-- principal for the exact (issuer, subject, actor, application) tuple.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

CREATE TABLE public.paige_hosted_identity_bindings (
  issuer            text        NOT NULL,
  subject           uuid        NOT NULL,
  cloud_actor_id    text        NOT NULL,
  application       text        NOT NULL,
  original_user_id  uuid        NOT NULL,
  tenant_id         uuid        NOT NULL,
  verified_at       timestamptz NOT NULL DEFAULT now(),
  revoked_at        timestamptz,
  CONSTRAINT paige_hosted_identity_bindings_pk
    PRIMARY KEY (issuer, subject, application),
  CONSTRAINT paige_hosted_identity_bindings_token_format
    CHECK (issuer ~ '^https://cognito-idp\.[a-z]{2}(-[a-z]+)+-[0-9]+\.amazonaws\.com/[A-Za-z0-9_-]+$'
           AND cloud_actor_id ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$'
           AND application ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$')
);
COMMENT ON TABLE public.paige_hosted_identity_bindings IS
  'ANT-183 governed Cloud-to-original identity bindings; explicit verified records only, never email inference.';
ALTER TABLE public.paige_hosted_identity_bindings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.paige_hosted_identity_bindings FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.paige_hosted_identity_bindings FROM PUBLIC, anon, authenticated, service_role;

-- Bind an existing original principal to a verified external principal.
-- Membership is re-proved from original records; the caller supplies only
-- the verified issuer/subject and an explicit, attributable reason. The
-- original user id and tenant id are inputs from the governed admin path,
-- never invented here. A revoked binding can be re-established explicitly.
CREATE OR REPLACE FUNCTION public.paige_hosted_identity_bind(
  p_issuer text, p_subject uuid, p_cloud_actor_id text, p_application text,
  p_original_user_id uuid, p_tenant_id uuid, p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $bind$
DECLARE
  active public.paige_hosted_identity_bindings%ROWTYPE;
BEGIN
  IF p_issuer IS NULL OR p_subject IS NULL OR p_cloud_actor_id IS NULL
     OR p_application IS NULL OR p_original_user_id IS NULL OR p_tenant_id IS NULL
     OR p_reason IS NULL OR length(trim(p_reason)) < 8 OR length(p_reason) > 500 THEN
    RAISE EXCEPTION 'invalid hosted identity binding input' USING ERRCODE = '22023';
  END IF;

  -- Original entitlement: the target must already be an active member of
  -- the target tenant. No new membership, role or privilege is created.
  IF NOT EXISTS (
    SELECT 1 FROM public.tenant_members m
     WHERE m.user_id = p_original_user_id AND m.tenant_id = p_tenant_id
       AND m.status = 'active'
  ) THEN
    RAISE EXCEPTION 'original principal is not an active member of the target tenant' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO active FROM public.paige_hosted_identity_bindings
   WHERE issuer = p_issuer AND subject = p_subject AND application = p_application;

  IF FOUND AND active.revoked_at IS NULL AND
     (active.original_user_id <> p_original_user_id OR active.tenant_id <> p_tenant_id OR
      active.cloud_actor_id <> p_cloud_actor_id) THEN
    RAISE EXCEPTION 'an authoritative binding already exists for this verified principal' USING ERRCODE = '23514';
  END IF;

  INSERT INTO public.paige_hosted_identity_bindings
    (issuer, subject, cloud_actor_id, application, original_user_id, tenant_id, verified_at, revoked_at)
  VALUES (p_issuer, p_subject, p_cloud_actor_id, p_application,
          p_original_user_id, p_tenant_id, now(), NULL)
  ON CONFLICT (issuer, subject, application) DO UPDATE
    SET cloud_actor_id = EXCLUDED.cloud_actor_id,
        original_user_id = EXCLUDED.original_user_id,
        tenant_id = EXCLUDED.tenant_id,
        verified_at = now(),
        revoked_at = NULL
   WHERE public.paige_hosted_identity_bindings.revoked_at IS NOT NULL;

  RETURN jsonb_build_object('outcome', 'bound', 'application', p_application);
END
$bind$;
REVOKE ALL ON FUNCTION public.paige_hosted_identity_bind(text,uuid,text,text,uuid,uuid,text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.paige_hosted_identity_bind(text,uuid,text,text,uuid,uuid,text)
  TO service_role;

-- Resolve only the exact verified tuple. No existence leak for other
-- principals; no credential, token or email is read or returned.
CREATE OR REPLACE FUNCTION public.paige_hosted_identity_resolve(
  p_issuer text, p_subject uuid, p_cloud_actor_id text, p_application text
)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $resolve$
DECLARE
  bound public.paige_hosted_identity_bindings%ROWTYPE;
BEGIN
  IF p_issuer IS NULL OR p_subject IS NULL OR p_cloud_actor_id IS NULL OR p_application IS NULL THEN
    RAISE EXCEPTION 'invalid hosted identity resolution input' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO bound FROM public.paige_hosted_identity_bindings
   WHERE issuer = p_issuer AND subject = p_subject
     AND application = p_application AND cloud_actor_id = p_cloud_actor_id
     AND revoked_at IS NULL;
  IF NOT FOUND OR NOT EXISTS (
    SELECT 1 FROM public.tenant_members m
     WHERE m.user_id = bound.original_user_id AND m.tenant_id = bound.tenant_id
       AND m.status = 'active'
  ) THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;
  RETURN jsonb_build_object('outcome', 'bound', 'userId', bound.original_user_id::text,
                            'tenantId', bound.tenant_id::text, 'application', bound.application);
END
$resolve$;
REVOKE ALL ON FUNCTION public.paige_hosted_identity_resolve(text,uuid,text,text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.paige_hosted_identity_resolve(text,uuid,text,text)
  TO service_role;

-- Immediate revocation. Idempotent; never deletes attributable history.
CREATE OR REPLACE FUNCTION public.paige_hosted_identity_revoke(
  p_issuer text, p_subject uuid, p_application text, p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $revoke$
BEGIN
  IF p_issuer IS NULL OR p_subject IS NULL OR p_application IS NULL OR
     p_reason IS NULL OR length(trim(p_reason)) < 8 OR length(p_reason) > 500 THEN
    RAISE EXCEPTION 'invalid hosted identity revocation input' USING ERRCODE = '22023';
  END IF;
  UPDATE public.paige_hosted_identity_bindings
     SET revoked_at = now()
   WHERE issuer = p_issuer AND subject = p_subject AND application = p_application
     AND revoked_at IS NULL;
  RETURN jsonb_build_object('outcome', 'revoked');
END
$revoke$;
REVOKE ALL ON FUNCTION public.paige_hosted_identity_revoke(text,uuid,text,text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.paige_hosted_identity_revoke(text,uuid,text,text)
  TO service_role;

COMMIT;
