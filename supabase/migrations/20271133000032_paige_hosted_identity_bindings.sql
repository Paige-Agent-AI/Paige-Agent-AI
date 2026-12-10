-- ANT-183/176/178/186/168 — governed identity federation for hosted PAIGE Cloud.
--
-- BOUNDED SOURCE IMPLEMENTATION ONLY. Inert until a separately authorized
-- activation writes a binding through the governed path below. This
-- migration creates NO bindings, grants no client-role access, and changes
-- no RLS policy or existing object.
--
-- A binding is an explicit, independently attributable association between
-- a VERIFIED external identity (Cognito issuer + subject, proven by a short
-- lived signed token) and an EXISTING original user/tenant, under the FULL
-- Cloud scope (organization/project/application/environment). It is never
-- inferred from email equality. The original user/tenant must already be an
-- active member; the RPC re-proves that inside original records.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

CREATE TABLE public.paige_hosted_identity_bindings (
  issuer            text        NOT NULL,
  subject           uuid        NOT NULL,
  cloud_actor_id    text        NOT NULL,
  organization      text        NOT NULL,
  project           text        NOT NULL,
  application       text        NOT NULL,
  environment       text        NOT NULL,
  original_user_id  uuid        NOT NULL,
  tenant_id         uuid        NOT NULL,
  verified_at       timestamptz NOT NULL DEFAULT now(),
  -- Independently attributable evidence: the authorizing Cloud principal,
  -- original authority and reason for binding and, when applicable,
  -- revocation. Never a token or email.
  bound_by          text        NOT NULL,
  bound_reason      text        NOT NULL,
  original_authority text       NOT NULL,
  revoked_at        timestamptz,
  revoked_by        text,
  revoked_reason    text,
  CONSTRAINT paige_hosted_identity_bindings_pk
    PRIMARY KEY (issuer, subject, organization, project, application, environment),
  CONSTRAINT paige_hosted_identity_bindings_token_format
    CHECK (issuer ~ '^https://cognito-idp\.[a-z]{2}(-[a-z]+)+-[0-9]+\.amazonaws\.com/[A-Za-z0-9_-]+$'
           AND cloud_actor_id ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$'
           AND organization ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$'
           AND project ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$'
           AND application ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$'
           AND environment ~ '^[A-Za-z0-9][A-Za-z0-9_.:@-]{0,191}$')
);
COMMENT ON TABLE public.paige_hosted_identity_bindings IS
  'ANT-183 governed Cloud-to-original identity bindings; explicit verified records and full scope only, never email inference.';
-- Append-only attributable history: a rebind never erases prior authority.
CREATE TABLE public.paige_hosted_identity_binding_events (
  id                bigint generated always as identity primary key,
  issuer            text        NOT NULL,
  subject           uuid        NOT NULL,
  organization      text        NOT NULL,
  project           text        NOT NULL,
  application       text        NOT NULL,
  environment       text        NOT NULL,
  action            text        NOT NULL CHECK (action IN ('bound','unchanged','rebound','revoked')),
  authorizing_principal text    NOT NULL,
  original_authority text       NOT NULL,
  reason            text        NOT NULL,
  occurred_at       timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON public.paige_hosted_identity_binding_events FROM PUBLIC, anon, authenticated, service_role;
ALTER TABLE public.paige_hosted_identity_binding_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.paige_hosted_identity_binding_events FORCE ROW LEVEL SECURITY;
ALTER TABLE public.paige_hosted_identity_bindings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.paige_hosted_identity_bindings FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.paige_hosted_identity_bindings FROM PUBLIC, anon, authenticated, service_role;

-- Bind an existing original principal to a verified external principal for
-- ONE exact Cloud scope. Membership is re-proved from original records; no
-- new membership, role or privilege is created. Concurrent conflicts never
-- return a misleading success: an identical active binding returns
-- 'unchanged', a different active binding is refused, and only a revoked
-- tuple can be re-bound (with fresh attributable evidence).
CREATE OR REPLACE FUNCTION public.paige_hosted_identity_bind(
  p_issuer text, p_subject uuid, p_cloud_actor_id text,
  p_organization text, p_project text, p_application text, p_environment text,
  p_original_user_id uuid, p_tenant_id uuid,
  p_authorizing_principal text, p_original_authority text, p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $bind$
DECLARE
  existing public.paige_hosted_identity_bindings%ROWTYPE;
  inserted boolean := false;
BEGIN
  IF p_issuer IS NULL OR p_subject IS NULL OR p_cloud_actor_id IS NULL
     OR p_organization IS NULL OR p_project IS NULL OR p_application IS NULL OR p_environment IS NULL
     OR p_original_user_id IS NULL OR p_tenant_id IS NULL
     OR p_authorizing_principal IS NULL OR p_original_authority IS NULL OR p_reason IS NULL
     OR length(trim(p_reason)) < 8 OR length(p_reason) > 500 THEN
    RAISE EXCEPTION 'invalid hosted identity binding input' USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.tenant_members m
     WHERE m.user_id = p_original_user_id AND m.tenant_id = p_tenant_id
       AND m.status = 'active'
  ) THEN
    RAISE EXCEPTION 'original principal is not an active member of the target tenant' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.paige_hosted_identity_bindings
    (issuer, subject, cloud_actor_id, organization, project, application, environment,
     original_user_id, tenant_id, verified_at, bound_by, bound_reason, original_authority,
     revoked_at, revoked_by, revoked_reason)
  VALUES (p_issuer, p_subject, p_cloud_actor_id, p_organization, p_project, p_application, p_environment,
          p_original_user_id, p_tenant_id, now(), p_authorizing_principal, trim(p_reason),
          p_original_authority, NULL, NULL, NULL)
  ON CONFLICT DO NOTHING;
  inserted := FOUND;
  IF inserted THEN
    INSERT INTO public.paige_hosted_identity_binding_events
      (issuer, subject, organization, project, application, environment, action,
       authorizing_principal, original_authority, reason)
      VALUES (p_issuer, p_subject, p_organization, p_project, p_application, p_environment,
              'bound', p_authorizing_principal, p_original_authority, trim(p_reason));
    RETURN jsonb_build_object('outcome', 'bound', 'application', p_application);
  END IF;

  -- Lock the contending row and reconcile explicitly. No ON CONFLICT UPDATE
  -- whose WHERE fails can still report a successful binding.
  SELECT * INTO existing FROM public.paige_hosted_identity_bindings
   WHERE issuer = p_issuer AND subject = p_subject
     AND organization = p_organization AND project = p_project
     AND application = p_application AND environment = p_environment
   FOR UPDATE;
  IF NOT FOUND THEN
    -- A concurrent revocation/delete removed the row: retry the caller.
    RETURN jsonb_build_object('outcome', 'retry');
  END IF;

  IF existing.revoked_at IS NULL AND
     (existing.original_user_id <> p_original_user_id OR existing.tenant_id <> p_tenant_id OR
      existing.cloud_actor_id <> p_cloud_actor_id) THEN
    RAISE EXCEPTION 'an authoritative binding already exists for this verified principal and scope' USING ERRCODE = '23514';
  END IF;

  IF existing.revoked_at IS NULL THEN
    -- Identical active association: no state change, no new evidence, and an
    -- honest receipt so a rejected/unchanged conflict is never a false PASS.
    INSERT INTO public.paige_hosted_identity_binding_events
      (issuer, subject, organization, project, application, environment, action,
       authorizing_principal, original_authority, reason)
      VALUES (p_issuer, p_subject, p_organization, p_project, p_application, p_environment,
              'unchanged', p_authorizing_principal, existing.original_authority, trim(p_reason));
    RETURN jsonb_build_object('outcome', 'unchanged', 'application', p_application);
  END IF;

  UPDATE public.paige_hosted_identity_bindings
     SET cloud_actor_id = p_cloud_actor_id,
         original_user_id = p_original_user_id,
         tenant_id = p_tenant_id,
         verified_at = now(),
         bound_by = p_authorizing_principal,
         bound_reason = trim(p_reason),
         original_authority = p_original_authority,
         revoked_at = NULL,
         revoked_by = NULL,
         revoked_reason = NULL
   WHERE issuer = p_issuer AND subject = p_subject
     AND organization = p_organization AND project = p_project
     AND application = p_application AND environment = p_environment;
  INSERT INTO public.paige_hosted_identity_binding_events
    (issuer, subject, organization, project, application, environment, action,
     authorizing_principal, original_authority, reason)
    VALUES (p_issuer, p_subject, p_organization, p_project, p_application, p_environment,
            'rebound', p_authorizing_principal, p_original_authority, trim(p_reason));
  RETURN jsonb_build_object('outcome', 'bound', 'application', p_application);
END
$bind$;
REVOKE ALL ON FUNCTION public.paige_hosted_identity_bind(text,uuid,text,text,text,text,text,uuid,uuid,text,text,text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.paige_hosted_identity_bind(text,uuid,text,text,text,text,text,uuid,uuid,text,text,text)
  TO service_role;

-- Resolve only the exact verified tuple and FULL scope. No existence leak
-- for other principals; no credential, token or email is read or returned.
-- Membership is re-proved at every resolution, so a lost entitlement ends
-- the binding before any consequential execution.
CREATE OR REPLACE FUNCTION public.paige_hosted_identity_resolve(
  p_issuer text, p_subject uuid, p_cloud_actor_id text,
  p_organization text, p_project text, p_application text, p_environment text
)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $resolve$
DECLARE
  bound public.paige_hosted_identity_bindings%ROWTYPE;
BEGIN
  IF p_issuer IS NULL OR p_subject IS NULL OR p_cloud_actor_id IS NULL
     OR p_organization IS NULL OR p_project IS NULL OR p_application IS NULL OR p_environment IS NULL THEN
    RAISE EXCEPTION 'invalid hosted identity resolution input' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO bound FROM public.paige_hosted_identity_bindings
   WHERE issuer = p_issuer AND subject = p_subject AND cloud_actor_id = p_cloud_actor_id
     AND organization = p_organization AND project = p_project
     AND application = p_application AND environment = p_environment
     AND revoked_at IS NULL;
  IF NOT FOUND OR NOT EXISTS (
    SELECT 1 FROM public.tenant_members m
     WHERE m.user_id = bound.original_user_id AND m.tenant_id = bound.tenant_id
       AND m.status = 'active'
  ) THEN
    RETURN jsonb_build_object('outcome', 'absent');
  END IF;
  RETURN jsonb_build_object('outcome', 'bound', 'userId', bound.original_user_id::text,
                            'tenantId', bound.tenant_id::text, 'application', bound.application,
                            'organization', bound.organization, 'project', bound.project,
                            'environment', bound.environment, 'originalAuthority', bound.original_authority);
END
$resolve$;
REVOKE ALL ON FUNCTION public.paige_hosted_identity_resolve(text,uuid,text,text,text,text,text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.paige_hosted_identity_resolve(text,uuid,text,text,text,text,text)
  TO service_role;

-- Immediate revocation with attributable evidence. Idempotent; never
-- deletes history. Revocation also ends current authority checks and
-- prevents new exchanges (resolve excludes revoked rows).
CREATE OR REPLACE FUNCTION public.paige_hosted_identity_revoke(
  p_issuer text, p_subject uuid, p_organization text, p_project text,
  p_application text, p_environment text,
  p_authorizing_principal text, p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $revoke$
DECLARE
  updated boolean := false;
BEGIN
  IF p_issuer IS NULL OR p_subject IS NULL OR p_organization IS NULL OR p_project IS NULL
     OR p_application IS NULL OR p_environment IS NULL
     OR p_authorizing_principal IS NULL OR p_reason IS NULL
     OR length(trim(p_reason)) < 8 OR length(p_reason) > 500 THEN
    RAISE EXCEPTION 'invalid hosted identity revocation input' USING ERRCODE = '22023';
  END IF;
  UPDATE public.paige_hosted_identity_bindings
     SET revoked_at = now(), revoked_by = p_authorizing_principal, revoked_reason = trim(p_reason)
   WHERE issuer = p_issuer AND subject = p_subject
     AND organization = p_organization AND project = p_project
     AND application = p_application AND environment = p_environment
     AND revoked_at IS NULL;
  updated := FOUND;
  IF updated THEN
    INSERT INTO public.paige_hosted_identity_binding_events
      (issuer, subject, organization, project, application, environment, action,
       authorizing_principal, original_authority, reason)
      SELECT issuer, subject, organization, project, application, environment, 'revoked',
             p_authorizing_principal, original_authority, trim(p_reason)
        FROM public.paige_hosted_identity_bindings
       WHERE issuer = p_issuer AND subject = p_subject
         AND organization = p_organization AND project = p_project
         AND application = p_application AND environment = p_environment;
  END IF;
  RETURN jsonb_build_object('outcome', CASE WHEN updated THEN 'revoked' ELSE 'unchanged' END);
END
$revoke$;
REVOKE ALL ON FUNCTION public.paige_hosted_identity_revoke(text,uuid,text,text,text,text,text,text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.paige_hosted_identity_revoke(text,uuid,text,text,text,text,text,text)
  TO service_role;

COMMIT;
