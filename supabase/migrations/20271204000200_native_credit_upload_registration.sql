-- Existing credit report registration accepts file metadata from the browser.
-- The source trigger chooses the tenant and the schema sets analysis to pending.
BEGIN;
GRANT INSERT (user_id, uploaded_by, file_name, file_path, file_size, report_type)
  ON public.credit_report_uploads TO authenticated;
COMMIT;
