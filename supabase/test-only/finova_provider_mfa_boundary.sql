-- TEST ONLY. Opt-in provider MFA with current session revocation validation.
-- Deployment must explicitly validate both Auth provider and API hook before enabling UI flag.
create function public.finova_provider_session_allowed() returns boolean
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();claims jsonb:=auth.jwt();sid uuid;needs_mfa boolean;
begin
 if u is null or claims->>'role' is distinct from 'authenticated' then return false;end if;
 if claims->>'session_id' is null or claims->>'session_id' !~ '^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$' then return false;end if;
 sid:=(claims->>'session_id')::uuid;
 if not exists(select 1 from auth.sessions s where s.id=sid and s.user_id=u and (s.not_after is null or s.not_after>now())) then return false;end if;
 select exists(select 1 from auth.mfa_factors f where f.user_id=u and f.status::text='verified') into needs_mfa;
 return (not needs_mfa or coalesce(claims->>'aal','aal1')='aal2') and coalesce(claims->>'aal','aal1') in ('aal1','aal2');
end$$;
revoke all on function public.finova_provider_session_allowed() from public,anon,authenticated,service_role;
grant execute on function public.finova_provider_session_allowed() to authenticated;
-- The pre-request hook applies to Data API RPCs too, including SECURITY DEFINER
-- source readers. Service-role jobs and genuinely anonymous public routes remain unchanged.
create function public.finova_provider_pre_request() returns void language plpgsql security invoker set search_path='' as $$
begin
 if current_user='authenticated' then
  if not coalesce(public.finova_provider_session_allowed(),false) then raise insufficient_privilege using message='Current provider session or authenticator verification required';end if;
 end if;
end$$;
revoke all on function public.finova_provider_pre_request() from public,anon,authenticated,service_role;
grant execute on function public.finova_provider_pre_request() to anon,authenticated,service_role;
create function public.read_finova_auth_boundary() returns boolean language sql stable security invoker set search_path='' as $$select public.finova_provider_session_allowed()$$;
revoke all on function public.read_finova_auth_boundary() from public,anon,authenticated,service_role;
grant execute on function public.read_finova_auth_boundary() to authenticated;
-- Do not override any prior pre-request configuration silently.
do $$declare p text;begin
 for p in select unnest(setconfig) from pg_db_role_setting where setrole='authenticator'::regrole loop
  if p like 'pgrst.db_pre_request=%' and p <> 'pgrst.db_pre_request=public.finova_provider_pre_request' then
   raise exception 'Existing API pre-request hook requires independent composition';
  end if;
 end loop;
end$$;
alter role authenticator set pgrst.db_pre_request to 'public.finova_provider_pre_request';
-- Restrictive RLS protects Realtime/GraphQL/storage paths, which bypass pre-request.
do $$declare t record;begin
 for t in select c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in('r','p') and c.relrowsecurity loop
  execute format('create policy finova_provider_session_boundary on public.%I as restrictive for all to authenticated using ((select public.finova_provider_session_allowed())) with check ((select public.finova_provider_session_allowed()))',t.relname);
 end loop;
 if to_regclass('storage.objects') is not null then
  execute 'create policy finova_provider_session_boundary on storage.objects as restrictive for all to authenticated using ((select public.finova_provider_session_allowed())) with check ((select public.finova_provider_session_allowed()))';
 end if;
end$$;
notify pgrst, 'reload config';
