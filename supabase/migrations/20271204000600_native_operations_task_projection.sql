begin;

-- The helper inherits the same caller RLS policy membership. Callers cannot
-- assume its role, which owns only the bounded reader and no source table.
-- A source-first database reset can retain cluster roles. Only reuse a
-- pristine projection role with no other access or surviving owned objects.
do $role$
declare reader pg_roles;
begin
  select * into reader from pg_roles where rolname='paige_operations_task_projection';
  if not found then
    create role paige_operations_task_projection nologin nosuperuser nocreatedb nocreaterole noreplication nobypassrls inherit;
  elsif reader.rolcanlogin or reader.rolsuper or reader.rolcreatedb or reader.rolcreaterole or reader.rolreplication
    or reader.rolbypassrls or not reader.rolinherit
    or exists (select 1 from pg_shdepend where refclassid='pg_authid'::regclass and refobjid=reader.oid)
    or exists (select 1 from pg_auth_members
      where (roleid=reader.oid and (set_option or inherit_option or (admin_option and member<>current_user::regrole)))
         or (member=reader.oid and (roleid<>'authenticated'::regrole or admin_option or set_option or not inherit_option))) then
    raise exception 'OPERATIONS_TASK_PROJECTION_ROLE_UNSAFE';
  end if;
end $role$;
grant authenticated to paige_operations_task_projection with admin false, inherit true, set false;

create schema paige_operations_read;
revoke all on schema paige_operations_read from public;
grant usage on schema paige_operations_read to authenticated;
grant usage, create on schema paige_operations_read to paige_operations_task_projection;
grant select (id,tenant_id,user_id,title,description,status,due_date,updated_at,created_at,deal_id,biz_id,metadata)
  on public.tasks to paige_operations_task_projection;

create function paige_operations_read.crm_work(
 p_expected_actor_id uuid,p_expected_tenant_id uuid,p_task_id uuid
) returns jsonb language plpgsql security definer set search_path='' set row_security=on as $$
declare v_actor uuid:=auth.uid();v_tenant uuid;v_rows jsonb;
begin
 if v_actor is null or v_actor is distinct from p_expected_actor_id or p_expected_tenant_id is null then
   raise exception 'OPERATIONS_WORK_SCOPE_CHANGED' using errcode='42501'; end if;
 perform 1 from public.profiles where user_id=v_actor for update;
 if not found then raise exception 'OPERATIONS_WORK_SCOPE_CHANGED' using errcode='42501'; end if;
 v_tenant:=public.current_user_tenant_id();
 if v_tenant is distinct from p_expected_tenant_id or not public.is_tenant_member(v_tenant) then
   raise exception 'OPERATIONS_WORK_SCOPE_CHANGED' using errcode='42501'; end if;
 if not exists(select 1 from public.tenants t where t.id=v_tenant and t.account_type::text='standalone' and t.parent_tenant_id is null) then
   raise exception 'OPERATIONS_SOLO_UNAVAILABLE' using errcode='42501'; end if;
 select coalesce(jsonb_agg(jsonb_build_object(
   'id',r.id,'tenant_id',r.tenant_id,'user_id',r.user_id,'title',r.title,'description',r.description,
   'status',r.status,'due_date',r.due_date,'updated_at',r.updated_at,'created_at',r.created_at,
   'deal_id',r.deal_id,'biz_id',r.biz_id,
   'recorded_priority',case when r.metadata->>'priority' in ('P0','P1','P2','P3','low','normal','high','urgent') then r.metadata->>'priority' else null end,
   'estimated_minutes',case when jsonb_typeof(r.metadata->'estimated_minutes')='number' then
      case when (r.metadata->>'estimated_minutes') ~ '^[0-9]{1,10}$' then
        case when (r.metadata->>'estimated_minutes')::numeric<=2147483647 then (r.metadata->>'estimated_minutes')::integer else null end
      else null end else null end
 ) order by r.due_date nulls last,r.id),'[]'::jsonb) into v_rows
 from (select t.id,t.tenant_id,t.user_id,t.title,t.description,t.status,t.due_date,t.updated_at,
   t.created_at,t.deal_id,t.biz_id,t.metadata from public.tasks t where t.tenant_id=v_tenant and (p_task_id is null or t.id=p_task_id) and (
   public.is_tenant_admin(v_tenant) or t.user_id=v_actor or exists(
    select 1 from public.clients c where c.tenant_id=v_tenant and c.linked_user_id=t.user_id and c.assigned_coach_user_id=v_actor
   )) order by t.due_date nulls last,t.id limit 201) r;
 return jsonb_build_object('ok',true,'actor_id',v_actor,'tenant_id',v_tenant,
   'has_more',jsonb_array_length(v_rows)>200,'tasks',(
    select coalesce(jsonb_agg(e.value order by e.ordinality),'[]'::jsonb)
    from jsonb_array_elements(v_rows) with ordinality e where e.ordinality<=200));
end; $$;
revoke all on function paige_operations_read.crm_work(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function paige_operations_read.crm_work(uuid,uuid,uuid) to authenticated;

-- PostgreSQL 16 gives a non-superuser creator ADMIN on the new role, but
-- ownership transfer also requires SET. Grant only that option until transfer.
do $owner$
declare temporary_set boolean := not pg_has_role(current_user,'paige_operations_task_projection','SET');
begin
  if temporary_set then
    execute format('grant paige_operations_task_projection to %I with inherit false, set true',current_user);
  end if;
  alter function paige_operations_read.crm_work(uuid,uuid,uuid) owner to paige_operations_task_projection;
  if temporary_set then
    execute format('revoke set option for paige_operations_task_projection from %I',current_user);
    if pg_has_role(current_user,'paige_operations_task_projection','SET') then
      raise exception 'OPERATIONS_TASK_PROJECTION_TEMPORARY_SET_RETAINED';
    end if;
  end if;
end $owner$;
revoke create on schema paige_operations_read from paige_operations_task_projection;
do $acl$
begin
  if exists (select 1 from pg_proc f
       cross join lateral aclexplode(coalesce(f.proacl,acldefault('f',f.proowner))) a
       where f.oid='paige_operations_read.crm_work(uuid,uuid,uuid)'::regprocedure
       and (a.grantee not in (f.proowner,'authenticated'::regrole)
         or (a.grantee='authenticated'::regrole and a.is_grantable))) then
    raise exception 'OPERATIONS_TASK_PROJECTION_ACL_UNSAFE';
  end if;
end $acl$;

-- Preserve both existing public RPC identities, ACLs and invoker semantics.
create or replace function public.operations_crm_work_read(
 p_expected_actor_id uuid,p_expected_tenant_id uuid,p_task_id uuid
) returns jsonb language plpgsql security invoker set search_path='' as $$
begin
 return paige_operations_read.crm_work(p_expected_actor_id,p_expected_tenant_id,p_task_id);
end; $$;

notify pgrst, 'reload schema';
commit;
