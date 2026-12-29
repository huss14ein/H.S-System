-- TEST ONLY. Defense in depth for approved-user RPCs over REST or GraphQL.
-- Apply at final release AFTER approved-principal boundary and all app RPC migrations.
-- Existing routine bodies, defaults, named arguments, return signatures, ownership,
-- and ownership/sharing checks are retained. Public routine OIDs stay intact;
-- the original implementation is copied to a private schema.
begin;
create or replace function finova_security.assert_approved_rpc_caller() returns void
language plpgsql stable security definer set search_path='' as $$
declare j jsonb:=auth.jwt();r text:=j->>'role';
begin
 if r='authenticated' then
  if not public.finova_approved_session() then raise insufficient_privilege using message='Approved current session required';end if;
  return;
 end if;
 -- Explicitly authorized server jobs retain service role behavior. A direct privileged
 -- database session may do migration/maintenance; a Data API user cannot become it.
 if r='service_role' or (coalesce(r,'')='' and auth.uid() is null and session_user in('postgres','supabase_admin')) then return;end if;
 raise insufficient_privilege using message='Authorized RPC caller required';
end$$;
revoke all on function finova_security.assert_approved_rpc_caller() from public,anon,authenticated,service_role;
create table finova_security.guarded_rpc_inventory(
 original_signature text primary key, original_schema text not null, original_name text not null,
 result_type text not null,input_arguments text not null,was_service_executable boolean not null,
 protected_at timestamptz not null default now());
alter table finova_security.guarded_rpc_inventory enable row level security;
revoke all on finova_security.guarded_rpc_inventory from public,anon,authenticated,service_role;
do $$
declare r record;arg_list text;call_sql text;body text;volatility text;original_sql text;original_prefix text;
begin
 -- Snapshot the catalog for the user-executable SECURITY DEFINER surfaces. Helpers that
 -- already enforce current identity/approval must stay in place for policy evaluation.
 for r in
  select p.oid,n.nspname,p.proname,p.pronargs,p.proargmodes,p.proretset,p.prorettype,p.provolatile,p.proowner,
   pg_get_function_identity_arguments(p.oid) identity_args,pg_get_function_arguments(p.oid) args,pg_get_function_result(p.oid) result_type,
   has_function_privilege('service_role',p.oid,'execute') service_executable
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.prosecdef and p.prokind='f' and has_function_privilege('authenticated',p.oid,'execute')
  and p.proname not in('ensure_own_user_profile','is_admin_user','approve_signup_user','reject_signup_user','finova_session_identity_allowed','finova_approved_session','read_finova_approved_access','finova_approval_pre_request','read_finova_auth_boundary','finova_provider_session_allowed','finova_provider_pre_request')
 loop
  if r.prorettype='trigger'::regtype then
    execute format('revoke all on function public.%I(%s) from public,anon,authenticated,service_role',r.proname,r.identity_args);
    continue;
  end if;
  if pg_get_userbyid(r.proowner)<>current_user then raise exception 'Guard migration requires ownership review for routine %',r.proname;end if;
  if r.proargmodes is not null and exists(select 1 from unnest(r.proargmodes) m where m not in('i','t')) then raise exception 'Unsupported RPC argument modes require individual review: %',r.proname;end if;
  if exists(select 1 from pg_proc pr join pg_namespace s on s.oid=pr.pronamespace where s.nspname='finova_security' and pr.proname=r.proname and pg_get_function_identity_arguments(pr.oid)=r.identity_args) then raise exception 'Existing protected routine requires explicit migration review';end if;
  -- Existing explicit grants to special integration actors must be addressed deliberately, not lost.
  if exists(select 1 from pg_proc pr cross join lateral aclexplode(coalesce(pr.proacl,acldefault('f',pr.proowner))) a
    where pr.oid=r.oid and a.grantee<>0 and pg_get_userbyid(a.grantee) not in('postgres','supabase_admin','anon','authenticated','service_role')) then
    raise exception 'Special RPC grantee requires explicit review: %',r.proname;
  end if;
  select coalesce(string_agg('$'||i,',' order by i),'') into arg_list from generate_series(1,r.pronargs) i;
  call_sql:=format('finova_security.%I(%s)',r.proname,arg_list);
  if r.proretset then body:='begin perform finova_security.assert_approved_rpc_caller(); return query select * from '||call_sql||'; end';
  elsif r.prorettype='void'::regtype then body:='begin perform finova_security.assert_approved_rpc_caller(); perform '||call_sql||'; return; end';
  else body:='begin perform finova_security.assert_approved_rpc_caller(); return '||call_sql||'; end';
  end if;
  volatility:=case when r.provolatile='s' then 'stable' else 'volatile' end;
  -- Copy the body rather than moving the original OID: existing policies, views,
  -- generated expressions and SQL-standard routines can depend on the public OID.
  -- Preserve those dependencies so every caller still reaches the guarded wrapper.
  original_sql:=pg_get_functiondef(r.oid);
  original_prefix:=format('CREATE OR REPLACE FUNCTION public.%I(',r.proname);
  if left(original_sql,length(original_prefix))<>original_prefix then raise exception 'Unexpected routine definition prefix: %',r.proname;end if;
  execute format('CREATE FUNCTION finova_security.%I(',r.proname)||substring(original_sql from length(original_prefix)+1);
  execute format('revoke all on function finova_security.%I(%s) from public,anon,authenticated,service_role',r.proname,r.identity_args);
  execute format('create or replace function public.%I(%s) returns %s language plpgsql %s security definer set search_path=%L as %L',
   r.proname,r.args,r.result_type,volatility,'',body);
  execute format('revoke all on function public.%I(%s) from public,anon,authenticated,service_role',r.proname,r.identity_args);
  execute format('grant execute on function public.%I(%s) to authenticated',r.proname,r.identity_args);
  if r.service_executable then execute format('grant execute on function public.%I(%s) to service_role',r.proname,r.identity_args);end if;
  insert into finova_security.guarded_rpc_inventory(original_signature,original_schema,original_name,result_type,input_arguments,was_service_executable)
  values(format('public.%I(%s)',r.proname,r.identity_args),r.nspname,r.proname,r.result_type,r.args,r.service_executable);
 end loop;
end$$;
notify pgrst,'reload schema';
commit;
