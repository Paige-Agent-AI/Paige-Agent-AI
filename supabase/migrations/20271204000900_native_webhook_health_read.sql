-- The existing Platform Operator health runner counts recent failed inbound
-- webhooks. Its projection does not include destinations, payloads or responses.
BEGIN;

GRANT SELECT (id, direction, status, created_at)
  ON public.webhook_event_log TO service_role;

COMMIT;
