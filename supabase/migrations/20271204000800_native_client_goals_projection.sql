-- Restore the active Client Goals, onboarding and chat reads on a clean database.
-- Their own-goal and workspace-admin row policies continue to decide access.
BEGIN;

GRANT SELECT (
  id, user_id, goal_category, goal_description, target_amount,
  target_date, status, progress_notes, created_at
) ON public.client_goals TO authenticated;

GRANT UPDATE (status, progress_notes) ON public.client_goals TO authenticated;

COMMIT;
