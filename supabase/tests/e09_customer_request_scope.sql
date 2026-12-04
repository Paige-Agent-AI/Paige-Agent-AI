-- Original replayed native functions and real roles. Synthetic, rolled back;
-- provider execution disabled, no production identities or effectful acceptance.
BEGIN;
SELECT plan(301);

INSERT INTO auth.users(id,aud,role,email,email_confirmed_at,raw_app_meta_data) VALUES
 ('e0970100-0000-4000-8000-000000000001','authenticated','authenticated','scope-owner@tests.invalid',now(),'{"comms_provider_execution":"disabled"}'),
 ('e0970100-0000-4000-8000-000000000002','authenticated','authenticated','scope-client@tests.invalid',now(),'{"comms_provider_execution":"disabled"}'),
 ('e0970100-0000-4000-8000-000000000003','authenticated','authenticated','scope-other@tests.invalid',now(),'{"comms_provider_execution":"disabled"}');
INSERT INTO public.tenants(id,slug,name,status,account_type,features) VALUES
 ('e0970200-0000-4000-8000-000000000001','test-tenant-scope-a','Northwind Studio','active','standalone','{"portal_config":{"welcome":"Welcome A"}}'),
 ('e0970200-0000-4000-8000-000000000002','test-tenant-scope-b','Harbor Lane Advisors','active','standalone','{"portal_config":{"welcome":"Welcome B"}}'),
 ('e0970200-0000-4000-8000-000000000003','test-tenant-scope-c','Other Business','active','standalone','{}');
INSERT INTO public.tenant_members(tenant_id,user_id,role,status,is_owner,joined_at)
 SELECT id,'e0970100-0000-4000-8000-000000000001','owner','active',true,now()
 FROM public.tenants WHERE slug LIKE 'test-tenant-scope-%';
INSERT INTO public.clients(id,tenant_id,linked_user_id,created_by,first_name,last_name,status) VALUES
 ('e0970300-0000-4000-8000-000000000001','e0970200-0000-4000-8000-000000000001','e0970100-0000-4000-8000-000000000002','e0970100-0000-4000-8000-000000000001','Jordan','Rivera','active'),
 ('e0970300-0000-4000-8000-000000000003','e0970200-0000-4000-8000-000000000003','e0970100-0000-4000-8000-000000000003','e0970100-0000-4000-8000-000000000001','Casey','Morgan','active');

-- Current native multi-business shape, with real per-business uniqueness.
-- Fixture data rolls back; tests do not alter production-shaped indexes.
SELECT ok(to_regclass('public.clients_linked_user_id_unique') IS NULL AND EXISTS(SELECT 1 FROM pg_index WHERE indexrelid=to_regclass('public.clients_tenant_linked_user_key') AND indisunique AND indisvalid AND indisready AND pg_get_indexdef(indexrelid)='CREATE UNIQUE INDEX clients_tenant_linked_user_key ON public.clients USING btree (tenant_id, linked_user_id)') AND EXISTS(SELECT 1 FROM pg_index WHERE indexrelid=to_regclass('public.clients_linked_user_lookup_idx') AND NOT indisunique AND indisvalid AND indisready AND pg_get_indexdef(indexrelid)='CREATE INDEX clients_linked_user_lookup_idx ON public.clients USING btree (linked_user_id) WHERE (linked_user_id IS NOT NULL)'),'Native63 current per-business uniqueness and indexed user lookup phase 1');
SELECT throws_ok($guard$ INSERT INTO public.clients(id,tenant_id,linked_user_id,created_by,first_name,last_name,status) VALUES
 ('e0970300-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000001','e0970100-0000-4000-8000-000000000002','e0970100-0000-4000-8000-000000000001','Jordan','Rivera','active'); $guard$,'23505',NULL,'original per-business constraint refuses a duplicate contact for the same login');
SELECT ok(EXISTS (SELECT 1 FROM pg_index WHERE indexrelid=to_regclass('public.clients_tenant_linked_user_key') AND indisunique),'current schema retains original within-business uniqueness');
INSERT INTO public.clients(id,tenant_id,linked_user_id,created_by,first_name,last_name,status) VALUES
 ('e0970300-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000002','e0970100-0000-4000-8000-000000000002','e0970100-0000-4000-8000-000000000001','Jordan','Rivera','active');

CREATE FUNCTION pg_temp.as_scope_user(actor uuid,statement text,headers text DEFAULT '{}')
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE answer jsonb;
BEGIN
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',actor,'role','authenticated')::text,true);
 PERFORM set_config('request.headers',headers,true);
 SET LOCAL ROLE authenticated;
 BEGIN EXECUTE statement INTO answer;
 EXCEPTION WHEN OTHERS THEN answer:=jsonb_build_object('sqlstate',SQLSTATE); END;
 RESET ROLE;
 PERFORM set_config('request.jwt.claims','{}',true);
 PERFORM set_config('request.headers','{}',true);
 RETURN answer;
END $$;
CREATE FUNCTION pg_temp.scope_read(statement text,business text DEFAULT NULL)
RETURNS jsonb LANGUAGE sql AS $$
 SELECT pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000002',statement,
  CASE WHEN business IS NULL THEN '{}' ELSE jsonb_build_object('x-client-portal-business',business)::text END) $$;

SELECT is(pg_temp.scope_read('SELECT to_jsonb(public.client_portal_relationship_id())')->>'sqlstate','42501','no header retains original ambiguity refusal');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_access_state()')->>'state','multiple','no header retains original multiple state');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(public.client_portal_relationship_id(''e0970200-0000-4000-8000-000000000002''))'),
 to_jsonb('e0970300-0000-4000-8000-000000000002'::text),'legacy explicit argument remains compatible');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(public.client_portal_relationship_id())','e0970200-0000-4000-8000-000000000001'),
 to_jsonb('e0970300-0000-4000-8000-000000000001'::text),'hint A resolves only actual own A');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(public.client_portal_relationship_id())','e0970200-0000-4000-8000-000000000002'),
 to_jsonb('e0970300-0000-4000-8000-000000000002'::text),'hint B resolves only actual own B');
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(public.client_portal_relationship_id())','e0970200-0000-4000-8000-000000000003') IS NULL,'foreign hint grants no relationship');
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(public.client_portal_relationship_id(''e0970200-0000-4000-8000-000000000002''))','e0970200-0000-4000-8000-000000000001') IS NULL,'conflicting argument cannot escape selected scope even when both are own');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_frame()','e0970200-0000-4000-8000-000000000001')#>>'{profile,id}',
 'e0970300-0000-4000-8000-000000000001','original composed frame carries A identity');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_frame()','e0970200-0000-4000-8000-000000000002')#>>'{brand,tenant_name}',
 'Harbor Lane Advisors','original frame brand follows selected B');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_frame()','e0970200-0000-4000-8000-000000000002')#>>'{config,welcome}',
 'Welcome B','original config follows same B snapshot');
SELECT is((SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(pg_temp.scope_read('SELECT public.client_portal_frame()','e0970200-0000-4000-8000-000000000001')) k),
 ARRAY['actor_id','brand','config','profile'],'original closed frame contract unchanged');
SELECT ok(pg_temp.scope_read('SELECT public.client_portal_frame()','e0970200-0000-4000-8000-000000000003') IS NULL,'foreign hint cannot obtain a frame');
SELECT ok(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.client_portal_frame()',
 '{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}') IS NULL,'owner role does not become a customer');
SELECT ok(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003','SELECT public.client_portal_frame()',
 '{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}') IS NULL,'changed actor cannot reuse prior selection');
SELECT is(pg_temp.as_scope_user(NULL,'SELECT public.client_portal_frame()',
 '{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}')->>'sqlstate','42501','selected hint never replaces authentication');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_frame()','not-a-business')->>'sqlstate','42501','invalid hint refuses instead of falling back');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_access_state()','')->>'sqlstate','42501','blank hint refuses, not multiple or another business');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000002','SELECT public.client_portal_frame()',
 '{"x-client-portal-business":null}')->>'sqlstate','42501','JSON null hint refuses');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000002','SELECT public.client_portal_frame()',
 '{"x-client-portal-business":42}')->>'sqlstate','42501','non-text hint refuses');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000002','SELECT public.client_portal_frame()',
 '[]')->>'sqlstate','42501','invalid header envelope refuses');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000002','SELECT public.client_portal_frame()',
 'broken-json')->>'sqlstate','42501','malformed request metadata refuses');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_access_state()','e0970200-0000-4000-8000-000000000001')->>'state','open','selected open state is genuine');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_access_state()','e0970200-0000-4000-8000-000000000003')->>'state','none','foreign state reveals no notice');



-- Exact Account/Consent intent: original writers/ledger and real caller roles, same rollback.
DO $fixture$ BEGIN PERFORM public._attach_client_address('e0970200-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000002','email','scope-client@tests.invalid'); END $fixture$;
SELECT ok(has_function_privilege('authenticated','public.client_portal_update_self_profile_scoped(timestamp with time zone,jsonb,uuid,uuid)','EXECUTE') AND NOT has_function_privilege('anon','public.client_portal_update_self_profile_scoped(timestamp with time zone,jsonb,uuid,uuid)','EXECUTE'),'client_portal_update_self_profile_scoped has only the intended customer execution lane');
SELECT ok(has_function_privilege('authenticated','public.client_portal_communication_preferences_scoped(uuid,uuid)','EXECUTE') AND NOT has_function_privilege('anon','public.client_portal_communication_preferences_scoped(uuid,uuid)','EXECUTE'),'client_portal_communication_preferences_scoped has only the intended customer execution lane');
SELECT ok(has_function_privilege('authenticated','public.client_portal_set_communication_preference_scoped(text,text,boolean,uuid,uuid)','EXECUTE') AND NOT has_function_privilege('anon','public.client_portal_set_communication_preference_scoped(text,text,boolean,uuid,uuid)','EXECUTE'),'client_portal_set_communication_preference_scoped has only the intended customer execution lane');
SELECT ok(has_function_privilege('authenticated','public.client_portal_set_shared_context_consent_scoped(boolean,uuid,uuid)','EXECUTE') AND NOT has_function_privilege('anon','public.client_portal_set_shared_context_consent_scoped(boolean,uuid,uuid)','EXECUTE'),'client_portal_set_shared_context_consent_scoped has only the intended customer execution lane');
SELECT ok(NOT has_function_privilege('authenticated','public._client_portal_lock_expected_relationship(uuid,uuid)','EXECUTE') AND NOT has_function_privilege('anon','public._client_portal_lock_expected_relationship(uuid,uuid)','EXECUTE') AND NOT has_function_privilege('service_role','public._client_portal_lock_expected_relationship(uuid,uuid)','EXECUTE'),'internal expected-client clamp has no caller execution grant');
SELECT is((SELECT md5(prosrc) FROM pg_proc WHERE oid='public.client_portal_update_self_profile(timestamp with time zone,jsonb,uuid)'::regprocedure),'9379b1eefb7f8f7e4602dd2efadaf298','original client_portal_update_self_profile implementation is unchanged');
SELECT is((SELECT md5(prosrc) FROM pg_proc WHERE oid='public.client_portal_communication_preferences(uuid)'::regprocedure),'38cfa46de9563d425141d7ab39acb84a','original client_portal_communication_preferences implementation is unchanged');
SELECT is((SELECT md5(prosrc) FROM pg_proc WHERE oid='public.client_portal_set_communication_preference(text,text,boolean,uuid)'::regprocedure),'5f2808edc0841fa1b34aac96f0e7c82f','original client_portal_set_communication_preference implementation is unchanged');
SELECT is((SELECT md5(prosrc) FROM pg_proc WHERE oid='public.client_portal_set_shared_context_consent(boolean,uuid)'::regprocedure),'d036a24e4eb942b314a77dc32ac3c676','original client_portal_set_shared_context_consent implementation is unchanged');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_update_self_profile_scoped(NULL,''{"city":"must not be saved"}'',''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000001'')','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','foreign expected client refuses original Account/Consent adapter 1');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_communication_preferences_scoped(''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000001'')','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','foreign expected client refuses original Account/Consent adapter 2');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_communication_preference_scoped(''email'',NULL,false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000001'')','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','foreign expected client refuses original Account/Consent adapter 3');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_shared_context_consent_scoped(false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000001'')','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','foreign expected client refuses original Account/Consent adapter 4');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_update_self_profile_scoped(NULL,''{"city":"must not be saved"}'',''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000001')->>'sqlstate','42501','conflicting selected business refuses original Account/Consent adapter 1');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_communication_preferences_scoped(''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000001')->>'sqlstate','42501','conflicting selected business refuses original Account/Consent adapter 2');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_communication_preference_scoped(''email'',NULL,false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000001')->>'sqlstate','42501','conflicting selected business refuses original Account/Consent adapter 3');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_shared_context_consent_scoped(false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000001')->>'sqlstate','42501','conflicting selected business refuses original Account/Consent adapter 4');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003','SELECT public.client_portal_update_self_profile_scoped(NULL,''{"city":"must not be saved"}'',''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','foreign actual actor refuses original Account/Consent adapter 1');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003','SELECT public.client_portal_communication_preferences_scoped(''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','foreign actual actor refuses original Account/Consent adapter 2');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003','SELECT public.client_portal_set_communication_preference_scoped(''email'',NULL,false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','foreign actual actor refuses original Account/Consent adapter 3');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003','SELECT public.client_portal_set_shared_context_consent_scoped(false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','foreign actual actor refuses original Account/Consent adapter 4');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.client_portal_update_self_profile_scoped(NULL,''{"city":"must not be saved"}'',''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','owner is not a customer refuses original Account/Consent adapter 1');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.client_portal_communication_preferences_scoped(''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','owner is not a customer refuses original Account/Consent adapter 2');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.client_portal_set_communication_preference_scoped(''email'',NULL,false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','owner is not a customer refuses original Account/Consent adapter 3');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.client_portal_set_shared_context_consent_scoped(false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','owner is not a customer refuses original Account/Consent adapter 4');
SELECT is(pg_temp.as_scope_user(NULL,'SELECT public.client_portal_update_self_profile_scoped(NULL,''{"city":"must not be saved"}'',''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','missing actor refuses original Account/Consent adapter 1');
SELECT is(pg_temp.as_scope_user(NULL,'SELECT public.client_portal_communication_preferences_scoped(''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','missing actor refuses original Account/Consent adapter 2');
SELECT is(pg_temp.as_scope_user(NULL,'SELECT public.client_portal_set_communication_preference_scoped(''email'',NULL,false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','missing actor refuses original Account/Consent adapter 3');
SELECT is(pg_temp.as_scope_user(NULL,'SELECT public.client_portal_set_shared_context_consent_scoped(false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'sqlstate','42501','missing actor refuses original Account/Consent adapter 4');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_update_self_profile_scoped(NULL,''{"city":"must not be saved"}'',''e0970200-0000-4000-8000-000000000002'',NULL)','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','missing expected client refuses original Account/Consent adapter 1');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_communication_preferences_scoped(''e0970200-0000-4000-8000-000000000002'',NULL)','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','missing expected client refuses original Account/Consent adapter 2');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_communication_preference_scoped(''email'',NULL,false,''e0970200-0000-4000-8000-000000000002'',NULL)','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','missing expected client refuses original Account/Consent adapter 3');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_shared_context_consent_scoped(false,''e0970200-0000-4000-8000-000000000002'',NULL)','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','missing expected client refuses original Account/Consent adapter 4');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_update_self_profile_scoped(NULL,''{"city":"must not be saved"}'',NULL,''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','missing explicit business refuses original Account/Consent adapter 1');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_communication_preferences_scoped(NULL,''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','missing explicit business refuses original Account/Consent adapter 2');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_communication_preference_scoped(''email'',NULL,false,NULL,''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','missing explicit business refuses original Account/Consent adapter 3');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_shared_context_consent_scoped(false,NULL,''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000002')->>'sqlstate','42501','missing explicit business refuses original Account/Consent adapter 4');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_communication_preferences_scoped(''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000002')->>'business_name','Harbor Lane Advisors','exact selected B preference read uses the original business projection');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_communication_preferences(''e0970200-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000002')->>'business_name','Harbor Lane Advisors','original preference ABI remains compatible');
SELECT is(pg_temp.scope_read(format('SELECT public.client_portal_update_self_profile_scoped(%L::timestamptz,%L::jsonb,%L::uuid,%L::uuid)',(SELECT updated_at FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000002'),'{"city":"Scope fixture B"}','e0970200-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000002'),'e0970200-0000-4000-8000-000000000002')->>'city','Scope fixture B','exact original profile CAS saves selected B');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_self_profile()','e0970200-0000-4000-8000-000000000002')->>'city','Scope fixture B','original fresh B profile proves the saved value');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_self_profile()','e0970200-0000-4000-8000-000000000001')->>'city',NULL::text,'the same actor''s A profile is unchanged');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_shared_context_consent_scoped(false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000002')->>'ok','true','exact sharing adapter returns original confirmed receipt');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_communication_preference_scoped(''email'',NULL,false,''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000002')->>'ok','true','exact email opt-out calls only the original native writer');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_communication_preferences_scoped(''e0970200-0000-4000-8000-000000000002'',''e0970300-0000-4000-8000-000000000002'')','e0970200-0000-4000-8000-000000000002')#>>'{email,state}','off','fresh original preference projection confirms the customer opt-out');
SELECT is(pg_temp.scope_read(format('SELECT public.client_portal_update_self_profile_scoped(%L::timestamptz,%L::jsonb,%L::uuid,%L::uuid)',(SELECT updated_at FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000002'),'{"tenant_id":"forbidden"}','e0970200-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000002'),'e0970200-0000-4000-8000-000000000002')->>'sqlstate','22023','original native profile allowlist still refuses privilege fields');

-- Original Sessions and admission only. No booking writer or provider call.
INSERT INTO public.calendars(id,tenant_id,created_by,slug,title,duration_min,min_notice_min,enabled) VALUES
 ('e0970700-0000-4000-8000-000000000001','e0970200-0000-4000-8000-000000000001','e0970100-0000-4000-8000-000000000001','test-tenant-scope-sessions-a','Session A',60,60,true),
 ('e0970700-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000002','e0970100-0000-4000-8000-000000000001','test-tenant-scope-sessions-b','Session B',60,60,true),
 ('e0970700-0000-4000-8000-000000000003','e0970200-0000-4000-8000-000000000003','e0970100-0000-4000-8000-000000000001','test-tenant-scope-sessions-c','Session C',60,60,true);
INSERT INTO public.internal_bookings(id,tenant_id,host_user_id,contact_id,calendar_id,title,notes,start_at,end_at,timezone,status,booking_kind,source) VALUES
 ('e0970800-0000-4000-8000-000000000001','e0970200-0000-4000-8000-000000000001','e0970100-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000001','e0970700-0000-4000-8000-000000000001','Private title A','Private staff note',now()+interval '3 hours',now()+interval '4 hours','UTC','scheduled','single','internal'),
 ('e0970800-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000002','e0970100-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000002','e0970700-0000-4000-8000-000000000002','Private title B','Private staff note',now()+interval '5 hours',now()+interval '6 hours','UTC','scheduled','single','internal'),
 ('e0970800-0000-4000-8000-000000000003','e0970200-0000-4000-8000-000000000003','e0970100-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000003','e0970700-0000-4000-8000-000000000003','Private title C','Private staff note',now()+interval '7 hours',now()+interval '8 hours','UTC','scheduled','single','internal');
CREATE FUNCTION pg_temp.scope_session_admit(booking_id uuid,business uuid,header text DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $session$
 SELECT pg_temp.scope_read(format('SELECT public.client_portal_session_change_admit(%L::uuid,''cancel'',%L::uuid,NULL,%L::uuid)',booking_id,'e0970900-0000-4000-8000-000000000001',business),header) $session$;
SELECT is(pg_temp.scope_read('SELECT public.client_portal_sessions()','e0970200-0000-4000-8000-000000000001')#>>'{sessions,0,id}',
 'e0970800-0000-4000-8000-000000000001','original selected A sessions contain only A booking');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_sessions()','e0970200-0000-4000-8000-000000000002')#>>'{sessions,0,id}',
 'e0970800-0000-4000-8000-000000000002','original selected B sessions contain only B booking');
SELECT ok(pg_temp.scope_read('SELECT public.client_portal_sessions(NULL,''upcoming'',NULL,1)','e0970200-0000-4000-8000-000000000002')->>'tenant_id'='e0970200-0000-4000-8000-000000000002'
 AND pg_temp.scope_read('SELECT public.client_portal_sessions(NULL,''upcoming'',NULL,1)','e0970200-0000-4000-8000-000000000002')::text NOT LIKE '%Private%',
 'Home one-item session read uses same business and excludes original private notes/title');
SELECT ok(pg_temp.scope_read('SELECT public.client_portal_sessions()','e0970200-0000-4000-8000-000000000003') IS NULL,'foreign business session read has no fallback');
SELECT ok(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003','SELECT public.client_portal_sessions()',
 '{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}') IS NULL,'other actual customer cannot read A sessions');
SELECT ok(pg_temp.scope_read($session$SELECT public.client_portal_sessions('e0970200-0000-4000-8000-000000000002')$session$,
 'e0970200-0000-4000-8000-000000000001') IS NULL,'conflicting native sessions business and header refuse');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_sessions()')->>'sqlstate','42501','unselected multiple session relationships retain native refusal');
SELECT is(pg_temp.scope_session_admit('e0970800-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000002')->>'ok','true',
 'original booking-manage explicit B admission works without a new Edge header');
SELECT is(pg_temp.scope_session_admit('e0970800-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000001')->>'error','SESSION_NOT_FOUND',
 'selected A body cannot admit B booking even though both relationships belong to this actor');
SELECT is(pg_temp.scope_session_admit('e0970800-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000001')->>'error','SESSION_NOT_FOUND',
 'conflicting selected header cannot authorize B change');
SELECT is(pg_temp.scope_session_admit('e0970800-0000-4000-8000-000000000003','e0970200-0000-4000-8000-000000000003')->>'error','SESSION_NOT_FOUND',
 'foreign customer original booking cannot be admitted');
UPDATE public.calendars SET min_notice_min=1000 WHERE id='e0970700-0000-4000-8000-000000000001';
SELECT is(pg_temp.scope_session_admit('e0970800-0000-4000-8000-000000000001','e0970200-0000-4000-8000-000000000001')->>'error','SESSION_CHANGE_WINDOW_CLOSED',
 'selected business never overrides the original calendar notice window');
UPDATE public.calendars SET min_notice_min=60 WHERE id='e0970700-0000-4000-8000-000000000001';
SELECT ok((SELECT count(*)=3 AND bool_and(status='scheduled') FROM public.internal_bookings WHERE id::text LIKE 'e0970800-%'),
 'admission is read-only and never cancels or reschedules the bookings');

-- Original per-item shared Planning records. Final fixture share state only;
-- no production writer, provider action or additional customer identity.
INSERT INTO public.plan_items(id,tenant_id,item_type,created_by,contact_id,title,summary,status,client_shared_at,client_shared_by) VALUES
 ('e0970500-0000-4000-8000-000000000001','e0970200-0000-4000-8000-000000000001','task','e0970100-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000001','Shared work A','Private operating note A','open',now(),'e0970100-0000-4000-8000-000000000001'),
 ('e0970500-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000002','task','e0970100-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000002','Shared work B','Private operating note B','open',now(),'e0970100-0000-4000-8000-000000000001'),
 ('e0970500-0000-4000-8000-000000000003','e0970200-0000-4000-8000-000000000001','task','e0970100-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000001','Unshared work A','Private unshared record','open',NULL,NULL);
SELECT is(pg_temp.scope_read('SELECT public.client_portal_progress()','e0970200-0000-4000-8000-000000000001')#>>'{items,0,id}',
 'e0970500-0000-4000-8000-000000000001','selected A progress returns original shared A item');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_progress()','e0970200-0000-4000-8000-000000000002')#>>'{items,0,id}',
 'e0970500-0000-4000-8000-000000000002','selected B progress returns original shared B item');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_progress()','e0970200-0000-4000-8000-000000000001')#>>'{summary,shared}',
 '1','progress summary excludes private work and other business');
SELECT ok(jsonb_array_length(pg_temp.scope_read('SELECT public.client_portal_progress(NULL,1)','e0970200-0000-4000-8000-000000000002')->'items')=1
 AND pg_temp.scope_read('SELECT public.client_portal_progress(NULL,1)','e0970200-0000-4000-8000-000000000002')->>'tenant_id'='e0970200-0000-4000-8000-000000000002'
 AND pg_temp.scope_read('SELECT public.client_portal_progress(NULL,1)','e0970200-0000-4000-8000-000000000002')::text NOT LIKE '%Private operating note%',
 'one-item Home read has same selected business and no private summary');
SELECT ok(pg_temp.scope_read('SELECT public.client_portal_progress()','e0970200-0000-4000-8000-000000000003') IS NULL,'foreign progress business has no fallback');
SELECT ok(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003','SELECT public.client_portal_progress()',
 '{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}') IS NULL,'other customer cannot read original A shared work');
SELECT ok(pg_temp.scope_read($progress$SELECT public.client_portal_progress('e0970200-0000-4000-8000-000000000002')$progress$,
 'e0970200-0000-4000-8000-000000000001') IS NULL,'conflicting explicit progress business/header has no fallback');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_progress()')->>'sqlstate','42501','unselected multi-business progress retains native ambiguity refusal');


-- Original assigned-work RLS and versioned response writer. Notifications and
-- activity remain original native records inside this rolled-back transaction.
INSERT INTO public.paige_customer_actions(id,tenant_id,contact_id,initiated_by_admin_id,action_type,title,status,expires_at,updated_at) VALUES
 ('e0970600-0000-4000-8000-000000000001','e0970200-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000001','e0970100-0000-4000-8000-000000000001','task','Assigned A','proposed','2099-01-01T00:00:00Z','2026-01-01T00:00:00Z'),
 ('e0970600-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000002','e0970100-0000-4000-8000-000000000001','task','Assigned B','proposed','2099-01-01T00:00:00Z','2026-01-01T00:00:00Z'),
 ('e0970600-0000-4000-8000-000000000003','e0970200-0000-4000-8000-000000000003','e0970300-0000-4000-8000-000000000003','e0970100-0000-4000-8000-000000000001','task','Assigned C','proposed','2099-01-01T00:00:00Z','2026-01-01T00:00:00Z');
CREATE FUNCTION pg_temp.scope_actions(business text,contact uuid) RETURNS jsonb LANGUAGE sql AS $actions$
 SELECT pg_temp.scope_read(format('SELECT coalesce(jsonb_agg(to_jsonb(a)),''[]''::jsonb) FROM (SELECT id,tenant_id,contact_id,status FROM public.paige_customer_actions WHERE tenant_id=%L::uuid AND contact_id=%L::uuid ORDER BY id) a',business,contact),business) $actions$;
CREATE FUNCTION pg_temp.scope_respond(action_id uuid,business text,version timestamptz) RETURNS jsonb LANGUAGE sql AS $actions$
 SELECT pg_temp.scope_read(format('SELECT public.customer_respond_to_action(%L::uuid,''completed'',NULL,%L::timestamptz)',action_id,version),business) $actions$;
SELECT is(pg_temp.scope_actions('e0970200-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000001')#>>'{0,id}',
 'e0970600-0000-4000-8000-000000000001','original RLS read returns own selected A action');
SELECT is(pg_temp.scope_actions('e0970200-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000002')#>>'{0,id}',
 'e0970600-0000-4000-8000-000000000002','original RLS read returns own selected B action');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003',
 $actions$SELECT coalesce(jsonb_agg(to_jsonb(a)),'[]'::jsonb) FROM (SELECT id FROM public.paige_customer_actions WHERE id='e0970600-0000-4000-8000-000000000001') a$actions$,
 '{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}'),'[]'::jsonb,'other actual customer cannot read A action');
SELECT is(pg_temp.scope_respond('e0970600-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000002','2026-01-01T00:00:00Z')->>'ok',
 'true','selected B responds through original exact-version native writer');
SELECT ok((SELECT count(*)=1 AND bool_and(contact_id='e0970300-0000-4000-8000-000000000002' AND responded_by_user_id='e0970100-0000-4000-8000-000000000002' AND response_type='completed')
 FROM public.paige_customer_responses WHERE action_id='e0970600-0000-4000-8000-000000000002'),'canonical response retains original business relationship and actual actor');
SELECT is(pg_temp.scope_respond('e0970600-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000002','2026-01-01T00:00:00Z')->>'error',
 'ACTION_VERSION_CONFLICT','old version cannot duplicate the response');
SELECT is(pg_temp.scope_respond('e0970600-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000001',
 (SELECT updated_at FROM public.paige_customer_actions WHERE id='e0970600-0000-4000-8000-000000000002'))->>'error','FORBIDDEN','conflicting selected business cannot respond to B');
SELECT is(pg_temp.scope_respond('e0970600-0000-4000-8000-000000000003','e0970200-0000-4000-8000-000000000003','2026-01-01T00:00:00Z')->>'error',
 'FORBIDDEN','customer cannot respond to another actual customer action');
SELECT is(pg_temp.scope_respond('e0970600-0000-4000-8000-000000000001','e0970200-0000-4000-8000-000000000001',NULL)->>'error',
 'ACTION_VERSION_CONFLICT','missing exact action version is refused');
SELECT is(pg_temp.scope_actions('e0970200-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000002')#>>'{0,status}',
 'customer_acted','returning read contains original saved B status');

-- Original business-shared Conversations, distinct from the private CURA service below.
-- Native writers only, provider execution disabled, all synthetic rows rolled back.
CREATE FUNCTION pg_temp.scope_send_message(business text,body text,request_id uuid,kind text DEFAULT 'message')
RETURNS jsonb LANGUAGE sql AS $message$
 SELECT pg_temp.scope_read(format('SELECT public.client_portal_send_message(%L,%L::uuid,%L,%L::uuid)',body,request_id,kind,business),business) $message$;
CREATE FUNCTION pg_temp.scope_conversation(business text)
RETURNS jsonb LANGUAGE sql AS $message$
 SELECT pg_temp.scope_read(format('SELECT public.client_portal_conversation(%L::uuid)',business),business) $message$;
CREATE TEMP TABLE scope_messages(business text,result jsonb);
INSERT INTO scope_messages VALUES
 ('e0970200-0000-4000-8000-000000000001',pg_temp.scope_send_message('e0970200-0000-4000-8000-000000000001','Shared A only','e0970400-0000-4000-8000-000000000001','help')),
 ('e0970200-0000-4000-8000-000000000002',pg_temp.scope_send_message('e0970200-0000-4000-8000-000000000002','Shared B only','e0970400-0000-4000-8000-000000000002'));
SELECT is(result->>'ok','true','selected A help writes through original Conversations') FROM scope_messages WHERE business='e0970200-0000-4000-8000-000000000001';
SELECT is(result->>'ok','true','selected B message writes through original Conversations') FROM scope_messages WHERE business='e0970200-0000-4000-8000-000000000002';
SELECT is(pg_temp.scope_conversation('e0970200-0000-4000-8000-000000000001')#>'{messages}',
 jsonb_build_array(jsonb_build_object('id',result->>'message_id','author','customer','kind','help','body','Shared A only','created_at',result->>'created_at','request_id','e0970400-0000-4000-8000-000000000001')),
 'A reads only its own original shared help receipt') FROM scope_messages WHERE business='e0970200-0000-4000-8000-000000000001';
SELECT is(pg_temp.scope_conversation('e0970200-0000-4000-8000-000000000002')#>'{messages}',
 jsonb_build_array(jsonb_build_object('id',result->>'message_id','author','customer','kind','message','body','Shared B only','created_at',result->>'created_at','request_id','e0970400-0000-4000-8000-000000000002')),
 'B reads only its own original shared message receipt') FROM scope_messages WHERE business='e0970200-0000-4000-8000-000000000002';
SELECT ok(pg_temp.scope_send_message('e0970200-0000-4000-8000-000000000001','Shared A only','e0970400-0000-4000-8000-000000000001','help')
 @> jsonb_build_object('ok',true,'replayed',true,'message_id',result->>'message_id'),'uncertain A retry reuses original canonical message identity') FROM scope_messages WHERE business='e0970200-0000-4000-8000-000000000001';
SELECT is(pg_temp.scope_read($message$SELECT public.client_portal_send_message('Wrong business','e0970400-0000-4000-8000-000000000004','message','e0970200-0000-4000-8000-000000000002')$message$,
 'e0970200-0000-4000-8000-000000000001')->>'error','NO_RELATIONSHIP','a conflicting business argument cannot escape the captured request');
SELECT ok(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003',
 $message$SELECT public.client_portal_conversation('e0970200-0000-4000-8000-000000000001')$message$,
 '{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}') IS NULL,'another customer cannot read A shared messages');
SELECT is((SELECT jsonb_build_object('tenant',m.tenant_id,'contact',m.contact_id,'channel',m.channel_type,'actor',m.meta#>>'{portal,author_user_id}')
 FROM public.messages m JOIN scope_messages proof ON m.id::text=proof.result->>'message_id' WHERE proof.business='e0970200-0000-4000-8000-000000000001'),
 jsonb_build_object('tenant','e0970200-0000-4000-8000-000000000001','contact','e0970300-0000-4000-8000-000000000001','channel','portal','actor','e0970100-0000-4000-8000-000000000002'),
 'physical business record retains original tenant/client and actual customer attribution');

-- Existing original private conversation service/RLS under the same current-schema
-- CI fixture. No turn/provider execution, extra production identity or new writer.
CREATE FUNCTION pg_temp.open_scoped_chat(business text DEFAULT NULL)
RETURNS jsonb LANGUAGE sql AS $chat$
 SELECT pg_temp.scope_read('SELECT to_jsonb(public.paige_chat_thread_create(NULL,''customer'',''Native scope proof'',''{"audience":"customer_private"}''::jsonb))',business) $chat$;
CREATE TEMP TABLE scope_chats(business text,opened jsonb);
INSERT INTO scope_chats VALUES
 ('e0970200-0000-4000-8000-000000000001',pg_temp.open_scoped_chat('e0970200-0000-4000-8000-000000000001')),
 ('e0970200-0000-4000-8000-000000000002',pg_temp.open_scoped_chat('e0970200-0000-4000-8000-000000000002'));
CREATE FUNCTION pg_temp.read_scoped_chat(business text,opened jsonb)
RETURNS jsonb LANGUAGE sql AS $chat$
 SELECT pg_temp.scope_read(format('SELECT jsonb_build_object(''tenant'',tenant_id,''contact'',contact_id,''audience'',audience,''lens'',lens) FROM public.paige_chat_threads WHERE id::text=%L',opened#>>'{}'),business) $chat$;
SELECT is((SELECT jsonb_typeof(opened) FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000001'),'string','selected A opens an original private thread');
SELECT is((SELECT jsonb_typeof(opened) FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000002'),'string','selected B opens an original private thread');
SELECT ok((SELECT opened FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000001') IS DISTINCT FROM
 (SELECT opened FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000002'),'original private thread identity differs across businesses');
SELECT is(pg_temp.open_scoped_chat('e0970200-0000-4000-8000-000000000001'),(SELECT opened FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000001'),'returning A reuses its original private thread');
SELECT is(pg_temp.open_scoped_chat('e0970200-0000-4000-8000-000000000002'),(SELECT opened FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000002'),'returning B reuses its original private thread');
SELECT is(pg_temp.read_scoped_chat(business,opened)->>'contact','e0970300-0000-4000-8000-000000000001','native A history reader binds its original client') FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000001';
SELECT is(pg_temp.read_scoped_chat(business,opened)->>'contact','e0970300-0000-4000-8000-000000000002','native B history reader binds its original client') FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000002';
SELECT is(pg_temp.read_scoped_chat(business,opened),jsonb_build_object('tenant',business,'contact','e0970300-0000-4000-8000-000000000001','audience','customer_private','lens','client'),'original closed A thread facts retain private audience/lens') FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000001';
SELECT ok(pg_temp.read_scoped_chat('e0970200-0000-4000-8000-000000000002',opened) IS NULL,'B request cannot read A private thread') FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000001';
SELECT ok(pg_temp.read_scoped_chat('e0970200-0000-4000-8000-000000000001',opened) IS NULL,'A request cannot read B private thread') FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000002';
SELECT ok(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001',
 format('SELECT to_jsonb(id) FROM public.paige_chat_threads WHERE id::text=%L',opened#>>'{}'),
 '{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}') IS NULL,'business staff standing does not expose a customer private conversation') FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000001';
SELECT is(pg_temp.open_scoped_chat()->>'sqlstate','42501','unselected ambiguity creates no guessed private conversation');
SELECT is(pg_temp.open_scoped_chat('e0970200-0000-4000-8000-000000000003')->>'sqlstate','42501','foreign business creates no private conversation');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003',
 'SELECT to_jsonb(public.paige_chat_thread_create(NULL,''customer'',''Refused scope'',''{}''::jsonb))',
 '{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}')->>'sqlstate','42501','another actor cannot reuse prior private conversation scope');

UPDATE public.clients SET status='archived' WHERE id='e0970300-0000-4000-8000-000000000001';
SELECT ok(pg_temp.scope_read('SELECT public.client_portal_frame()','e0970200-0000-4000-8000-000000000001') IS NULL,'archived A never falls back to open B');
UPDATE public.clients SET status='active' WHERE id='e0970300-0000-4000-8000-000000000001';
UPDATE public.tenants SET status='suspended' WHERE id='e0970200-0000-4000-8000-000000000001';
SELECT ok(pg_temp.scope_read('SELECT public.client_portal_frame()','e0970200-0000-4000-8000-000000000001') IS NULL,'inactive business cannot fall back to another business');
UPDATE public.tenants SET status='active' WHERE id='e0970200-0000-4000-8000-000000000001';
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET portal_access_state='paused',portal_access_changed_at=now()-interval '1 hour'
 WHERE id='e0970300-0000-4000-8000-000000000001';
UPDATE public.clients SET portal_access_state='paused',portal_access_changed_at=now()
 WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT set_config('paige.portal_access_write','',true);
SELECT ok(pg_temp.scope_read('SELECT public.client_portal_frame()','e0970200-0000-4000-8000-000000000001') IS NULL,'paused selection loses original frame');
SELECT ok(pg_temp.scope_read('SELECT public.client_portal_sessions()','e0970200-0000-4000-8000-000000000001') IS NULL,'paused A cannot read original sessions');
SELECT is(pg_temp.scope_session_admit('e0970800-0000-4000-8000-000000000001','e0970200-0000-4000-8000-000000000001')->>'error','SESSION_NOT_FOUND','paused A cannot admit a booking change');

SELECT ok(pg_temp.scope_read('SELECT public.client_portal_progress()','e0970200-0000-4000-8000-000000000001') IS NULL,'paused A cannot read original shared progress');
SELECT is(pg_temp.scope_respond('e0970600-0000-4000-8000-000000000001','e0970200-0000-4000-8000-000000000001','2026-01-01T00:00:00Z')->>'error','FORBIDDEN','paused A cannot write a customer action response');
SELECT is(pg_temp.scope_send_message('e0970200-0000-4000-8000-000000000001','Paused refusal','e0970400-0000-4000-8000-000000000003')->>'error','NO_RELATIONSHIP','paused A cannot send a shared message');
SELECT is(pg_temp.open_scoped_chat('e0970200-0000-4000-8000-000000000001')->>'sqlstate','42501','paused A cannot reopen a private conversation');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_access_state()','e0970200-0000-4000-8000-000000000001')#>>'{business,name}',
 'Northwind Studio','selected older pause never names latest other-business pause');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_access_state()','e0970200-0000-4000-8000-000000000001')->>'request_business_id',
 'e0970200-0000-4000-8000-000000000001','scoped notice proves the native request hint was consumed');
SELECT ok(NOT pg_temp.scope_read('SELECT public.client_portal_access_state()') ? 'request_business_id','legacy unscoped notice shape remains compatible');
SELECT is((SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(pg_temp.scope_read('SELECT public.client_portal_access_state()','e0970200-0000-4000-8000-000000000001')) k),
 ARRAY['business','request_business_id','since','state'],'scoped notice has no internal reason, note or other business');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_access_state()','e0970200-0000-4000-8000-000000000002')->>'state','paused','selected B pause is named');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_access_state()')#>>'{business,name}',
 'Harbor Lane Advisors','unselected legacy latest notice remains compatible');
SELECT set_config('paige.link_ok','1',true);
UPDATE public.clients SET linked_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT set_config('paige.link_ok','',true);
SELECT is(pg_temp.scope_read('SELECT public.client_portal_access_state()','e0970200-0000-4000-8000-000000000002')->>'state','ended','selected former user sees genuine ended notice');
SELECT ok(pg_temp.scope_read('SELECT public.client_portal_frame()','e0970200-0000-4000-8000-000000000002') IS NULL,'revoked selection cannot obtain another frame');
SELECT ok(pg_temp.scope_read('SELECT public.client_portal_sessions()','e0970200-0000-4000-8000-000000000002') IS NULL,'revoked B cannot read retained original sessions');
SELECT is(pg_temp.scope_session_admit('e0970800-0000-4000-8000-000000000002','e0970200-0000-4000-8000-000000000002')->>'error','SESSION_NOT_FOUND','revoked B cannot admit a retained booking');

SELECT ok(pg_temp.scope_read('SELECT public.client_portal_progress()','e0970200-0000-4000-8000-000000000002') IS NULL,'revoked B cannot read retained original progress');
SELECT is(pg_temp.scope_actions('e0970200-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000002'),'[]'::jsonb,'revoked B cannot read retained original actions');
SELECT ok(pg_temp.scope_conversation('e0970200-0000-4000-8000-000000000002') IS NULL,'revoked B cannot read retained shared conversation history');
SELECT ok(pg_temp.read_scoped_chat('e0970200-0000-4000-8000-000000000002',opened) IS NULL,'revoked B cannot read its retained original private thread') FROM scope_chats WHERE business='e0970200-0000-4000-8000-000000000002';
SELECT is(pg_temp.scope_read('SELECT public.client_portal_access_state()','e0970200-0000-4000-8000-000000000003')->>'state','none','foreign hint cannot reveal even own other-business ended notice');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_access_state()','e0970200-0000-4000-8000-000000000001')->>'state','paused','returning A scope remains its own pause after B ends');
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET portal_access_state='open' WHERE id='e0970300-0000-4000-8000-000000000001';
SELECT set_config('paige.portal_access_write','',true);
SELECT is(pg_temp.scope_read('SELECT public.client_portal_frame()','e0970200-0000-4000-8000-000000000001')#>>'{profile,id}',
 'e0970300-0000-4000-8000-000000000001','restoring A reuses original membership');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_frame()')#>>'{profile,id}',
 'e0970300-0000-4000-8000-000000000001','single remaining open relationship keeps original no-header behavior');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(public._client_portal_request_business())')->>'sqlstate','42501','internal parser has no customer execution grant');
SELECT ok(NOT has_function_privilege('anon','public._client_portal_request_business()','EXECUTE')
 AND NOT has_function_privilege('service_role','public._client_portal_request_business()','EXECUTE'),'internal parser has no anonymous or service grant');
SELECT ok(has_function_privilege('authenticated','public.client_portal_frame()','EXECUTE')
 AND NOT has_function_privilege('service_role','public.client_portal_frame()','EXECUTE'),'original frame ACL preserved');
SELECT is((SELECT md5(prosrc) FROM pg_proc WHERE oid='public.client_portal_frame()'::regprocedure),
 'b3826e6b52ba34cd40348112b8145883','original frame source unchanged');

-- Run the replacement scenario after incumbent access-history assertions: unlinking legitimately
-- records an ended-access notice, which must not contaminate their original timeline fixtures.
-- Same-business replacement with the SAME profile version must not inherit an earlier intent.
CREATE TEMP TABLE e09_profile_intent_before ON COMMIT DROP AS SELECT updated_at FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000001';
UPDATE public.clients SET linked_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000001';
INSERT INTO public.clients(id,tenant_id,linked_user_id,created_by,first_name,last_name,status,updated_at) SELECT 'e0970300-0000-4000-8000-000000000004','e0970200-0000-4000-8000-000000000001','e0970100-0000-4000-8000-000000000002','e0970100-0000-4000-8000-000000000001','Replacement','Customer','active',updated_at FROM e09_profile_intent_before;
SELECT is((SELECT updated_at FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000004'),(SELECT updated_at FROM e09_profile_intent_before),'same version alone cannot bind a customer identity');
SELECT is(pg_temp.scope_read(format('SELECT public.client_portal_update_self_profile_scoped(%L::timestamptz,%L::jsonb,%L::uuid,%L::uuid)',(SELECT updated_at FROM e09_profile_intent_before),'{"city":"must not be saved"}','e0970200-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000001'),'e0970200-0000-4000-8000-000000000001')->>'sqlstate','42501','replaced same-business client refuses old intent even with a matching profile version');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_communication_preferences_scoped(''e0970200-0000-4000-8000-000000000001'',''e0970300-0000-4000-8000-000000000001'')','e0970200-0000-4000-8000-000000000001')->>'sqlstate','42501','replaced same-business client refuses old intent adapter 2');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_communication_preference_scoped(''email'',NULL,false,''e0970200-0000-4000-8000-000000000001'',''e0970300-0000-4000-8000-000000000001'')','e0970200-0000-4000-8000-000000000001')->>'sqlstate','42501','replaced same-business client refuses old intent adapter 3');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_set_shared_context_consent_scoped(false,''e0970200-0000-4000-8000-000000000001'',''e0970300-0000-4000-8000-000000000001'')','e0970200-0000-4000-8000-000000000001')->>'sqlstate','42501','replaced same-business client refuses old intent adapter 4');
SELECT is(pg_temp.scope_read('SELECT public.client_portal_self_profile()','e0970200-0000-4000-8000-000000000001')->>'id','e0970300-0000-4000-8000-000000000004','original resolver identifies the actual replacement independently');
SELECT is((SELECT city FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000004'),NULL::text,'old intent changes no replacement profile');
UPDATE public.clients SET linked_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000004';
UPDATE public.clients SET linked_user_id='e0970100-0000-4000-8000-000000000002' WHERE id='e0970300-0000-4000-8000-000000000001';
SELECT is(pg_temp.scope_read('SELECT public.client_portal_self_profile()','e0970200-0000-4000-8000-000000000001')->>'id','e0970300-0000-4000-8000-000000000001','original fixture relationship is restored for all incumbent controls');

-- Legacy original customer reads: existing current-schema rollback only, original source/RLS intact.
SELECT is((SELECT md5(replace(prosrc,' AND id = public.client_portal_relationship_id(NULL::uuid)','')) FROM pg_proc WHERE oid='public.customer_paige_activity_summary(integer)'::regprocedure),'7332e6e6e8d21e808b28bc50314f13a4','customer_paige_activity_summary(integer) exact reviewed predicate inverse preserves all original source');
SELECT isnt((SELECT md5(replace(replace(prosrc,' AND id = public.client_portal_relationship_id(NULL::uuid)',''),' AND portal_access_state = ''open''','')) FROM pg_proc WHERE oid='public.customer_paige_activity_summary(integer)'::regprocedure),'7332e6e6e8d21e808b28bc50314f13a4','customer_paige_activity_summary(integer) unrelated access-predicate drift is detected');
SELECT ok((SELECT pg_get_userbyid(proowner)='postgres' AND prosecdef=false AND provolatile='v' AND proconfig=ARRAY['search_path=public'] AND (SELECT array_agg(pg_catalog.pg_get_userbyid(a.grantee)||':'||a.privilege_type||':'||a.is_grantable::text ORDER BY pg_catalog.pg_get_userbyid(a.grantee)) FROM pg_catalog.aclexplode(proacl) a)=ARRAY['authenticated:EXECUTE:false','postgres:EXECUTE:false','service_role:EXECUTE:false'] FROM pg_proc WHERE oid='public.customer_paige_activity_summary(integer)'::regprocedure),'customer_paige_activity_summary(integer) original owner/security/volatility/search path/ACL retained');
SELECT is((SELECT md5(replace(prosrc,'    AND c.id = public.client_portal_relationship_id(NULL::uuid)
','')) FROM pg_proc WHERE oid='public.get_client_service_agreement()'::regprocedure),'51c9aa687ef0fa236ef79c4c3255e1c2','get_client_service_agreement() exact reviewed predicate inverse preserves all original source');
SELECT isnt((SELECT md5(replace(replace(prosrc,'    AND c.id = public.client_portal_relationship_id(NULL::uuid)
',''),'    AND public.client_portal_access_open(c.id)','')) FROM pg_proc WHERE oid='public.get_client_service_agreement()'::regprocedure),'51c9aa687ef0fa236ef79c4c3255e1c2','get_client_service_agreement() unrelated access-predicate drift is detected');
SELECT ok((SELECT pg_get_userbyid(proowner)='postgres' AND prosecdef=true AND provolatile='s' AND proconfig=ARRAY['search_path=public'] AND (SELECT array_agg(pg_catalog.pg_get_userbyid(a.grantee)||':'||a.privilege_type||':'||a.is_grantable::text ORDER BY pg_catalog.pg_get_userbyid(a.grantee)) FROM pg_catalog.aclexplode(proacl) a)=ARRAY['authenticated:EXECUTE:false','postgres:EXECUTE:false'] FROM pg_proc WHERE oid='public.get_client_service_agreement()'::regprocedure),'get_client_service_agreement() original owner/security/volatility/search path/ACL retained');
SELECT is((SELECT md5(replace(prosrc,'    AND c.id = public.client_portal_relationship_id(NULL::uuid)
','')) FROM pg_proc WHERE oid='public.get_workspace_brand()'::regprocedure),'720d537748518bc3424325ec9acd331d','get_workspace_brand() exact reviewed predicate inverse preserves all original source');
SELECT isnt((SELECT md5(replace(replace(prosrc,'    AND c.id = public.client_portal_relationship_id(NULL::uuid)
',''),'    AND public.client_portal_access_open(c.id)','')) FROM pg_proc WHERE oid='public.get_workspace_brand()'::regprocedure),'720d537748518bc3424325ec9acd331d','get_workspace_brand() unrelated access-predicate drift is detected');
SELECT ok((SELECT pg_get_userbyid(proowner)='postgres' AND prosecdef=true AND provolatile='s' AND proconfig=ARRAY['search_path=public'] AND (SELECT array_agg(pg_catalog.pg_get_userbyid(a.grantee)||':'||a.privilege_type||':'||a.is_grantable::text ORDER BY pg_catalog.pg_get_userbyid(a.grantee)) FROM pg_catalog.aclexplode(proacl) a) IN (ARRAY['authenticated:EXECUTE:false','postgres:EXECUTE:false'],ARRAY['authenticated:EXECUTE:false','postgres:EXECUTE:false','service_role:EXECUTE:false']) FROM pg_proc WHERE oid='public.get_workspace_brand()'::regprocedure),'get_workspace_brand() original owner/security/volatility/search path/ACL retained');
UPDATE public.clients SET linked_user_id='e0970100-0000-4000-8000-000000000002' WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET portal_access_state='open',status='active' WHERE id IN ('e0970300-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000002');
SELECT set_config('paige.portal_access_write','',true);
INSERT INTO public.tenant_legal_profile(tenant_id,legal_business_name,brand_display_name,service_agreement_title,service_agreement_body) VALUES ('e0970200-0000-4000-8000-000000000001','Northwind Studio','Northwind client brand','A terms','Approved A terms'),('e0970200-0000-4000-8000-000000000002','Harbor Lane Advisors','Harbor client brand','B terms','Approved B terms') ON CONFLICT(tenant_id) DO UPDATE SET brand_display_name=EXCLUDED.brand_display_name,service_agreement_title=EXCLUDED.service_agreement_title,service_agreement_body=EXCLUDED.service_agreement_body;
SELECT is(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_workspace_brand() b','e0970200-0000-4000-8000-000000000001')->>'tenant_name','Northwind Studio','get_workspace_brand() selected A keeps actual A brand/terms');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_workspace_brand() b','e0970200-0000-4000-8000-000000000002')->>'tenant_name','Harbor Lane Advisors','get_workspace_brand() selected B keeps actual B brand/terms');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_workspace_brand() b')->>'sqlstate','42501','get_workspace_brand() ambiguous no-selection refuses');
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_workspace_brand() b','e0970200-0000-4000-8000-000000000003') IS NULL,'get_workspace_brand() foreign selection returns no record');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_workspace_brand() b','invalid')->>'sqlstate','42501','get_workspace_brand() malformed selection refuses');
SELECT ok(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003','SELECT to_jsonb(b) FROM public.get_workspace_brand() b','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}') IS NULL,'get_workspace_brand() different actual actor cannot reuse selected business');
SELECT ok(pg_temp.as_scope_user(NULL,'SELECT to_jsonb(b) FROM public.get_workspace_brand() b','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}') IS NULL,'get_workspace_brand() no subject gets no record');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_client_service_agreement() b','e0970200-0000-4000-8000-000000000001')->>'tenant_name','Northwind Studio','get_client_service_agreement() selected A keeps actual A brand/terms');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_client_service_agreement() b','e0970200-0000-4000-8000-000000000002')->>'tenant_name','Harbor Lane Advisors','get_client_service_agreement() selected B keeps actual B brand/terms');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_client_service_agreement() b')->>'sqlstate','42501','get_client_service_agreement() ambiguous no-selection refuses');
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_client_service_agreement() b','e0970200-0000-4000-8000-000000000003') IS NULL,'get_client_service_agreement() foreign selection returns no record');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_client_service_agreement() b','invalid')->>'sqlstate','42501','get_client_service_agreement() malformed selection refuses');
SELECT ok(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003','SELECT to_jsonb(b) FROM public.get_client_service_agreement() b','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}') IS NULL,'get_client_service_agreement() different actual actor cannot reuse selected business');
SELECT ok(pg_temp.as_scope_user(NULL,'SELECT to_jsonb(b) FROM public.get_client_service_agreement() b','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}') IS NULL,'get_client_service_agreement() no subject gets no record');
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET portal_access_state='paused' WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_workspace_brand() b','e0970200-0000-4000-8000-000000000002') IS NULL,'get_workspace_brand() paused selected business cannot fall through to A');
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_client_service_agreement() b','e0970200-0000-4000-8000-000000000002') IS NULL,'get_client_service_agreement() paused selected business cannot fall through to A');
UPDATE public.clients SET portal_access_state='open',status='active' WHERE id='e0970300-0000-4000-8000-000000000002';
UPDATE public.tenants SET status='active' WHERE id='e0970200-0000-4000-8000-000000000002';
SELECT set_config('paige.portal_access_write','',true);
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET status='archived' WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_workspace_brand() b','e0970200-0000-4000-8000-000000000002') IS NULL,'get_workspace_brand() archived selected business cannot fall through to A');
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_client_service_agreement() b','e0970200-0000-4000-8000-000000000002') IS NULL,'get_client_service_agreement() archived selected business cannot fall through to A');
UPDATE public.clients SET portal_access_state='open',status='active' WHERE id='e0970300-0000-4000-8000-000000000002';
UPDATE public.tenants SET status='active' WHERE id='e0970200-0000-4000-8000-000000000002';
SELECT set_config('paige.portal_access_write','',true);
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.tenants SET status='suspended' WHERE id='e0970200-0000-4000-8000-000000000002';
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_workspace_brand() b','e0970200-0000-4000-8000-000000000002') IS NULL,'get_workspace_brand() inactive selected business cannot fall through to A');
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_client_service_agreement() b','e0970200-0000-4000-8000-000000000002') IS NULL,'get_client_service_agreement() inactive selected business cannot fall through to A');
UPDATE public.clients SET portal_access_state='open',status='active' WHERE id='e0970300-0000-4000-8000-000000000002';
UPDATE public.tenants SET status='active' WHERE id='e0970200-0000-4000-8000-000000000002';
SELECT set_config('paige.portal_access_write','',true);
UPDATE public.clients SET linked_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_workspace_brand() b','e0970200-0000-4000-8000-000000000002') IS NULL,'get_workspace_brand() revoked B cannot return A');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_workspace_brand() b')->>'tenant_name','Northwind Studio','get_workspace_brand() original single-business no-header behavior retained');
SELECT ok(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_client_service_agreement() b','e0970200-0000-4000-8000-000000000002') IS NULL,'get_client_service_agreement() revoked B cannot return A');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(b) FROM public.get_client_service_agreement() b')->>'tenant_name','Northwind Studio','get_client_service_agreement() original single-business no-header behavior retained');
-- These original INVOKER/RLS cases require the actual staff workspace A. The
-- three memberships above share now(); the canonical joined_at fallback does
-- not promise which tied membership is first. Select the authorized fixture
-- workspace explicitly, just as the existing cases later switch to B.
UPDATE public.profiles SET active_tenant_id='e0970200-0000-4000-8000-000000000001'
 WHERE user_id='e0970100-0000-4000-8000-000000000001';
SELECT ok((SELECT active_tenant_id='e0970200-0000-4000-8000-000000000001'::uuid FROM public.profiles WHERE user_id='e0970100-0000-4000-8000-000000000001') IS TRUE
 AND pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT to_jsonb(public.current_user_tenant_id())')=to_jsonb('e0970200-0000-4000-8000-000000000001'::text),
 'synthetic owner explicitly enters actual workspace A before original INVOKER checks');
INSERT INTO public.clients(id,tenant_id,linked_user_id,created_by,first_name,last_name,status) VALUES ('e0970300-0000-4000-8000-000000000011','e0970200-0000-4000-8000-000000000001','e0970100-0000-4000-8000-000000000001','e0970100-0000-4000-8000-000000000001','Owner','Selflinked A','active'),('e0970300-0000-4000-8000-000000000012','e0970200-0000-4000-8000-000000000002','e0970100-0000-4000-8000-000000000001','e0970100-0000-4000-8000-000000000001','Owner','Selflinked B','active');
INSERT INTO public.paige_context_loads(tenant_id,contact_id,caller_user_id,scope,consent_state) VALUES ('e0970200-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000011','e0970100-0000-4000-8000-000000000001','contact','granted'),('e0970200-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000012','e0970100-0000-4000-8000-000000000001','contact','granted'),('e0970200-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000012','e0970100-0000-4000-8000-000000000001','contact','granted'),('e0970200-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000012','e0970100-0000-4000-8000-000000000001','contact','denied');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.customer_paige_activity_summary()','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}')->>'count','1','original INVOKER activity sees selected A only');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.customer_paige_activity_summary()','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'error','NO_LINKED_CONTACT','original INVOKER RLS refuses B while actual staff workspace remains A');
CREATE TEMP TABLE e09_legacy_staff_context ON COMMIT DROP AS SELECT active_tenant_id FROM public.profiles WHERE user_id='e0970100-0000-4000-8000-000000000001';
UPDATE public.profiles SET active_tenant_id='e0970200-0000-4000-8000-000000000002' WHERE user_id='e0970100-0000-4000-8000-000000000001';
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT to_jsonb(public.current_user_tenant_id())'),to_jsonb('e0970200-0000-4000-8000-000000000002'::text),'synthetic fixture models genuine owner-member workspace B');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.customer_paige_activity_summary()','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'count','2','original INVOKER activity sees selected B and granted consent only');
UPDATE public.profiles SET active_tenant_id=(SELECT active_tenant_id FROM e09_legacy_staff_context) WHERE user_id='e0970100-0000-4000-8000-000000000001';
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.customer_paige_activity_summary()') ->>'sqlstate','42501','INVOKER staff self-link still refuses ambiguous business');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.customer_paige_activity_summary()','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000003"}')->>'error','NO_LINKED_CONTACT','foreign hint cannot use an own activity record');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.customer_paige_activity_summary()','{"x-client-portal-business":"invalid"}')->>'sqlstate','42501','malformed activity selection refuses');
SELECT is(pg_temp.scope_read('SELECT public.customer_paige_activity_summary()','e0970200-0000-4000-8000-000000000001')->>'error','NO_LINKED_CONTACT','pure customer keeps original INVOKER clients RLS refusal');
SELECT is(pg_temp.as_scope_user(NULL,'SELECT public.customer_paige_activity_summary()') ->>'error','NO_LINKED_CONTACT','activity never substitutes for missing Auth');
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET portal_access_state='paused' WHERE id='e0970300-0000-4000-8000-000000000012';
SELECT set_config('paige.portal_access_write','',true);
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.customer_paige_activity_summary()','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'error','NO_LINKED_CONTACT','paused activity B never falls back to A');
UPDATE public.clients SET linked_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000012';
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.customer_paige_activity_summary()','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'error','NO_LINKED_CONTACT','revoked activity B never falls back to A');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.customer_paige_activity_summary()') ->>'count','1','single original self-link activity stays compatible');

-- Original legacy self-context and protected recovery: selected current-schema CI only.
SELECT is((SELECT md5(replace(prosrc,' AND id = public.client_portal_relationship_id(NULL::uuid)','')) FROM pg_proc WHERE oid='public.load_self_context()'::regprocedure),'ab8f20546c8231cbac0efc5bcc4b3381','legacy self-context exact predicate inverse preserves original consent/source path');
SELECT is((SELECT md5(replace(prosrc,'    AND id = public.client_portal_relationship_id(NULL::uuid)
','')) FROM pg_proc WHERE oid='public.ensure_client_role_self_heal()'::regprocedure),'2c3c45b1007a7658666b4863a8b9dbd0','protected recovery exact predicate inverse preserves original role/stage/audit path');
SELECT ok((SELECT pg_get_userbyid(proowner)='postgres' AND NOT prosecdef AND provolatile='v' AND proconfig=ARRAY['search_path=public'] FROM pg_proc WHERE oid='public.load_self_context()'::regprocedure) AND has_function_privilege('authenticated','public.load_self_context()','EXECUTE') AND has_function_privilege('service_role','public.load_self_context()','EXECUTE') AND NOT has_function_privilege('anon','public.load_self_context()','EXECUTE'),'self-context keeps original INVOKER/RLS/owner/ACL');
SELECT ok((SELECT pg_get_userbyid(proowner)='postgres' AND prosecdef AND provolatile='v' AND proconfig=ARRAY['search_path=public'] FROM pg_proc WHERE oid='public.ensure_client_role_self_heal()'::regprocedure) AND (SELECT array_agg(pg_get_userbyid(a.grantee)||':'||a.privilege_type||':'||a.is_grantable::text ORDER BY pg_get_userbyid(a.grantee)) FROM pg_proc p CROSS JOIN LATERAL aclexplode(p.proacl) a WHERE p.oid='public.ensure_client_role_self_heal()'::regprocedure) IN (ARRAY['postgres:EXECUTE:false'],ARRAY['postgres:EXECUTE:false','service_role:EXECUTE:false']) AND NOT has_function_privilege('authenticated','public.ensure_client_role_self_heal()','EXECUTE') AND NOT has_function_privilege('anon','public.ensure_client_role_self_heal()','EXECUTE'),'recovery preserves either observed original internal-only ACL, never grants browser execution');
SELECT is((SELECT md5(prosrc) FROM pg_proc WHERE oid='paige_portal_context_private.load(uuid,text[])'::regprocedure),
  'e68a2de3245b9da62fc73774002de716','exact native consent/context loader preserves the reviewed source contract');
SELECT ok((SELECT NOT prosecdef AND provolatile='v' AND proconfig=ARRAY['search_path=public']
  FROM pg_proc WHERE oid='public.load_contact_context(uuid,text[])'::regprocedure)
  AND has_function_privilege('authenticated','public.load_contact_context(uuid,text[])','EXECUTE')
  AND has_function_privilege('service_role','public.load_contact_context(uuid,text[])','EXECUTE')
  AND NOT has_function_privilege('anon','public.load_contact_context(uuid,text[])','EXECUTE'),
  'contact-context wrapper retains invoker mode and original execution roles');
SELECT ok(NOT has_schema_privilege('authenticated','paige_portal_context_private','USAGE')
  AND NOT has_column_privilege('authenticated','public.clients','paige_shared_context_consent','SELECT')
  AND NOT has_any_column_privilege('authenticated','public.paige_context_loads','INSERT')
  AND NOT pg_has_role('authenticated','paige_portal_context','SET')
  AND NOT pg_has_role('service_role','paige_portal_context','SET')
  AND (SELECT NOT rolcanlogin AND NOT rolbypassrls FROM pg_roles WHERE rolname='paige_portal_context'),
  'execution role is private, cannot be assumed, and exposes neither raw consent nor raw receipt insertion');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001',
  $q$SELECT paige_portal_context_private.load('e0970300-0000-4000-8000-000000000011',ARRAY['contact'])$q$)->>'sqlstate',
  '42501','caller cannot invoke the private loader directly');
SELECT is(pg_temp.scope_read('SELECT public.load_self_context()','e0970200-0000-4000-8000-000000000001')->>'error','NO_LINKED_CONTACT','pure customer retains original raw CRM RLS refusal');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h','e0970200-0000-4000-8000-000000000001')->>'sqlstate','42501','customer cannot invoke protected legacy recovery');
SELECT is(pg_temp.as_scope_user(NULL,'SELECT public.load_self_context()')->>'error','NO_LINKED_CONTACT','self-context never substitutes missing actual subject');
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET linked_user_id='e0970100-0000-4000-8000-000000000001',portal_access_state='open',status='active',portal_access_former_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000012';
SELECT set_config('paige.portal_access_write','',true);
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.load_self_context()','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}')->>'contact_id','e0970300-0000-4000-8000-000000000011','authorized INVOKER self-context reads selected A through original consent loader');
INSERT INTO public.paige_data_source_registry
  (surface, field_key, table_name, ecosystem_owner, sync_mechanism,
   paige_context_eligible, context_scope, context_fk_column, context_field_whitelist)
VALUES
  ('NativePortalApproved','native.portal.test.allowed','clients','paige','native',true,'self','id',ARRAY['id']),
  ('NativePortalPrivate','native.portal.test.private','clients','paige','native',true,'self','id',ARRAY['paige_shared_context_consent']),
  ('NativePortalOtherScope','native.portal.test.scope','clients','paige','native',true,'platform','id',ARRAY['id']);
CREATE TEMP TABLE portal_native_bundle ON COMMIT DROP AS SELECT
  pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.load_self_context()',
    '{"x-client-portal-business":"e0970200-0000-4000-8000-000000000001"}') AS result;
SELECT is(result->'bundle'->'NativePortalApproved'->0->>'id','e0970300-0000-4000-8000-000000000011',
  'registered authorized context returns exactly the selected subject') FROM portal_native_bundle;
SELECT ok(NOT ((result->'bundle') ? 'NativePortalPrivate') AND NOT ((result->'bundle') ? 'NativePortalOtherScope'),
  'excluded scope and executor-only private consent stay out of the registered context') FROM portal_native_bundle;
SELECT ok(EXISTS (SELECT 1 FROM public.paige_context_loads
  WHERE id=(result->>'load_id')::uuid AND tenant_id='e0970200-0000-4000-8000-000000000001'
    AND contact_id='e0970300-0000-4000-8000-000000000011'
    AND caller_user_id='e0970100-0000-4000-8000-000000000001' AND consent_state='self'
    AND surfaces_used @> ARRAY['NativePortalApproved'] AND NOT surfaces_used @> ARRAY['NativePortalPrivate']),
  'exact load receipt persists through the original private ledger') FROM portal_native_bundle;
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.load_self_context()','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'error','NO_LINKED_CONTACT','selected B cannot bypass original active-workspace RLS');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.load_self_context()')->>'sqlstate','42501','two legitimate self-links require explicit selection');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.load_self_context()','{"x-client-portal-business":"invalid"}')->>'sqlstate','42501','malformed self-context business does not fall back');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.load_self_context()','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000003"}')->>'error','NO_LINKED_CONTACT','foreign business cannot read another own self-context');
UPDATE public.profiles SET active_tenant_id='e0970200-0000-4000-8000-000000000002' WHERE user_id='e0970100-0000-4000-8000-000000000001';
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.load_self_context()','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'contact_id','e0970300-0000-4000-8000-000000000012','actual authorized workspace B self-context keeps exact B client identity');
SELECT ok(EXISTS(SELECT 1 FROM public.paige_context_loads WHERE contact_id='e0970300-0000-4000-8000-000000000012' AND caller_user_id='e0970100-0000-4000-8000-000000000001' AND consent_state='self'),'original self-context writes its original exact actor/client consent receipt');
UPDATE public.profiles SET active_tenant_id=(SELECT active_tenant_id FROM e09_legacy_staff_context) WHERE user_id='e0970100-0000-4000-8000-000000000001';
UPDATE public.clients SET linked_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000012';
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.load_self_context()','{"x-client-portal-business":"e0970200-0000-4000-8000-000000000002"}')->>'error','NO_LINKED_CONTACT','revoked B self-context cannot return A');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000001','SELECT public.load_self_context()')->>'contact_id','e0970300-0000-4000-8000-000000000011','original single self-context without selection stays compatible');

-- Synthetic original trusted internal lane, exclusively in this rolled-back local CI transaction.
CREATE FUNCTION pg_temp.as_scope_recovery(actor uuid,statement text,business text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE answer jsonb;
BEGIN
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',actor,'role','postgres')::text,true);
 PERFORM set_config('request.headers',CASE WHEN business IS NULL THEN '{}' ELSE jsonb_build_object('x-client-portal-business',business)::text END,true);
 SET LOCAL ROLE postgres;
 BEGIN EXECUTE statement INTO answer;
 EXCEPTION WHEN OTHERS THEN answer:=jsonb_build_object('sqlstate',SQLSTATE); END;
 RESET ROLE;
 PERFORM set_config('request.jwt.claims','{}',true);
 PERFORM set_config('request.headers','{}',true);
 RETURN answer;
END $$;
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET linked_user_id='e0970100-0000-4000-8000-000000000002',onboarding_stage=NULL,portal_access_state='open',status='active',portal_access_former_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT set_config('paige.portal_access_write','',true);
UPDATE public.clients SET onboarding_stage=NULL WHERE id='e0970300-0000-4000-8000-000000000001';
DELETE FROM public.user_roles WHERE user_id='e0970100-0000-4000-8000-000000000002' AND role='client';
SELECT is(pg_temp.as_scope_recovery('e0970100-0000-4000-8000-000000000002','SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h')->>'sqlstate','42501','protected recovery refuses ambiguity instead of choosing LIMIT1');
SELECT ok(NOT EXISTS(SELECT 1 FROM public.user_roles WHERE user_id='e0970100-0000-4000-8000-000000000002' AND role='client'),'ambiguous recovery grants no global role');
SELECT ok(pg_temp.as_scope_recovery(NULL,'SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h') IS NULL,'trusted internal without actual subject cannot recover a customer');
SELECT ok(pg_temp.as_scope_recovery('e0970100-0000-4000-8000-000000000003','SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h','e0970200-0000-4000-8000-000000000001') IS NULL,'changed actual subject cannot recover another customer');
SELECT is(pg_temp.as_scope_recovery('e0970100-0000-4000-8000-000000000002','SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h','invalid')->>'sqlstate','42501','invalid recovery selection refuses');
SELECT ok(pg_temp.as_scope_recovery('e0970100-0000-4000-8000-000000000002','SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h','e0970200-0000-4000-8000-000000000003') IS NULL,'foreign recovery selection does not fall through to own A');
SELECT is(pg_temp.as_scope_recovery('e0970100-0000-4000-8000-000000000002','SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h','e0970200-0000-4000-8000-000000000001')->>'client_id','e0970300-0000-4000-8000-000000000001','original trusted recovery initializes only exact selected A');
SELECT is((SELECT onboarding_stage FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000002'),NULL::text,'selected A recovery leaves B onboarding unchanged');
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id='e0970100-0000-4000-8000-000000000002' AND role='client'),1::bigint,'original global client role is inserted once');
SELECT is(pg_temp.as_scope_recovery('e0970100-0000-4000-8000-000000000002','SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h','e0970200-0000-4000-8000-000000000001')->>'healed','false','original repeated selected recovery is idempotent');
SELECT ok(EXISTS(SELECT 1 FROM public.paige_audit_log WHERE actor_user_id='e0970100-0000-4000-8000-000000000002' AND target_id='e0970300-0000-4000-8000-000000000001' AND action='client_role_self_heal'),'original recovery audit names actual subject and selected client');
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET portal_access_state='paused' WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT set_config('paige.portal_access_write','',true);
SELECT ok(pg_temp.as_scope_recovery('e0970100-0000-4000-8000-000000000002','SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h','e0970200-0000-4000-8000-000000000002') IS NULL,'paused B recovery never initializes or restores it');
SELECT is((SELECT onboarding_stage FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000002'),NULL::text,'paused B still has its original absent onboarding stage');
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET portal_access_state='open' WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT set_config('paige.portal_access_write','',true);
SELECT is(pg_temp.as_scope_recovery('e0970100-0000-4000-8000-000000000002','SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h','e0970200-0000-4000-8000-000000000002')->>'client_id','e0970300-0000-4000-8000-000000000002','original trusted recovery now initializes exact selected B');
UPDATE public.clients SET linked_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT ok(pg_temp.as_scope_recovery('e0970100-0000-4000-8000-000000000002','SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h','e0970200-0000-4000-8000-000000000002') IS NULL,'revoked B recovery cannot select A or restore B');
SELECT is(pg_temp.as_scope_recovery('e0970100-0000-4000-8000-000000000002','SELECT to_jsonb(h) FROM public.ensure_client_role_self_heal() h')->>'client_id','e0970300-0000-4000-8000-000000000001','original single-business trusted recovery stays compatible');

UPDATE public.clients SET linked_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000011';

-- Native56: original tier trigger must select the original exact customer, never oldest of several.
SELECT is((SELECT md5(replace(prosrc, E'     AND (NEW.client_id IS NULL OR id = NEW.client_id)\n     AND (NEW.client_id IS NOT NULL OR NOT EXISTS (\n       SELECT 1 FROM public.clients other_client\n        WHERE other_client.linked_user_id = NEW.user_id\n          AND other_client.id <> clients.id\n     ))\n', '')) FROM pg_proc WHERE oid='public.auto_advance_journey_on_tier()'::regprocedure),'5c2991f867ebd18fdd0805259e23aced','tier exact source inverse preserves all original business logic');
SELECT ok((SELECT pg_get_userbyid(proowner)='postgres' AND prosecdef AND provolatile='v' AND pronargs=0 AND pg_get_function_result(oid)='trigger' AND proconfig=ARRAY['search_path=public'] FROM pg_proc WHERE oid='public.auto_advance_journey_on_tier()'::regprocedure) AND (SELECT array_agg(pg_get_userbyid(a.grantee)||':'||a.privilege_type||':'||a.is_grantable::text ORDER BY pg_get_userbyid(a.grantee)) FROM pg_proc p CROSS JOIN LATERAL aclexplode(p.proacl) a WHERE p.oid='public.auto_advance_journey_on_tier()'::regprocedure) IN (ARRAY['postgres:EXECUTE:false'],ARRAY['postgres:EXECUTE:false','service_role:EXECUTE:false']) AND NOT has_function_privilege('authenticated','public.auto_advance_journey_on_tier()','EXECUTE') AND NOT has_function_privilege('anon','public.auto_advance_journey_on_tier()','EXECUTE'),'tier preserves original internal-only trigger ABI/owner/DEFINER/volatility/path');
SELECT ok(EXISTS(SELECT 1 FROM pg_trigger WHERE tgrelid='public.tier_state'::regclass AND tgname='trg_auto_advance_journey' AND tgfoid='public.auto_advance_journey_on_tier()'::regprocedure AND tgenabled='O') AND EXISTS(SELECT 1 FROM pg_constraint WHERE conrelid='public.tier_state'::regclass AND confrelid='public.clients'::regclass AND contype='f' AND conkey=ARRAY[(SELECT attnum FROM pg_attribute WHERE attrelid='public.tier_state'::regclass AND attname='client_id')]::smallint[]),'original enabled trigger and exact client FK remain');
UPDATE public.clients SET linked_user_id='e0970100-0000-4000-8000-000000000002',created_at='2020-01-02',journey_stage_id=1,journey_stage_slug='top_of_funnel' WHERE id='e0970300-0000-4000-8000-000000000002';
UPDATE public.clients SET created_at='2020-01-01',journey_stage_id=1,journey_stage_slug='top_of_funnel' WHERE id='e0970300-0000-4000-8000-000000000001';
INSERT INTO public.tier_state(id,contact_email,user_id,client_id,tier,payment_status,source) VALUES ('e0975600-0000-4000-8000-000000000001','tier-scope@tests.invalid','e0970100-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000002','premium','unknown','manual');
SELECT is((SELECT journey_stage_slug FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000002'),'paid_tier','explicit tier client advances exact B despite older linked A');
SELECT is((SELECT journey_stage_slug FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000001'),'top_of_funnel','exact B tier event leaves older A unchanged');
SELECT ok(EXISTS(SELECT 1 FROM public.paige_journey_stage_transitions WHERE contact_id='e0970300-0000-4000-8000-000000000002' AND from_stage_id=1 AND to_stage_id=3 AND from_stage_slug='top_of_funnel' AND to_stage_slug='paid_tier' AND source_event='tier_upgrade' AND metadata=jsonb_build_object('tier','premium')),'original transition receipt names exact B and original tier facts');
UPDATE public.tier_state SET tier='premium' WHERE id='e0975600-0000-4000-8000-000000000001';
SELECT is((SELECT count(*) FROM public.paige_journey_stage_transitions WHERE contact_id='e0970300-0000-4000-8000-000000000002' AND source_event='tier_upgrade'),1::bigint,'replayed original tier update creates no duplicate transition');
SELECT ok(EXISTS(SELECT 1 FROM public.tier_state WHERE id='e0975600-0000-4000-8000-000000000001' AND tier='premium' AND payment_status='unknown' AND source='manual' AND user_id='e0970100-0000-4000-8000-000000000002' AND client_id='e0970300-0000-4000-8000-000000000002'),'journey projection does not invent payment or rewrite original tier source');
DELETE FROM public.paige_journey_stage_transitions WHERE source_event='tier_upgrade' AND contact_id IN ('e0970300-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000003');
UPDATE public.clients SET journey_stage_id=1,journey_stage_slug='top_of_funnel' WHERE id IN ('e0970300-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000003');
UPDATE public.tier_state SET client_id=NULL,tier='vip' WHERE id='e0975600-0000-4000-8000-000000000001';
SELECT ok(NOT EXISTS(SELECT 1 FROM public.clients WHERE id IN ('e0970300-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000002') AND journey_stage_slug<>'top_of_funnel'),'ambiguous legacy event changes neither business');
SELECT is((SELECT count(*) FROM public.paige_journey_stage_transitions WHERE source_event='tier_upgrade' AND contact_id IN ('e0970300-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000002')),0::bigint,'ambiguous legacy event creates no misleading transition receipt');
UPDATE public.tier_state SET client_id='e0970300-0000-4000-8000-000000000003',tier='premium' WHERE id='e0975600-0000-4000-8000-000000000001';
SELECT ok(NOT EXISTS(SELECT 1 FROM public.clients WHERE id IN ('e0970300-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000003') AND journey_stage_slug<>'top_of_funnel'),'foreign exact client never falls back to another linked business');
UPDATE public.tier_state SET client_id='e0970300-0000-4000-8000-000000000002',user_id='e0970100-0000-4000-8000-000000000003',tier='vip' WHERE id='e0975600-0000-4000-8000-000000000001';
SELECT ok(NOT EXISTS(SELECT 1 FROM public.clients WHERE id IN ('e0970300-0000-4000-8000-000000000001','e0970300-0000-4000-8000-000000000002','e0970300-0000-4000-8000-000000000003') AND journey_stage_slug<>'top_of_funnel'),'exact client with wrong source user does not advance either identity');
UPDATE public.tier_state SET user_id=NULL,tier='premium' WHERE id='e0975600-0000-4000-8000-000000000001';
SELECT is((SELECT journey_stage_slug FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000002'),'top_of_funnel','missing source user cannot advance even an explicit client');
UPDATE public.clients SET linked_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000002';
UPDATE public.tier_state SET client_id=NULL,user_id='e0970100-0000-4000-8000-000000000002',tier='standard' WHERE id='e0975600-0000-4000-8000-000000000001';
SELECT is((SELECT journey_stage_slug FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000001'),'paid_tier','original single-business legacy fallback remains compatible');
SELECT is((SELECT count(*) FROM public.paige_journey_stage_transitions WHERE contact_id='e0970300-0000-4000-8000-000000000001' AND source_event='tier_upgrade'),1::bigint,'single-business legacy event retains original exact receipt');
UPDATE public.clients SET linked_user_id='e0970100-0000-4000-8000-000000000002' WHERE id='e0970300-0000-4000-8000-000000000002';
INSERT INTO public.tenant_journey_stages(tenant_id,slug,label,display_order) VALUES ('e0970200-0000-4000-8000-000000000002','test-tenant-tier-custom','Custom journey',1);
UPDATE public.tier_state SET client_id='e0970300-0000-4000-8000-000000000002',tier='premium' WHERE id='e0975600-0000-4000-8000-000000000001';
SELECT is((SELECT journey_stage_slug FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000002'),'top_of_funnel','original business-authored Blueprint still owns B journey');
DELETE FROM public.tenant_journey_stages WHERE tenant_id='e0970200-0000-4000-8000-000000000002' AND slug='test-tenant-tier-custom';
UPDATE public.clients SET journey_stage_id=4,journey_stage_slug='dfy_program' WHERE id='e0970300-0000-4000-8000-000000000002';
UPDATE public.tier_state SET tier='vip' WHERE id='e0975600-0000-4000-8000-000000000001';
SELECT is((SELECT journey_stage_slug FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000002'),'dfy_program','original stage ordering never downgrades advanced journey');
UPDATE public.clients SET journey_stage_id=1,journey_stage_slug='top_of_funnel' WHERE id='e0970300-0000-4000-8000-000000000002';
UPDATE public.tier_state SET tier='free' WHERE id='e0975600-0000-4000-8000-000000000001';
SELECT is((SELECT journey_stage_slug FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000002'),'top_of_funnel','original unsupported tier is still a no-op');
UPDATE public.paige_journey_stages SET slug='test-tier-held-default' WHERE slug='paid_tier';
UPDATE public.tier_state SET tier='premium' WHERE id='e0975600-0000-4000-8000-000000000001';
SELECT is((SELECT journey_stage_slug FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000002'),'top_of_funnel','missing original global paid stage degrades safely');
UPDATE public.paige_journey_stages SET slug='paid_tier' WHERE slug='test-tier-held-default';
CREATE FUNCTION pg_temp.e09_tier_receipt_failure() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'synthetic original transition receipt unavailable'; END $$;
CREATE TRIGGER e09_tier_receipt_failure BEFORE INSERT ON public.paige_journey_stage_transitions FOR EACH ROW WHEN (NEW.contact_id='e0970300-0000-4000-8000-000000000002') EXECUTE FUNCTION pg_temp.e09_tier_receipt_failure();
UPDATE public.tier_state SET tier='premium' WHERE id='e0975600-0000-4000-8000-000000000001';
SELECT is((SELECT journey_stage_slug FROM public.clients WHERE id='e0970300-0000-4000-8000-000000000002'),'top_of_funnel','original caught receipt failure atomically rolls back customer stage');
SELECT is((SELECT count(*) FROM public.paige_journey_stage_transitions WHERE contact_id='e0970300-0000-4000-8000-000000000002' AND source_event='tier_upgrade'),0::bigint,'failed original receipt never records completion');
DROP TRIGGER e09_tier_receipt_failure ON public.paige_journey_stage_transitions;
SELECT is((SELECT tier FROM public.tier_state WHERE id='e0975600-0000-4000-8000-000000000001'),'premium','original tier write survives its optional journey failure');
UPDATE public.clients SET linked_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000002';
-- End Native56 tier identity proof.

-- Native59: original shared identity reader preserves client floor without guessing a business.
CREATE FUNCTION pg_temp.e09_actor_service(subject uuid) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE result jsonb;
BEGIN
 SET LOCAL ROLE service_role;
 BEGIN SELECT public.get_actor_access(subject) INTO result;
 EXCEPTION WHEN OTHERS THEN result:=jsonb_build_object('sqlstate',SQLSTATE); END;
 RESET ROLE;RETURN result;
END $$;
SELECT is((SELECT md5(replace(replace(prosrc,$identity_predicate$    AND NOT EXISTS (SELECT 1 FROM public.clients other_client
      WHERE other_client.linked_user_id = _actor AND other_client.id <> c.id)
$identity_predicate$,''),$identity_ambiguous$  IF EXISTS (SELECT 1 FROM public.clients c WHERE c.linked_user_id = _actor) THEN
    RETURN jsonb_build_object('tier','client','account_id',NULL,'agency_id',NULL,'is_manager',false,'roles',to_jsonb(_roles),'via','client_relationship_required');
  END IF;

$identity_ambiguous$,'')) FROM pg_proc WHERE oid='public.get_actor_access(uuid)'::regprocedure),'574bad191b12f518da0a720fbb210369','shared identity exact inverse preserves every original staff/agency/platform branch');
SELECT ok((SELECT pg_get_userbyid(proowner)='postgres' AND prosecdef AND provolatile='s' AND proconfig=ARRAY['search_path=public'] AND pg_get_function_result(oid)='jsonb' AND pg_get_function_identity_arguments(oid)='_actor uuid' FROM pg_proc WHERE oid='public.get_actor_access(uuid)'::regprocedure) AND has_function_privilege('service_role','public.get_actor_access(uuid)','EXECUTE') AND NOT has_function_privilege('authenticated','public.get_actor_access(uuid)','EXECUTE') AND NOT has_function_privilege('anon','public.get_actor_access(uuid)','EXECUTE'),'shared identity original stable private service ABI and permissions retained');
SELECT is((SELECT md5(prosrc) FROM pg_proc WHERE oid='public.get_my_access()'::regprocedure),'4fdea684b3d4dfdf08753fe18820c4ed','original caller-bound identity wrapper unchanged');
SELECT is((SELECT md5(prosrc) FROM pg_proc WHERE oid='public.resolve_actor_tier(uuid,uuid)'::regprocedure),'a577a7bfb44322bebb0e407cfd440c1e','original tier fallback wrapper unchanged');
CREATE TEMP TABLE e09_actor_before ON COMMIT DROP AS SELECT public.get_actor_access('e0970100-0000-4000-8000-000000000001') owner_access,public.get_actor_access('e0970100-0000-4000-8000-000000000002') client_access,(SELECT active_tenant_id FROM public.profiles WHERE user_id='e0970100-0000-4000-8000-000000000002') client_active_tenant;
SELECT is(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000002')->>'account_id','e0970200-0000-4000-8000-000000000001','original unique client identity returns its sole business');
SELECT is(pg_temp.scope_read('SELECT public.get_my_access()')->>'account_id','e0970200-0000-4000-8000-000000000001','original authenticated wrapper reads its actual single relationship');
SELECT is(pg_temp.scope_read('SELECT public.get_actor_access(''e0970100-0000-4000-8000-000000000003'')')->>'sqlstate','42501','ordinary customer cannot supply a delegated service actor');
UPDATE public.clients SET linked_user_id='e0970100-0000-4000-8000-000000000002' WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT is(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000002')->'account_id','null'::jsonb,'two genuine client links never select the oldest business');
SELECT is(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000002')->>'tier','client','ambiguous client standing retains the least-privileged client floor');
SELECT is(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000002')->>'via','client_relationship_required','unscoped identity read truthfully requires explicit customer context');
SELECT is(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000002')->>'is_manager','false','multiple client memberships never grant management');
SELECT is(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000002')->'agency_id','null'::jsonb,'multiple client memberships never acquire agency authority');
SELECT is(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000002')->'roles',(SELECT client_access->'roles' FROM e09_actor_before),'original actor role facts unchanged');
SELECT is((SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000002')) k),ARRAY['account_id','agency_id','is_manager','roles','tier','via']::text[],'identity response keeps the original closed six keys');
SELECT is(pg_temp.scope_read('SELECT public.get_my_access()')->'account_id','null'::jsonb,'caller-bound identity wrapper refuses an ambiguous business');
SELECT is(pg_temp.scope_read('SELECT public.get_my_access()','e0970200-0000-4000-8000-000000000001')->'account_id','null'::jsonb,'request header cannot steer the legacy service identity reader');
SELECT is(pg_temp.scope_read('SELECT public.get_my_access()','e0970200-0000-4000-8000-000000000003')->'account_id','null'::jsonb,'foreign header never supplies authority to ambiguous identity');
SELECT is(public.account_tier('e0970200-0000-4000-8000-000000000001'),'tenant','original test origin has a higher business tier');
SELECT is(pg_temp.scope_read('SELECT to_jsonb(public.resolve_actor_tier(''e0970100-0000-4000-8000-000000000002'',''e0970200-0000-4000-8000-000000000001''))'),to_jsonb('client'::text),'ambiguous client does not fall back to a higher origin tier');
SELECT throws_ok($pointer$UPDATE public.profiles SET active_tenant_id='e0970200-0000-4000-8000-000000000003' WHERE user_id='e0970100-0000-4000-8000-000000000002'$pointer$,'42501','active_tenant_id must be a tenant you belong to or manage','the original active-workspace guard refuses a customer pointer without staff membership');
SELECT is(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000002')->'account_id','null'::jsonb,'a refused profile pointer grants no business context');
UPDATE public.profiles SET active_tenant_id=(SELECT client_active_tenant FROM e09_actor_before) WHERE user_id='e0970100-0000-4000-8000-000000000002';
SELECT is(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000001'),(SELECT owner_access FROM e09_actor_before),'existing current staff workspace and authority unchanged');
SELECT is(pg_temp.as_scope_user('e0970100-0000-4000-8000-000000000003','SELECT public.get_my_access()')->>'account_id','e0970200-0000-4000-8000-000000000003','another actual customer sees only their own original identity');
SELECT is(pg_temp.e09_actor_service(NULL)->>'tier','none','missing delegated subject keeps original null-actor result');
SELECT is(pg_temp.e09_actor_service('e0975900-0000-4000-8000-000000000099')->>'tier','none','unknown actual subject remains unplaced');
SELECT is(pg_temp.as_scope_user(NULL,'SELECT public.get_my_access()')->>'tier','none','missing authenticated subject never borrows a known customer');
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET portal_access_state='paused' WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT set_config('paige.portal_access_write','',true);
SELECT is(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000002')->'account_id','null'::jsonb,'paused membership does not cause an ambiguous legacy identity to guess another business');
SELECT set_config('paige.portal_access_write','1',true);
UPDATE public.clients SET portal_access_state='open' WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT set_config('paige.portal_access_write','',true);
UPDATE public.clients SET linked_user_id=NULL WHERE id='e0970300-0000-4000-8000-000000000002';
SELECT is(pg_temp.e09_actor_service('e0970100-0000-4000-8000-000000000002')->>'account_id','e0970200-0000-4000-8000-000000000001','remaining unique original business is resolved after unlink');
SELECT is(pg_temp.scope_read('SELECT public.get_my_access()')->>'account_id','e0970200-0000-4000-8000-000000000001','returning authenticated wrapper retains compatible single-business identity');
-- End Native59 identity proof.

SELECT ok(to_regclass('public.clients_linked_user_id_unique') IS NULL AND EXISTS(SELECT 1 FROM pg_index WHERE indexrelid=to_regclass('public.clients_tenant_linked_user_key') AND indisunique AND indisvalid AND indisready AND pg_get_indexdef(indexrelid)='CREATE UNIQUE INDEX clients_tenant_linked_user_key ON public.clients USING btree (tenant_id, linked_user_id)') AND EXISTS(SELECT 1 FROM pg_index WHERE indexrelid=to_regclass('public.clients_linked_user_lookup_idx') AND NOT indisunique AND indisvalid AND indisready AND pg_get_indexdef(indexrelid)='CREATE INDEX clients_linked_user_lookup_idx ON public.clients USING btree (linked_user_id) WHERE (linked_user_id IS NOT NULL)'),'Native63 current per-business uniqueness and indexed user lookup phase 2');

SELECT * FROM finish();
ROLLBACK;
