-- Restore the original context path on the native ACL model.
-- The public self wrapper, selected relationship and existing row policies stay authoritative.
BEGIN;

DO $role$
DECLARE executor pg_catalog.pg_roles;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc p
    WHERE p.oid = pg_catalog.to_regprocedure('public.load_contact_context(uuid,text[])')
      AND pg_catalog.md5(p.prosrc) = '66685db32ea456a064dc0f373fe92410'
      AND NOT p.prosecdef
  ) THEN
    RAISE EXCEPTION 'Original Portal context contract changed; reconcile';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_class
    WHERE oid = 'public.clients'::regclass AND relrowsecurity
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_class
    WHERE oid = 'public.paige_context_loads'::regclass AND relrowsecurity
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_policy
    WHERE polrelid = 'public.paige_context_loads'::regclass
      AND polname = 'csp_loads_caller_insert' AND polcmd = 'a'
      AND 'authenticated'::regrole::oid = ANY(polroles)
  ) THEN
    RAISE EXCEPTION 'Original Portal context row policies are required';
  END IF;

  SELECT * INTO executor FROM pg_catalog.pg_roles WHERE rolname = 'paige_portal_context';
  IF NOT FOUND THEN
    CREATE ROLE paige_portal_context
      NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
  ELSIF executor.rolcanlogin OR executor.rolsuper OR executor.rolcreatedb
      OR executor.rolcreaterole OR executor.rolreplication OR executor.rolbypassrls OR NOT executor.rolinherit
      OR EXISTS (
        SELECT 1 FROM pg_catalog.pg_shdepend
        WHERE refclassid = 'pg_catalog.pg_authid'::regclass AND refobjid = executor.oid
      ) OR EXISTS (
        SELECT 1 FROM pg_catalog.pg_auth_members
        WHERE (roleid = executor.oid AND (
          set_option OR inherit_option OR (admin_option AND member <> current_user::regrole)
        )) OR (member = executor.oid AND (
          roleid <> 'authenticated'::regrole OR admin_option OR set_option OR NOT inherit_option
        ))
      ) THEN
    RAISE EXCEPTION 'Portal context execution role is not isolated';
  END IF;
END
$role$;

GRANT authenticated TO paige_portal_context WITH ADMIN FALSE, INHERIT TRUE, SET FALSE;

CREATE SCHEMA paige_portal_context_private;
REVOKE ALL ON SCHEMA paige_portal_context_private FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE, CREATE ON SCHEMA paige_portal_context_private TO paige_portal_context;

-- These are used only by the original consent gate and receipt append.
GRANT SELECT (paige_shared_context_consent) ON public.clients TO paige_portal_context;
GRANT INSERT (tenant_id, contact_id, caller_user_id, caller_role, scope, surfaces_used, row_count, consent_state)
  ON public.paige_context_loads TO paige_portal_context;

CREATE FUNCTION paige_portal_context_private.load(p_contact_id uuid, p_scopes text[])
RETURNS jsonb
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = ''
SET row_security = on
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_linked_user uuid;
  v_shared_context_consent boolean;
  v_bundle jsonb := '{}'::jsonb;
  v_surfaces text[] := '{}';
  v_row_count int := 0;
  v_load_id uuid;
  v_consent boolean;
  v_tenant uuid;
  r record;
  q text;
  data jsonb;
BEGIN
  SELECT c.tenant_id, c.linked_user_id, c.paige_shared_context_consent
    INTO v_tenant, v_linked_user, v_shared_context_consent
  FROM public.clients c
  WHERE c.id = p_contact_id AND v_actor IS NOT NULL;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'error', 'CONTACT_NOT_FOUND');
  END IF;
  v_consent := COALESCE(v_shared_context_consent, false);
  IF v_linked_user = v_actor THEN
    v_consent := true;
  END IF;
  IF NOT v_consent THEN
    INSERT INTO public.paige_context_loads(tenant_id, contact_id, caller_user_id, caller_role, scope, surfaces_used, row_count, consent_state)
    VALUES (v_tenant, p_contact_id, v_actor, 'coach', 'contact', '{}', 0, 'denied')
    RETURNING id INTO v_load_id;
    RETURN jsonb_build_object(
      'ok', false,
      'error', 'CONSENT_NOT_GRANTED',
      'message', 'This client hasn''t allowed this yet. They can turn it on in their portal account.',
      'load_id', v_load_id
    );
  END IF;
  FOR r IN
    SELECT surface, table_name, context_fk_column, context_field_whitelist, context_max_rows, context_priority
    FROM public.paige_data_source_registry
    WHERE paige_context_eligible = true
      AND context_scope = ANY(p_scopes)
      AND array_length(context_field_whitelist,1) > 0
      AND table_name IS NOT NULL
      AND context_fk_column IS NOT NULL
      -- The executor-only consent read never becomes an eligible dynamic read.
      AND NOT (table_name = 'clients' AND (
        'paige_shared_context_consent' = ANY(context_field_whitelist)
        OR context_fk_column = 'paige_shared_context_consent'
      ))
    ORDER BY context_priority ASC
  LOOP
    BEGIN
      q := format(
        'SELECT coalesce(jsonb_agg(row_to_json(t)), ''[]''::jsonb) FROM (SELECT %s FROM public.%I WHERE %I = $1 LIMIT %s) t',
        (SELECT string_agg(quote_ident(c), ',') FROM unnest(r.context_field_whitelist) c),
        r.table_name,
        r.context_fk_column,
        r.context_max_rows
      );
      EXECUTE q INTO data USING p_contact_id;
      IF data IS NOT NULL AND jsonb_array_length(data) > 0 THEN
        v_bundle := v_bundle || jsonb_build_object(r.surface, data);
        v_surfaces := array_append(v_surfaces, r.surface);
        v_row_count := v_row_count + jsonb_array_length(data);
      END IF;
    EXCEPTION WHEN OTHERS THEN
      CONTINUE;
    END;
  END LOOP;
  INSERT INTO public.paige_context_loads(tenant_id, contact_id, caller_user_id, caller_role, scope, surfaces_used, row_count, consent_state)
  VALUES (v_tenant, p_contact_id, v_actor, 'coach', 'contact', v_surfaces, v_row_count,
          CASE WHEN v_linked_user = v_actor THEN 'self' ELSE 'granted' END)
  RETURNING id INTO v_load_id;
  RETURN jsonb_build_object(
    'ok', true,
    'load_id', v_load_id,
    'contact_id', p_contact_id,
    'surfaces_used', v_surfaces,
    'row_count', v_row_count,
    'bundle', v_bundle
  );
END;
$function$;

REVOKE ALL ON FUNCTION paige_portal_context_private.load(uuid, text[])
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION paige_portal_context_private.load(uuid, text[]) TO authenticated, service_role;

DO $owner$
DECLARE temporary_set boolean := NOT pg_catalog.pg_has_role(current_user, 'paige_portal_context', 'SET');
BEGIN
  IF temporary_set THEN
    EXECUTE pg_catalog.format('GRANT paige_portal_context TO %I WITH INHERIT FALSE, SET TRUE', current_user);
  END IF;
  ALTER FUNCTION paige_portal_context_private.load(uuid, text[]) OWNER TO paige_portal_context;
  IF temporary_set THEN
    EXECUTE pg_catalog.format('REVOKE SET OPTION FOR paige_portal_context FROM %I', current_user);
    IF pg_catalog.pg_has_role(current_user, 'paige_portal_context', 'SET') THEN
      RAISE EXCEPTION 'Portal context migration retained executor assumption';
    END IF;
  END IF;
END
$owner$;

REVOKE CREATE ON SCHEMA paige_portal_context_private FROM paige_portal_context;

-- The SQL-standard body binds the implementation while the private schema remains
-- unavailable to callers. Keep the public name, signature, default, and invoker ABI.
CREATE OR REPLACE FUNCTION public.load_contact_context(
  p_contact_id uuid, p_scopes text[] DEFAULT ARRAY['contact'::text]
)
RETURNS jsonb
LANGUAGE sql VOLATILE SECURITY INVOKER
SET search_path = public
RETURN paige_portal_context_private.load(p_contact_id, p_scopes);

COMMIT;
