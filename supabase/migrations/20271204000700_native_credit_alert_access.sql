-- Restore the browser read projection and the existing alert write fields.
-- Row policies still enforce the caller's relationship and finance entitlement.
GRANT SELECT (
  id, client_id, alert_type, alert_severity, alert_title, alert_description,
  bureau, previous_value, new_value, created_at, is_read, is_dismissed
) ON public.credit_alerts TO authenticated;
GRANT INSERT (client_id, alert_type, alert_severity, alert_title, alert_description)
  ON public.credit_alerts TO authenticated;
GRANT UPDATE (is_read) ON public.credit_alerts TO authenticated;
