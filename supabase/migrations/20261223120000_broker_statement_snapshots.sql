begin;
create table public.broker_statement_snapshots (
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 currency text not null check(currency in ('SAR','USD')),as_of_date date not null,exact_cutoff_at timestamptz,
 equities_value numeric not null check(equities_value>=0 and equities_value<=1000000000 and equities_value=round(equities_value,2)),
 broker_cash numeric not null check(abs(broker_cash)<=1000000000 and broker_cash=round(broker_cash,2)),
 gross_deposits numeric not null check(gross_deposits>=0 and gross_deposits<=1000000000 and gross_deposits=round(gross_deposits,2)),
 gross_withdrawals numeric not null check(gross_withdrawals>=0 and gross_withdrawals<=1000000000 and gross_withdrawals=round(gross_withdrawals,2)),
 mark_source text not null check(mark_source in ('owner_confirmed','official_statement_verified')),capital_source text not null check(capital_source='official_statement_verified'),
 mark_hash text not null check(mark_hash ~ '^[0-9a-f]{64}$'),capital_hash text not null check(capital_hash ~ '^[0-9a-f]{64}$'),
 created_at timestamptz not null default now(),supersedes_id uuid unique references public.broker_statement_snapshots(id),
 total_value numeric generated always as (equities_value+broker_cash) stored, net_capital numeric generated always as (gross_deposits-gross_withdrawals) stored,
 gain_loss numeric generated always as (equities_value+broker_cash-gross_deposits+gross_withdrawals) stored,
 roi_percent numeric generated always as (case when gross_deposits>gross_withdrawals then round((equities_value+broker_cash-gross_deposits+gross_withdrawals)*100/(gross_deposits-gross_withdrawals),2) else null end) stored,
 unique(user_id,portfolio_id,mark_hash)
);
alter table public.broker_statement_snapshots enable row level security;
revoke all on public.broker_statement_snapshots from public,anon,authenticated;
grant select on public.broker_statement_snapshots to authenticated;
create policy broker_snapshot_read on public.broker_statement_snapshots for select to authenticated using(user_id=(select auth.uid()));
create function public.record_broker_statement_snapshot(
 p_id uuid,p_account uuid,p_portfolio uuid,p_currency text,p_as_of date,p_exact_cutoff timestamptz,
 p_equities numeric,p_cash numeric,p_deposits numeric,p_withdrawals numeric,p_mark_source text,p_mark_hash text,p_capital_hash text,
 p_same_cutoff_verified boolean,p_exclusive_equities_verified boolean,p_capital_verified boolean,p_supersedes uuid
) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); d public.accounts%rowtype;j public.broker_statement_snapshots%rowtype;prev public.broker_statement_snapshots%rowtype;today date:=(timezone('Asia/Riyadh',now()))::date;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.'; end if;
 if p_id is null or p_currency is null or p_currency not in ('SAR','USD') or p_as_of is null or p_as_of>today or (p_exact_cutoff is not null and ((timezone('Asia/Riyadh',p_exact_cutoff))::date<>p_as_of or p_exact_cutoff>now()))
 or p_equities is null or p_cash is null or p_deposits is null or p_withdrawals is null
 or p_mark_source is null or p_mark_source not in ('owner_confirmed','official_statement_verified') or p_mark_hash is null or p_capital_hash is null or p_mark_hash !~ '^[0-9a-f]{64}$' or p_capital_hash !~ '^[0-9a-f]{64}$'
 or p_same_cutoff_verified is distinct from true or p_exclusive_equities_verified is distinct from true or p_capital_verified is distinct from true then raise exception 'Same-cutoff exclusive marks and verified capital evidence required.'; end if;
 select * into d from public.accounts where id=p_account and user_id=uid for update;
 if not found or d.type is distinct from 'Investment' or d.currency is distinct from p_currency or lower(trim(coalesce(d.owner,''))) not in ('','null','undefined') then raise exception 'Verified personal investment account required.'; end if;
 if not exists(select 1 from public.investment_portfolios p where p.id=p_portfolio and p.user_id=uid and p.account_id=d.id and p.currency in ('SAR','USD') and lower(trim(coalesce(p.owner,''))) in ('','null','undefined')) then raise exception 'Verified matching portfolio required.'; end if;
 if (select count(*) from public.investment_portfolios p where p.user_id=uid and p.account_id=d.id)<>1 then raise exception 'Account total cannot be attributed to multiple sleeves.'; end if;
 select * into j from public.broker_statement_snapshots where user_id=uid and (id=p_id or (portfolio_id=p_portfolio and mark_hash=p_mark_hash));
 if found then
 if j.account_id<>p_account or j.portfolio_id<>p_portfolio or j.currency<>p_currency or j.as_of_date<>p_as_of or j.exact_cutoff_at is distinct from p_exact_cutoff or j.equities_value<>p_equities or j.broker_cash<>p_cash or j.gross_deposits<>p_deposits or j.gross_withdrawals<>p_withdrawals or j.mark_source<>p_mark_source or j.capital_hash<>p_capital_hash or j.supersedes_id is distinct from p_supersedes then raise exception 'Conflicting snapshot evidence retry.'; end if;
 return jsonb_build_object('ok',true,'id',j.id,'already_saved',true,'cash_delta',0,'capital_delta',0);end if;
 if p_supersedes is not null then
 select * into prev from public.broker_statement_snapshots where id=p_supersedes and user_id=uid and account_id=d.id and portfolio_id=p_portfolio and as_of_date=p_as_of and exact_cutoff_at is not distinct from p_exact_cutoff for update;
 if not found or exists(select 1 from public.broker_statement_snapshots where supersedes_id=prev.id) then raise exception 'Correction must supersede active same-cutoff snapshot.'; end if;end if;
 if exists(select 1 from public.broker_statement_snapshots s where s.user_id=uid and s.portfolio_id=p_portfolio and s.as_of_date=p_as_of and (s.exact_cutoff_at is null or p_exact_cutoff is null or s.exact_cutoff_at=p_exact_cutoff) and (p_supersedes is null or s.id<>p_supersedes) and not exists(select 1 from public.broker_statement_snapshots n where n.supersedes_id=s.id)) then raise exception 'Conflicting same-cutoff snapshot requires audited supersession.'; end if;
 insert into public.broker_statement_snapshots(id,user_id,account_id,portfolio_id,currency,as_of_date,exact_cutoff_at,equities_value,broker_cash,gross_deposits,gross_withdrawals,mark_source,capital_source,mark_hash,capital_hash,supersedes_id)
 values(p_id,uid,p_account,p_portfolio,p_currency,p_as_of,p_exact_cutoff,p_equities,p_cash,p_deposits,p_withdrawals,p_mark_source,'official_statement_verified',p_mark_hash,p_capital_hash,p_supersedes);
 return jsonb_build_object('ok',true,'id',p_id,'already_saved',false,'cash_delta',0,'capital_delta',0);
end;
$$;
revoke execute on function public.record_broker_statement_snapshot(uuid,uuid,uuid,text,date,timestamptz,numeric,numeric,numeric,numeric,text,text,text,boolean,boolean,boolean,uuid) from public,anon,authenticated;
grant execute on function public.record_broker_statement_snapshot(uuid,uuid,uuid,text,date,timestamptz,numeric,numeric,numeric,numeric,text,text,text,boolean,boolean,boolean,uuid) to authenticated;
commit;
