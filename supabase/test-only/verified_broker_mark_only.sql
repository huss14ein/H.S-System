-- Test-only schema: current valuation evidence where external capital is unavailable.
begin;
create table public.verified_broker_mark_only(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 currency text not null check(currency in ('SAR','USD')),as_of_date date not null,exact_cutoff_at timestamptz not null,
 market_value numeric not null check(market_value>=0 and market_value<=1000000000),
 total_cash numeric not null check(total_cash>=-1000000000 and total_cash<=1000000000),
 net_assets numeric not null check(net_assets=market_value+total_cash),
 buying_power numeric check(buying_power>=0 and buying_power<=1000000000),
 mark_source text not null check(mark_source in ('owner_confirmed','official_statement_verified')),
 mark_hash text not null check(mark_hash ~ '^[a-f0-9]{64}$'),source_scope text not null check(source_scope='same_cutoff_exclusive_account_mark_without_capital'),
 created_at timestamptz not null default now(),unique(user_id,portfolio_id,mark_hash),unique(user_id,portfolio_id,exact_cutoff_at)
);
alter table public.verified_broker_mark_only enable row level security;
revoke all on public.verified_broker_mark_only from public,anon,authenticated,service_role;
grant select on public.verified_broker_mark_only to authenticated;
create policy own_broker_mark_only on public.verified_broker_mark_only for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=verified_broker_mark_only.account_id and p.id=verified_broker_mark_only.portfolio_id and a.user_id=(select auth.uid()) and p.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null));
create function public.immutable_broker_mark_only() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Immutable dated mark evidence';end;$$;
create trigger immutable_broker_mark_only before update or delete on public.verified_broker_mark_only for each row execute function public.immutable_broker_mark_only();
revoke all on function public.immutable_broker_mark_only() from public,anon,authenticated,service_role;
create function public.mark_only_financial_fingerprint(p_uid uuid) returns text language sql stable security definer set search_path='' as $$
 select encode(sha256(convert_to(jsonb_build_object(
 'accounts',(select jsonb_agg(to_jsonb(x) order by x.id) from public.accounts x where x.user_id=p_uid),
 'portfolios',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_portfolios x where x.user_id=p_uid),
 'trades',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_transactions x where x.user_id=p_uid),
 'bank',(select jsonb_agg(to_jsonb(x) order by x.id) from public.transactions x where x.user_id=p_uid),
 'holdings',(select jsonb_agg(to_jsonb(x) order by x.id) from public.holdings x where x.user_id=p_uid),
 'lots',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_cost_lots x where x.user_id=p_uid),
 'valuation',(select jsonb_agg(to_jsonb(x) order by x.id) from public.broker_statement_snapshots x where x.user_id=p_uid)
 )::text,'UTF8')),'hex')
$$;
revoke all on function public.mark_only_financial_fingerprint(uuid) from public,anon,authenticated,service_role;
create function public.record_verified_broker_mark_only(p jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); aid uuid;pid uuid;rid uuid;d date;cut timestamptz;c text; market numeric;cash numeric;nav numeric;bp numeric;s text;h text;a public.accounts%rowtype;prior public.verified_broker_mark_only%rowtype;before_hash text;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required';end if;
 if jsonb_typeof(p) is distinct from 'object' or exists(select 1 from jsonb_object_keys(p) as k where k not in ('id','account_id','portfolio_id','currency','as_of_date','exact_cutoff_at','market_value','total_cash','net_assets','buying_power','mark_source','mark_hash','same_cutoff','exclusive_account','capital_unavailable')) then raise exception 'Sanitized mark only';end if;
 if p->'same_cutoff' is distinct from 'true'::jsonb or p->'exclusive_account' is distinct from 'true'::jsonb or p->'capital_unavailable' is distinct from 'true'::jsonb then raise exception 'Exact same-cutoff exclusive mark; no verified capital asserted';end if;
 if exists(select 1 from unnest(array['market_value','total_cash','net_assets']) k where jsonb_typeof(p->k) is distinct from 'string' or p->>k !~ '^-?[0-9]{1,10}(\.[0-9]{1,8})?$') or (p->'buying_power' is not null and p->'buying_power'<>'null'::jsonb and (jsonb_typeof(p->'buying_power') is distinct from 'string' or p->>'buying_power' !~ '^[0-9]{1,10}(\.[0-9]{1,8})?$')) then raise exception 'Exact finite decimal strings required';end if;
 aid:=(p->>'account_id')::uuid;pid:=(p->>'portfolio_id')::uuid;rid:=(p->>'id')::uuid;c:=p->>'currency';d:=(p->>'as_of_date')::date;cut:=(p->>'exact_cutoff_at')::timestamptz;market:=(p->>'market_value')::numeric;cash:=(p->>'total_cash')::numeric;nav:=(p->>'net_assets')::numeric;bp:=(p->>'buying_power')::numeric;s:=p->>'mark_source';h:=p->>'mark_hash';
 if rid is null or c is null or c not in ('SAR','USD') or d is null or cut is null or cut>now() or (timezone('Asia/Riyadh',cut))::date<>d or s is null or s not in ('owner_confirmed','official_statement_verified') or h is null or h !~ '^[a-f0-9]{64}$' or market<0 or nav is distinct from market+cash or abs(cash)>1000000000 or market>1000000000 or bp<0 or bp>1000000000 then raise exception 'Invalid exact mark or cutoff';end if;
 select * into a from public.accounts where id=aid and user_id=uid for update;
 if not found or a.type is distinct from 'Investment' or nullif(trim(coalesce(a.owner,'')),'') is not null or (a.currency is not null and a.currency<>c) then raise exception 'Owned investment currency scope required';end if;
 -- NULL account currency is never inferred or written. A single declared portfolio matching the independently supplied mark currency is an admissible evidence scope.
 if (select count(*) from public.investment_portfolios where user_id=uid and account_id=aid)<>1 or not exists(select 1 from public.investment_portfolios where id=pid and user_id=uid and account_id=aid and currency=c and nullif(trim(coalesce(owner,'')),'') is null) then raise exception 'Exclusive declared portfolio currency required';end if;
 select * into prior from public.verified_broker_mark_only where user_id=uid and (id=rid or (portfolio_id=pid and (mark_hash=h or exact_cutoff_at=cut)));
 if found then
  if prior.account_id<>aid or prior.portfolio_id<>pid or prior.currency<>c or prior.as_of_date<>d or prior.exact_cutoff_at<>cut or prior.market_value<>market or prior.total_cash<>cash or prior.net_assets<>nav or prior.buying_power is distinct from bp or prior.mark_source<>s or prior.mark_hash<>h then raise exception 'Conflicting dated mark evidence';end if;
  return jsonb_build_object('ok',true,'id',prior.id,'already_saved',true,'capital_status','unavailable','cash_delta','0','capital_delta','0','ledger_mutated',false);
 end if;
 before_hash:=public.mark_only_financial_fingerprint(uid);
 insert into public.verified_broker_mark_only(id,user_id,account_id,portfolio_id,currency,as_of_date,exact_cutoff_at,market_value,total_cash,net_assets,buying_power,mark_source,mark_hash,source_scope)
 values(rid,uid,aid,pid,c,d,cut,market,cash,nav,bp,s,h,'same_cutoff_exclusive_account_mark_without_capital');
 if public.mark_only_financial_fingerprint(uid) is distinct from before_hash or (select to_jsonb(x) from public.accounts x where x.id=aid and x.user_id=uid) is distinct from to_jsonb(a) then raise exception 'Mark must not change account';end if;
 return jsonb_build_object('ok',true,'id',rid,'already_saved',false,'capital_status','unavailable','cash_delta','0','capital_delta','0','ledger_mutated',false);
end;$$;
revoke all on function public.record_verified_broker_mark_only(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.record_verified_broker_mark_only(jsonb) to authenticated;
create function public.read_verified_broker_mark_only() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',x.id,'account_id',x.account_id,'portfolio_id',x.portfolio_id,'currency',x.currency,'as_of_date',x.as_of_date,'exact_cutoff_at',x.exact_cutoff_at,'market_value',x.market_value::text,'total_cash',x.total_cash::text,'net_assets',x.net_assets::text,'buying_power',x.buying_power::text,'mark_source',x.mark_source,'capital_status','unavailable') order by x.exact_cutoff_at desc),'[]'::jsonb) from (select * from public.verified_broker_mark_only where user_id=(select auth.uid()) order by exact_cutoff_at desc limit 300) x
$$;
revoke all on function public.read_verified_broker_mark_only() from public,anon,authenticated,service_role;
grant execute on function public.read_verified_broker_mark_only() to authenticated;
commit;
