-- TEST ONLY: zero-source native fund tracking account. No deposit, order or financial posting.
create table public.finova_fund_tracking_reviews(
 id uuid primary key,user_id uuid not null references auth.users(id),custodian uuid not null references auth.users(id),
 manifest jsonb not null,digest text not null,created_at timestamptz not null default clock_timestamp(),check(custodian<>user_id));
create table public.finova_fund_tracking_confirmations(
 id uuid primary key references public.finova_fund_tracking_reviews(id),reviewer uuid not null references auth.users(id),digest text not null,created_at timestamptz not null default clock_timestamp());
create table public.finova_fund_tracking_commits(
 id uuid primary key references public.finova_fund_tracking_reviews(id),user_id uuid not null references auth.users(id),
 provider_identity_sha text not null,account_id uuid not null unique references public.accounts(id),portfolio_id uuid not null unique references public.investment_portfolios(id),
 opening_source jsonb not null,initial_account jsonb not null,initial_portfolio jsonb not null,created_at timestamptz not null default clock_timestamp(),unique(user_id,provider_identity_sha));
do $$declare t text;begin foreach t in array array['finova_fund_tracking_reviews','finova_fund_tracking_confirmations','finova_fund_tracking_commits'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated,service_role,finova_source_custodian,finova_source_reviewer',t);
 execute format('create trigger immutable_native_fund_tracking before update or delete on public.%I for each row execute function public.deny_exception_movement_mutation()',t);
 end loop;end$$;
create function public.finova_fund_tracking_validate(u uuid,m jsonb) returns void language plpgsql stable security definer set search_path='' as $$
declare a uuid;p uuid;d date;obs timestamptz;j jsonb;n text;
begin
 if not public.exception_owner(u) or jsonb_typeof(m) is distinct from 'object' or m->>'mode' is distinct from 'verified_zero_fund_tracking' or m->>'currency' not in('SAR','USD') or coalesce(m->>'provider_identity_sha','')!~'^[0-9a-f]{64}$'
 or nullif(trim(m->>'account_name'),'') is null or length(m->>'account_name')>100 or nullif(trim(m->>'portfolio_name'),'') is null or length(m->>'portfolio_name')>100
 or (m->'opening'->>'cash') is distinct from '0' or (m->'opening'->>'units') is distinct from '0' or (m->'opening'->>'carrying_basis') is distinct from '0'
 or (m->'opening'->>'pending_orders') is distinct from '0' or (m->'opening'->>'unsettled_cash') is distinct from '0'
 or jsonb_typeof(m->'documents') is distinct from 'array' or jsonb_array_length(m->'documents')<>2
 or m->'documents'->0->>'kind' is distinct from 'provider_account_identity' or m->'documents'->1->>'kind' is distinct from 'provider_zero_opening'
 or m->'opening'->>'document_sha' is distinct from m->'documents'->1->>'sha'
 or coalesce(m->'opening'->>'ordinal','')!~'^[1-9][0-9]*$'
 or coalesce(m->'opening'->>'observed_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$' then raise exception 'Independent provider account identity and zero opening source required';end if;
 a:=(m->>'account_id')::uuid;p:=(m->>'portfolio_id')::uuid;d:=(m->'opening'->>'date')::date;obs:=(m->'opening'->>'observed_at')::timestamptz;
 if a is null or p is null or a=p or d is null or obs is null or timezone('Asia/Riyadh',obs)::date<>d or obs>now() or d<timezone('Asia/Riyadh',now())::date-30 then raise exception 'Current bounded source observation and new tracking ids required';end if;
 if exists(select 1 from public.accounts where id=a or (user_id=u and lower(trim(name))=lower(trim(m->>'account_name')))) or exists(select 1 from public.investment_portfolios where id=p)
 or exists(select 1 from public.finova_fund_tracking_commits where user_id=u and provider_identity_sha=m->>'provider_identity_sha') then raise exception 'Existing source tracking account, identity or name requires reconciliation instead';end if;
end$$;
create function public.retain_finova_fund_tracking(p_id uuid,p_owner uuid,p_manifest jsonb,p_documents bytea[]) returns text language plpgsql security definer set search_path='' as $$declare u uuid:=auth.uid();h text;begin
 if current_setting('role',true)<>'finova_source_custodian' or u is null or u=p_owner then raise exception 'Independent source custodian required';end if;
 perform public.exception_economic_check_docs(p_manifest,p_documents);perform public.finova_fund_tracking_validate(p_owner,p_manifest);
 h:=encode(sha256(convert_to(p_manifest::text,'UTF8')),'hex');insert into public.finova_fund_tracking_reviews(id,user_id,custodian,manifest,digest) values(p_id,p_owner,u,p_manifest,h);return h;
end$$;
create function public.confirm_finova_fund_tracking(p_id uuid,p_digest text,p_documents bytea[]) returns void language plpgsql security definer set search_path='' as $$declare r public.finova_fund_tracking_reviews%rowtype;u uuid:=auth.uid();begin
 select * into r from public.finova_fund_tracking_reviews where id=p_id;
 if not found or current_setting('role',true)<>'finova_source_reviewer' or u is null or u in(r.user_id,r.custodian) or p_digest is distinct from r.digest then raise exception 'Independent source reviewer required';end if;
 perform public.exception_economic_check_docs(r.manifest,p_documents);perform public.finova_fund_tracking_validate(r.user_id,r.manifest);insert into public.finova_fund_tracking_confirmations(id,reviewer,digest) values(p_id,u,p_digest);
end$$;
create function public.create_my_finova_fund_tracking(p_id uuid,p_digest text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();r public.finova_fund_tracking_reviews%rowtype;m jsonb;a uuid;p uuid;ar jsonb;pr jsonb;
begin
 if not public.exception_owner(u) or p_confirmed is distinct from true then raise exception 'Explicit approved owner required';end if;
 perform pg_advisory_xact_lock(hashtextextended(u::text,0));
 lock table public.accounts,public.investment_portfolios,public.finova_fund_tracking_commits in share row exclusive mode;
 select * into r from public.finova_fund_tracking_reviews where id=p_id and user_id=u and digest=p_digest;
 if not found or not exists(select 1 from public.finova_fund_tracking_confirmations c where c.id=r.id and c.digest=r.digest and c.reviewer not in(r.user_id,r.custodian)) then raise exception 'Exact independent reviewed provider account required';end if;
 if exists(select 1 from public.finova_fund_tracking_commits where id=p_id and user_id=u) then return jsonb_build_object('status','already_created','financial_posting',false);end if;
 m:=r.manifest;perform public.finova_fund_tracking_validate(u,m);a:=(m->>'account_id')::uuid;p:=(m->>'portfolio_id')::uuid;
 insert into public.accounts(id,user_id,name,type,currency,owner,balance) values(a,u,m->>'account_name','Investment',m->>'currency',null,0);
 insert into public.investment_portfolios(id,user_id,account_id,name,currency,owner) values(p,u,a,m->>'portfolio_name',m->>'currency',null);
 select to_jsonb(x) into ar from public.accounts x where id=a and user_id=u and balance=0 and type='Investment' and currency=m->>'currency';
 select to_jsonb(x) into pr from public.investment_portfolios x where id=p and user_id=u and account_id=a and currency=m->>'currency';
 if ar is null or pr is null or not public.distribution_owner_portfolio(u,p) or exists(select 1 from public.investment_transactions where account_id=a or portfolio_id=p) or exists(select 1 from public.holdings where portfolio_id=p) or exists(select 1 from public.investment_cost_lots where portfolio_id=p) then raise exception 'Exact zero source tracking readback failed';end if;
 insert into public.finova_fund_tracking_commits(id,user_id,provider_identity_sha,account_id,portfolio_id,opening_source,initial_account,initial_portfolio) values(p_id,u,m->>'provider_identity_sha',a,p,m->'opening',ar,pr);
 return jsonb_build_object('status','created_verified_zero_tracking','account_id',a,'portfolio_id',p,'financial_posting',false,'provider_order_sent',false);
end$$;
create function public.read_my_finova_fund_tracking() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=auth.uid();out jsonb:='[]';r record;s text;begin
 if not public.exception_owner(u) then raise exception 'Owner-only fund tracking';end if;
 for r in select x.* from public.finova_fund_tracking_reviews x join public.finova_fund_tracking_confirmations c on c.id=x.id and c.digest=x.digest and c.reviewer not in(x.user_id,x.custodian) where x.user_id=u order by x.created_at desc loop
  if exists(select 1 from public.finova_fund_tracking_commits where id=r.id) then s:='created_verified_zero_tracking';
  else begin perform public.finova_fund_tracking_validate(u,r.manifest);s:='ready_verified_zero_tracking';exception when others then s:='held_verified_zero_tracking';end;end if;
  out:=out||jsonb_build_array(jsonb_build_object('id',r.id,'digest',r.digest,'status',s,'account_name',r.manifest->>'account_name','portfolio_name',r.manifest->>'portfolio_name','currency',r.manifest->>'currency','source_opening',r.manifest->'opening'->>'date','financial_posting',false,'provider_order_sent',false));
 end loop;return out;
end$$;
revoke all on function public.finova_fund_tracking_validate(uuid,jsonb),public.retain_finova_fund_tracking(uuid,uuid,jsonb,bytea[]),public.confirm_finova_fund_tracking(uuid,text,bytea[]),public.create_my_finova_fund_tracking(uuid,text,boolean),public.read_my_finova_fund_tracking() from public,anon,authenticated,service_role;
grant execute on function public.retain_finova_fund_tracking(uuid,uuid,jsonb,bytea[]) to finova_source_custodian;
grant execute on function public.confirm_finova_fund_tracking(uuid,text,bytea[]) to finova_source_reviewer;
grant execute on function public.create_my_finova_fund_tracking(uuid,text,boolean),public.read_my_finova_fund_tracking() to authenticated;
