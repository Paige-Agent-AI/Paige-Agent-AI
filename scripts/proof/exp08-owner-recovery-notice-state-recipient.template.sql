-- Inserted at the ORIGINAL native39 former-holder personal-read point.
-- Same synthetic recipient and original event. Stored-row checks use the fixture owner.
-- Every personal API call below still runs as the authenticated recipient.
INSERT INTO exp08_notice_read_state_probe VALUES('read',public.set_my_owner_recovery_notice_read((SELECT v FROM exp08_recovery_probe_ids WHERE k='e8b00000-0000-4000-8000-000000000004'),true));
SELECT is((SELECT array_agg(k ORDER BY k) FROM exp08_notice_read_state_probe p,jsonb_object_keys(p.value) k WHERE p.kind='read'),ARRAY['is_read','notification_id','read_at']::text[],'actual eligible recipient receives exactly the three native read-state fields');
SELECT ok((SELECT value->>'notification_id'=(SELECT v::text FROM exp08_recovery_probe_ids WHERE k='e8b00000-0000-4000-8000-000000000004') AND value->'is_read'='true'::jsonb AND value->'read_at'<>'null'::jsonb FROM exp08_notice_read_state_probe WHERE kind='read'),'native read receipt confirms requested original notice, true state and timestamp');
RESET ROLE;
SELECT is((SELECT to_jsonb(read_at) FROM public.notifications WHERE id=(SELECT v FROM exp08_recovery_probe_ids WHERE k='e8b00000-0000-4000-8000-000000000004')),(SELECT value->'read_at' FROM exp08_notice_read_state_probe WHERE kind='read'),'receipt timestamp equals actual stored native notification state');
INSERT INTO exp08_notice_read_state_probe SELECT 'tuple',to_jsonb(ctid::text) FROM public.notifications WHERE id=(SELECT v FROM exp08_recovery_probe_ids WHERE k='e8b00000-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is(public.set_my_owner_recovery_notice_read((SELECT v FROM exp08_recovery_probe_ids WHERE k='e8b00000-0000-4000-8000-000000000004'),true),(SELECT value FROM exp08_notice_read_state_probe WHERE kind='read'),'same original read-state call returns the same native result and timestamp');
RESET ROLE;
SELECT is((SELECT to_jsonb(ctid::text) FROM public.notifications WHERE id=(SELECT v FROM exp08_recovery_probe_ids WHERE k='e8b00000-0000-4000-8000-000000000004')),(SELECT value FROM exp08_notice_read_state_probe WHERE kind='tuple'),'repeated same state creates no second native tuple write');
SET LOCAL ROLE authenticated;
SELECT is(public.get_my_owner_recovery_notice((SELECT v FROM exp08_recovery_probe_ids WHERE k='e8b00000-0000-4000-8000-000000000004'))->'is_read','true'::jsonb,'original GET reconciles committed read state');
SELECT throws_ok($$SELECT public.set_my_owner_recovery_notice_read((SELECT v FROM exp08_recovery_probe_ids WHERE k='e8b00000-0000-4000-8000-000000000002'),true)$$,'42501','OWNER_RECOVERY_NOTICE_UNAVAILABLE','actual recipient cannot mark another original recipient notice');
RESET ROLE;
SELECT is((SELECT to_jsonb(ctid::text) FROM public.notifications WHERE id=(SELECT v FROM exp08_recovery_probe_ids WHERE k='e8b00000-0000-4000-8000-000000000004')),(SELECT value FROM exp08_notice_read_state_probe WHERE kind='tuple'),'foreign refusal changes no tuple in the original own notice');
SET LOCAL ROLE authenticated;
INSERT INTO exp08_notice_read_state_probe VALUES('unread',public.set_my_owner_recovery_notice_read((SELECT v FROM exp08_recovery_probe_ids WHERE k='e8b00000-0000-4000-8000-000000000004'),false));
SELECT ok((SELECT value->'is_read'='false'::jsonb AND value->'read_at'='null'::jsonb FROM exp08_notice_read_state_probe WHERE kind='unread'),'actual unread receipt clears the stored timestamp');
SELECT is(public.get_my_owner_recovery_notice((SELECT v FROM exp08_recovery_probe_ids WHERE k='e8b00000-0000-4000-8000-000000000004'))->'is_read','false'::jsonb,'same original GET reopens the native unread state');
RESET ROLE;
SELECT ok(NOT EXISTS(SELECT 1 FROM public.tenant_members WHERE user_id='e8b00000-0000-4000-8000-000000000004') AND NOT EXISTS(SELECT 1 FROM public.profiles WHERE user_id='e8b00000-0000-4000-8000-000000000004' AND active_tenant_id IS NOT NULL),'read/unread native effects give the former holder no seat or active workspace');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.set_my_owner_recovery_notice_read(NULL,true)$$,'22023','OWNER_RECOVERY_NOTICE_STATE_INVALID','actual recipient null input refuses through the native door');
