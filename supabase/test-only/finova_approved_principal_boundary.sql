-- TEST ONLY release candidate, must be applied after application tables and provider MFA candidate.
-- Live configuration changes require the final release gate. No owner/profile status is altered here.
begin;
create schema if not exists finova_security;
revoke all on schema finova_security from public,anon,authenticated;
create table finova_security.installation_owner(singleton boolean primary key default true check(singleton),owner_id uuid not null,recorded_at timestamptz not null default now());
alter table finova_security.installation_owner enable row level security;
revoke all on table finova_security.installation_owner from public,anon,authenticated,service_role;
-- Existing installation: anchor the first authenticated user only if it is already an approved,
-- non-rejected admin. Never use "no live admin" as authorization. For new empty installs,
-- bootstrap an owner explicitly through the privileged provisioning workflow before migration.
do $$declare owner_ uuid;
begin
 select au.id into owner_ from auth.users au order by au.created_at asc nulls last,au.id limit 1;
 if owner_ is null or not exists(select 1 from public.users u where u.id=owner_ and lower(trim(u.role))='admin' and u.approved is true and coalesce(u.signup_rejected,false)=false) then
  raise exception 'Existing verified owner required; use explicit administrative recovery, never automatic promotion';
 end if;
 insert into finova_security.installation_owner(singleton,owner_id) values(true,owner_);
end$$;
create or replace function public.finova_session_identity_allowed() returns boolean
language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid();j jsonb:=auth.jwt();sid uuid;
begin
 if uid is null or j->>'role' is distinct from 'authenticated' or coalesce(j->>'session_id','') !~* '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$' then return false;end if;
 sid:=(j->>'session_id')::uuid;
 return exists(select 1 from auth.sessions s join auth.users au on au.id=s.user_id where s.id=sid and s.user_id=uid and (s.not_after is null or s.not_after>now()));
end$$;
create or replace function public.finova_approved_session() returns boolean
language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid();j jsonb:=auth.jwt();needs_mfa boolean;
begin
 if not public.finova_session_identity_allowed() then return false;end if;
 if not exists(select 1 from public.users u where u.id=uid and u.approved is true and coalesce(u.signup_rejected,false)=false and lower(trim(u.role)) in('admin','restricted','viewer','member','user')) then return false;end if;
 select exists(select 1 from auth.mfa_factors f where f.user_id=uid and f.status::text='verified') into needs_mfa;
 return (not needs_mfa or j->>'aal'='aal2') and coalesce(j->>'aal','aal1') in ('aal1','aal2');
end$$;
revoke all on function public.finova_session_identity_allowed(),public.finova_approved_session() from public,anon,authenticated,service_role;
grant execute on function public.finova_session_identity_allowed(),public.finova_approved_session() to authenticated;
create or replace function public.read_finova_approved_access() returns boolean
language sql stable security invoker set search_path='' as $$ select public.finova_approved_session() $$;
revoke all on function public.read_finova_approved_access() from public,anon,authenticated,service_role;
grant execute on function public.read_finova_approved_access() to authenticated;
create or replace function public.is_admin_user() returns boolean
language sql stable security definer set search_path='' as $$
 select public.finova_approved_session() and exists(select 1 from public.users u where u.id=auth.uid() and lower(trim(u.role))='admin')
$$;
revoke all on function public.is_admin_user() from public,anon,authenticated,service_role;
grant execute on function public.is_admin_user() to authenticated;
-- No signup, profile repair, password-reset or disappearing-admin fallback creates an administrator.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 insert into public.users(id,name,email,role,approved,signup_rejected)
 values(new.id,coalesce(new.raw_user_meta_data->>'full_name',''),coalesce(new.email,''),'Restricted',false,false)
 on conflict(id) do nothing;
 return new;
end$$;
revoke all on function public.handle_new_user() from public,anon,authenticated,service_role;
create or replace function public.ensure_own_user_profile() returns public.users
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();r public.users;an text;ae text;
begin
 if not public.finova_session_identity_allowed() then raise insufficient_privilege using message='Current verified identity session required';end if;
 select * into r from public.users where id=uid;
 if not found then
  select coalesce(a.raw_user_meta_data->>'full_name',''),coalesce(a.email,'') into an,ae from auth.users a where a.id=uid;
  if not found then raise insufficient_privilege using message='Current auth identity required';end if;
  insert into public.users(id,name,email,role,approved,signup_rejected) values(uid,an,ae,'Restricted',false,false) on conflict(id) do nothing;
  select * into r from public.users where id=uid;
 end if;
 return r;
end$$;
revoke all on function public.ensure_own_user_profile() from public,anon,authenticated,service_role;
grant execute on function public.ensure_own_user_profile() to authenticated;
-- Profile administration must flow through approved admin RPCs, not arbitrary direct row mutation.
create or replace function public.approve_signup_user(p_user_id uuid) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not public.is_admin_user() then raise insufficient_privilege using message='Approved administrator required';end if;
 if p_user_id is null or p_user_id=auth.uid() or not exists(select 1 from auth.users where id=p_user_id) then return false;end if;
 update public.users set approved=true,signup_rejected=false,role='Restricted'
 where id=p_user_id and (approved is not true or coalesce(signup_rejected,false)) 
 and not exists(select 1 from finova_security.installation_owner where owner_id=p_user_id);
 return found;
end$$;
create or replace function public.reject_signup_user(p_user_id uuid) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not public.is_admin_user() then raise insufficient_privilege using message='Approved administrator required';end if;
 if p_user_id is null or p_user_id=auth.uid() or exists(select 1 from finova_security.installation_owner where owner_id=p_user_id) then return false;end if;
 update public.users set approved=false,signup_rejected=true where id=p_user_id and lower(trim(role))<>'admin';
 return found;
end$$;
revoke all on function public.approve_signup_user(uuid),public.reject_signup_user(uuid) from public,anon,authenticated,service_role;
grant execute on function public.approve_signup_user(uuid),public.reject_signup_user(uuid) to authenticated;
alter table public.users enable row level security;
drop policy if exists users_admin_select_all on public.users;
drop policy if exists users_admin_update_approved on public.users;
drop policy if exists users_select_own on public.users;
create policy users_admin_select_all on public.users for select to authenticated using ((select public.is_admin_user()));
create policy users_select_own on public.users for select to authenticated using (id=(select auth.uid()) and (select public.finova_session_identity_allowed()));
revoke insert,update,delete,truncate,references,trigger on public.users from public,anon,authenticated;
revoke select on public.users from public,anon;
grant select on public.users to authenticated;
-- Clear explicit column-level mutation grants as well, should older installations contain any.
do $$declare v record;begin
 for v in select attname from pg_attribute where attrelid='public.users'::regclass and attnum>0 and not attisdropped loop
  execute format('revoke insert(%I),update(%I),references(%I) on public.users from public,anon,authenticated',v.attname,v.attname,v.attname);
  execute format('revoke select(%I) on public.users from public,anon',v.attname);
 end loop;
end$$;
-- Enforce approval and active session for direct data access, including Realtime/GraphQL/Storage.
-- Restrictive policies combine with existing per-row ownership and sharing policies; they never widen access.
do $$declare t record;begin
 for t in select c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in('r','p') and c.relrowsecurity and c.relname<>'users' loop
  execute format('drop policy if exists finova_approved_principal_boundary on public.%I',t.relname);
  execute format('create policy finova_approved_principal_boundary on public.%I as restrictive for all to authenticated using ((select public.finova_approved_session())) with check ((select public.finova_approved_session()))',t.relname);
  execute format('drop policy if exists finova_no_anonymous_financial_access on public.%I',t.relname);
  execute format('create policy finova_no_anonymous_financial_access on public.%I as restrictive for all to anon using (false) with check (false)',t.relname);
 end loop;
 if to_regclass('storage.objects') is not null then
  execute 'drop policy if exists finova_approved_principal_boundary on storage.objects';
  execute 'create policy finova_approved_principal_boundary on storage.objects as restrictive for all to authenticated using ((select public.finova_approved_session())) with check ((select public.finova_approved_session()))';
  execute 'drop policy if exists finova_no_anonymous_financial_access on storage.objects';
  execute 'create policy finova_no_anonymous_financial_access on storage.objects as restrictive for all to anon using (false) with check (false)';
 end if;
end$$;
-- Gate every PostgREST user request, including SECURITY DEFINER RPCs. A pending or rejected
-- identity can read only its own approval state; it cannot invoke financial APIs.
create or replace function public.finova_approval_pre_request() returns void
language plpgsql security invoker set search_path='' as $$
declare path text:=coalesce(current_setting('request.path',true),'');method text:=upper(coalesce(current_setting('request.method',true),''));
begin
 if current_user='anon' then raise insufficient_privilege using message='Sign in required';end if;
 if current_user<>'authenticated' then return;end if;
 if not public.finova_session_identity_allowed() then raise insufficient_privilege using message='Current verified identity session required';end if;
 if path='/rpc/ensure_own_user_profile' and method='POST' then return;end if;
 if path='/users' and method in('GET','HEAD') then return;end if;
 if not public.finova_approved_session() then raise insufficient_privilege using message='Approved current session required';end if;
end$$;
revoke all on function public.finova_approval_pre_request() from public,anon,authenticated,service_role;
grant execute on function public.finova_approval_pre_request() to anon,authenticated,service_role;
do $$declare v text;begin
 for v in select unnest(setconfig) from pg_db_role_setting where setrole='authenticator'::regrole loop
  if v like 'pgrst.db_pre_request=%' and v not in('pgrst.db_pre_request=public.finova_provider_pre_request','pgrst.db_pre_request=public.finova_approval_pre_request') then raise exception 'Existing pre-request hook requires deliberate composition';end if;
 end loop;
end$$;
alter role authenticator set pgrst.db_pre_request='public.finova_approval_pre_request';
-- Fixed search paths and remove direct calls to trigger-only functions.
do $$declare r record;begin
 for r in select p.oid::regprocedure signature,p.proname,p.prorettype from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname in('set_updated_at','apply_approved_transaction_to_category_id','apply_approved_transaction_to_category','reconciliation_adjustments_immutable','sync_budget_shared_transactions') loop
  execute format('alter function %s set search_path = %L',r.signature,'');
  if r.prorettype='trigger'::regtype then execute format('revoke all on function %s from public,anon,authenticated,service_role',r.signature);end if;
 end loop;
end$$;
notify pgrst,'reload config';
commit;
