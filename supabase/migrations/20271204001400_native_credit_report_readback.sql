-- Keep original upload row policies authoritative. Browser readers get the
-- existing metadata and the specific fields rendered in the report workbench.
BEGIN;

DO $contract$
DECLARE reader pg_roles;
BEGIN
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.credit_report_uploads'::regclass)
     OR NOT EXISTS (SELECT FROM pg_policy
       WHERE polrelid = 'public.credit_report_uploads'::regclass AND polcmd = 'r'
         AND polname = 'Users can view own report uploads' AND 'authenticated'::regrole::oid = ANY(polroles))
     OR NOT EXISTS (SELECT FROM pg_policy
       WHERE polrelid = 'public.credit_report_uploads'::regclass AND polcmd = 'r'
         AND polname = 'Coaches can view client report uploads' AND 'authenticated'::regrole::oid = ANY(polroles))
  THEN
    RAISE EXCEPTION 'CREDIT_UPLOAD_ROW_POLICIES_MISSING';
  END IF;

  SELECT * INTO reader FROM pg_roles WHERE rolname = 'paige_credit_report_projector';
  IF NOT FOUND THEN
    CREATE ROLE paige_credit_report_projector NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS INHERIT;
  ELSIF reader.rolcanlogin OR reader.rolsuper OR reader.rolcreatedb OR reader.rolcreaterole
      OR reader.rolreplication OR reader.rolbypassrls OR NOT reader.rolinherit
      OR EXISTS (SELECT FROM pg_shdepend WHERE refclassid = 'pg_authid'::regclass AND refobjid = reader.oid)
      OR EXISTS (SELECT FROM pg_auth_members
        WHERE (roleid = reader.oid AND (set_option OR inherit_option OR (admin_option AND member <> current_user::regrole)))
           OR (member = reader.oid AND (roleid <> 'authenticated'::regrole OR admin_option OR set_option OR NOT inherit_option))) THEN
    RAISE EXCEPTION 'CREDIT_REPORT_PROJECTOR_ROLE_UNSAFE';
  END IF;
END $contract$;

GRANT authenticated TO paige_credit_report_projector WITH ADMIN FALSE, INHERIT TRUE, SET FALSE;
CREATE SCHEMA paige_credit_report_private;
REVOKE ALL ON SCHEMA paige_credit_report_private FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE, CREATE ON SCHEMA paige_credit_report_private TO paige_credit_report_projector;

GRANT SELECT (file_name, report_type, bureau_detected, analysis_status, estimated_score_impact, last_analyzed_at, created_at)
  ON public.credit_report_uploads TO authenticated;
GRANT SELECT (analysis_result) ON public.credit_report_uploads TO paige_credit_report_projector;

-- security-invoker-exempt: the private view owner is NOLOGIN, NOBYPASSRLS and not the table owner.
CREATE VIEW paige_credit_report_private.visible_report
WITH (security_invoker = false, security_barrier = true) AS
SELECT upload.id, upload.user_id, upload.file_name, upload.report_type, upload.bureau_detected,
       upload.analysis_status, upload.estimated_score_impact, upload.created_at,
       CASE WHEN upload.analysis_status = 'completed' AND jsonb_typeof(upload.analysis_result) = 'object'
         THEN jsonb_array_length(negative_items.rows) + jsonb_array_length(positive_accounts.rows)
       END AS account_count,
       CASE WHEN upload.analysis_status = 'completed' AND jsonb_typeof(upload.analysis_result) = 'object'
         THEN jsonb_build_object(
           'payment_history_summary', CASE WHEN jsonb_typeof(upload.analysis_result->'payment_history_summary') = 'object'
             THEN jsonb_build_object(
               'total_accounts', upload.analysis_result#>'{payment_history_summary,total_accounts}',
               'accounts_in_good_standing', upload.analysis_result#>'{payment_history_summary,accounts_in_good_standing}',
               'accounts_with_issues', upload.analysis_result#>'{payment_history_summary,accounts_with_issues}',
               'on_time_percentage', upload.analysis_result#>'{payment_history_summary,on_time_percentage}'
             ) END,
           'negative_items', negative_items.rows,
           'positive_accounts', positive_accounts.rows,
           'hard_inquiries', hard_inquiries.rows,
           'public_records', public_records.rows
         )
       END AS analysis_result
FROM public.credit_report_uploads AS upload
CROSS JOIN LATERAL (
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'category', COALESCE(entry->>'category', 'unknown'),
    'creditor_name', entry->'creditor_name',
    'account_number_masked', CASE WHEN length(masked_digits) >= 4 THEN '****' || right(masked_digits, 4) END,
    'amount', entry->'amount', 'date_reported', entry->'date_reported',
    'bureau', entry->'bureau', 'status', entry->'status',
    'estimated_score_impact', entry->'estimated_score_impact'
  ) ORDER BY position), '[]'::jsonb) AS rows
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(upload.analysis_result->'negative_items') = 'array'
    THEN upload.analysis_result->'negative_items' ELSE '[]'::jsonb END) WITH ORDINALITY AS items(entry, position)
  CROSS JOIN LATERAL (SELECT regexp_replace(entry->>'account_number_masked', '[^0-9]', '', 'g') AS masked_digits) AS mask
  WHERE jsonb_typeof(entry) = 'object'
) AS negative_items
CROSS JOIN LATERAL (
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'creditor', entry->'creditor', 'account_type', COALESCE(entry->>'account_type', 'unknown'),
    'balance', entry->'balance', 'credit_limit', entry->'credit_limit',
    'utilization', entry->'utilization', 'payment_status', entry->'payment_status',
    'account_age_months', entry->'account_age_months'
  ) ORDER BY position), '[]'::jsonb) AS rows
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(upload.analysis_result->'positive_accounts') = 'array'
    THEN upload.analysis_result->'positive_accounts' ELSE '[]'::jsonb END) WITH ORDINALITY AS items(entry, position)
  WHERE jsonb_typeof(entry) = 'object'
) AS positive_accounts
CROSS JOIN LATERAL (
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'creditor_name', entry->'creditor_name', 'date', entry->'date', 'bureau', entry->'bureau'
  ) ORDER BY position), '[]'::jsonb) AS rows
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(upload.analysis_result->'hard_inquiries') = 'array'
    THEN upload.analysis_result->'hard_inquiries' ELSE '[]'::jsonb END) WITH ORDINALITY AS items(entry, position)
  WHERE jsonb_typeof(entry) = 'object'
) AS hard_inquiries
CROSS JOIN LATERAL (
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'type', entry->'type', 'filed_date', entry->'filed_date', 'amount', entry->'amount', 'status', entry->'status'
  ) ORDER BY position), '[]'::jsonb) AS rows
  FROM jsonb_array_elements(CASE WHEN jsonb_typeof(upload.analysis_result->'public_records') = 'array'
    THEN upload.analysis_result->'public_records' ELSE '[]'::jsonb END) WITH ORDINALITY AS items(entry, position)
  WHERE jsonb_typeof(entry) = 'object'
) AS public_records
WHERE auth.uid() IS NOT NULL;

-- The public wrapper is invoker-security. Authenticated has SELECT on the
-- already-redacted private view but has no USAGE on its enclosing schema.
GRANT SELECT ON paige_credit_report_private.visible_report TO authenticated;
CREATE VIEW public.credit_report_upload_details WITH (security_invoker = true) AS
SELECT * FROM paige_credit_report_private.visible_report;
REVOKE ALL ON public.credit_report_upload_details FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.credit_report_upload_details TO authenticated;

DO $owner$
DECLARE temporary_set boolean := NOT pg_has_role(current_user, 'paige_credit_report_projector', 'SET');
BEGIN
  IF temporary_set THEN
    EXECUTE format('GRANT paige_credit_report_projector TO %I WITH INHERIT FALSE, SET TRUE', current_user);
  END IF;
  ALTER VIEW paige_credit_report_private.visible_report OWNER TO paige_credit_report_projector;
  IF temporary_set THEN
    EXECUTE format('REVOKE SET OPTION FOR paige_credit_report_projector FROM %I', current_user);
  END IF;

  IF (temporary_set AND pg_has_role(current_user, 'paige_credit_report_projector', 'SET'))
     OR has_schema_privilege('authenticated', 'paige_credit_report_private', 'USAGE')
     OR has_schema_privilege('anon', 'paige_credit_report_private', 'USAGE')
     OR has_table_privilege('anon', 'public.credit_report_upload_details', 'SELECT')
     OR has_column_privilege('authenticated', 'public.credit_report_uploads', 'analysis_result', 'SELECT')
     OR EXISTS (SELECT FROM pg_class WHERE oid = 'public.credit_report_uploads'::regclass
                 AND relowner = 'paige_credit_report_projector'::regrole)
  THEN
    RAISE EXCEPTION 'CREDIT_REPORT_PROJECTION_ACL_MISMATCH';
  END IF;
END $owner$;
REVOKE CREATE ON SCHEMA paige_credit_report_private FROM paige_credit_report_projector;

COMMIT;
