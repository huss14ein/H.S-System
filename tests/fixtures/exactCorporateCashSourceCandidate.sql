begin;
-- Test-only. Source-labelled historical cash only. No share disposition, FIFO,
-- net P/L, ROI, cash posting, synthetic adjustment or corporate action.
create table public.exact_corporate_cash_source_evidence(
 id uuid primary key,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),symbol text not null,
 anchor_id uuid not null references public.reconciliation_adjustments(id),expected_cash numeric not null,statement_hash text not null check(statement_hash~'^[a-f0-9]{64}$'),
 owner_zero_confirmed_date date not null,owner_confirmation_hash text not null check(owner_confirmation_hash~'^[a-f0-9]{64}$'),expected_versions jsonb not null,original_rows jsonb not null,
 source_events jsonb not null,unmatched_legacy_ids jsonb not null,source_summary jsonb not null,created_at timestamptz not null default now(),unique(user_id,portfolio_id,symbol));
create table public.exact_corporate_cash_source_revocations(commit_id uuid primary key references public.exact_corporate_cash_source_evidence(id),user_id uuid not null references auth.users(id),reason text not null check(length(trim(reason)) between 8 and 500),created_at timestamptz default now() not null);
alter table public.exact_corporate_cash_source_evidence enable row level security;
alter table public.exact_corporate_cash_source_revocations enable row level security;
revoke all on public.exact_corporate_cash_source_evidence,public.exact_corporate_cash_source_revocations from public,anon,authenticated,service_role;
grant select on public.exact_corporate_cash_source_evidence,public.exact_corporate_cash_source_revocations to authenticated;
create policy corporate_cash_source_owner on public.exact_corporate_cash_source_evidence for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=exact_corporate_cash_source_evidence.account_id and p.id=exact_corporate_cash_source_evidence.portfolio_id and a.user_id=(select auth.uid()) and p.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null));
create policy corporate_cash_revocation_owner on public.exact_corporate_cash_source_revocations for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_corporate_cash_source_evidence c where c.id=commit_id and c.user_id=(select auth.uid())));
create trigger immutable_corporate_cash_source before update or delete on public.exact_corporate_cash_source_evidence for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_corporate_cash_revocation before update or delete on public.exact_corporate_cash_source_revocations for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.preview_corporate_cash_source(p_events jsonb) returns jsonb language plpgsql immutable security invoker set search_path='' as $$
declare e jsonb; h text; hashes text[]:='{}'; seq int; last_seq int:=0;last_date date;d date;kind text; amount numeric;before_balance numeric;after_balance numeric;trade_debits numeric:=0;trade_credits numeric:=0;reversal_debits numeric:=0;trades int:=0;reversals int:=0;
begin
 if jsonb_typeof(p_events) is distinct from 'array' or jsonb_array_length(p_events)<2 then raise exception 'Complete labelled source cash required.';end if;
 for e in select value from jsonb_array_elements(p_events) loop
  if jsonb_typeof(e) is distinct from 'object' or exists(select 1 from jsonb_object_keys(e) k where k not in ('source_hash','sequence','source_date','source_time','kind','signed_sar','opening_sar','closing_sar','quantity','price_usd','legacy_id')) then raise exception 'Sanitized explicit source fields required.';end if;
  h:=e->>'source_hash';kind:=e->>'kind';d:=(e->>'source_date')::date;seq:=(e->>'sequence')::int;
  if h is null or h!~'^[a-f0-9]{64}$' or h=any(hashes) or d is null or seq is null or seq<=last_seq or d<last_date or e->>'source_time' is null or (e->>'source_time')::time is null or jsonb_typeof(e->'signed_sar') is distinct from 'string' or jsonb_typeof(e->'opening_sar') is distinct from 'string' or jsonb_typeof(e->'closing_sar') is distinct from 'string' or e->>'signed_sar'!~'^-?\d{1,18}(\.\d{1,18})?$' or e->>'opening_sar'!~'^-?\d{1,18}(\.\d{1,18})?$' or e->>'closing_sar'!~'^-?\d{1,18}(\.\d{1,18})?$' then raise exception 'Explicit unique chronological source cash decimals required.';end if;
  hashes:=array_append(hashes,h);last_seq:=seq;last_date:=d;amount:=(e->>'signed_sar')::numeric;before_balance:=(e->>'opening_sar')::numeric;after_balance:=(e->>'closing_sar')::numeric;
  if before_balance+amount<>after_balance or amount=0 then raise exception 'Statement row cash continuity required.';end if;
  if kind in ('buy','sell') then
   if e->>'legacy_id' is null or jsonb_typeof(e->'quantity') is distinct from 'string' or jsonb_typeof(e->'price_usd') is distinct from 'string' or e->>'quantity'!~'^\d{1,18}(\.\d{1,18})?$' or e->>'price_usd'!~'^\d{1,18}(\.\d{1,18})?$' or (e->>'quantity')::numeric<=0 or (e->>'price_usd')::numeric<=0 or (kind='buy' and amount>=0) or (kind='sell' and amount<=0) then raise exception 'Explicit raw source trade facts and signed cash required.';end if;
   trades:=trades+1;if kind='buy' then trade_debits:=trade_debits-amount;else trade_credits:=trade_credits+amount;end if;
  elsif kind='corporate_reversal_cash' then
   if amount>=0 or e ? 'quantity' or e ? 'price_usd' or e ? 'legacy_id' then raise exception 'Corporate reversal debit is cash only; no inferred quantity or trade identity.';end if;
   reversals:=reversals+1;reversal_debits:=reversal_debits-amount;
  else raise exception 'Unclassified source event; no attribution inference.';end if;
 end loop;
 if trades=0 or reversals=0 then raise exception 'Explicit trade cash and corporate reversal source required.';end if;
 return jsonb_build_object('currency','SAR','raw_trade_count',trades,'reversal_count',reversals,'source_buy_debits_sar',trade_debits::text,'source_sell_credits_sar',trade_credits::text,'source_reversal_debits_sar',reversal_debits::text,'source_net_cash_sar',(trade_credits-trade_debits-reversal_debits)::text,'source_through',last_date,'source_only',true,'current_holdings_zero_owner_confirmed',true,'fifo','unavailable','net_realized','unavailable','roi','unavailable');
end;$$;
revoke execute on function public.preview_corporate_cash_source(jsonb) from public,anon,authenticated,service_role;
create function public.evaluate_corporate_cash_source(p jsonb,p_write boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();idv uuid:=(p->>'id')::uuid;aid uuid:=(p->>'account_id')::uuid;pid uuid:=(p->>'portfolio_id')::uuid;anchor uuid:=(p->>'anchor_id')::uuid;sym text:=p->>'symbol';cash numeric:=(p->>'expected_cash')::numeric;today date:=(timezone('Asia/Riyadh',now()))::date; original jsonb;versions jsonb;summary jsonb;unmatched jsonb;e jsonb;leg record;seen uuid[]:='{}';lid uuid;j public.exact_corporate_cash_source_evidence%rowtype;before_fin jsonb;after_fin jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if idv is null or aid is null or pid is null or anchor is null or sym is null or sym!~'^[A-Z][A-Z0-9.\-]{0,19}$' or p->>'statement_hash' is null or p->>'statement_hash'!~'^[a-f0-9]{64}$' or p->>'owner_confirmation_hash' is null or p->>'owner_confirmation_hash'!~'^[a-f0-9]{64}$' or p->>'owner_zero_confirmed_date' is null or (p->>'owner_zero_confirmed_date')::date<>today or p->>'completeness' is distinct from 'reviewed_all_statement_symbol_labelled_cash' or jsonb_typeof(p->'expected_cash') is distinct from 'string' or cash is null or cash::text in('NaN','Infinity','-Infinity') or jsonb_typeof(p->'expected_versions') is distinct from 'object' or jsonb_typeof(p->'unmatched_legacy_ids') is distinct from 'array' then raise exception 'Explicit source completeness and current owner zero confirmation required.';end if;
 perform 1 from public.accounts where id=aid and user_id=uid and type='Investment' and currency='SAR' and balance=cash and nullif(trim(coalesce(owner,'')),'') is null for update;if not found then raise exception 'Owned matched SAR broker required.';end if;
 perform 1 from public.investment_portfolios where id=pid and account_id=aid and user_id=uid and currency='USD' and nullif(trim(coalesce(owner,'')),'') is null for update;if not found then raise exception 'Owned USD book portfolio required.';end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=aid and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independent cash anchor required.';end if;
 if not exists(select 1 from public.holdings where user_id=uid and portfolio_id=pid and symbol=sym and quantity=0) or (select count(*) from public.holdings where user_id=uid and portfolio_id=pid and symbol=sym)<>1 then raise exception 'Current zero holding must match.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in ('buy','sell') order by id for share;
 select jsonb_object_agg(t.id::text,t.updated_at),jsonb_agg(to_jsonb(t) order by t.id) into versions,original from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in('buy','sell');
 if versions is null or versions is distinct from p->'expected_versions' then raise exception 'Complete source ledger versions changed.';end if;
 summary:=public.preview_corporate_cash_source(p->'events');
 if (summary->>'source_through')::date>today then raise exception 'Future source not allowed.';end if;
 for e in select value from jsonb_array_elements(p->'events') where value->>'kind' in('buy','sell') loop
  lid:=(e->>'legacy_id')::uuid;
  select * into leg from public.investment_transactions t where id=lid and user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell');
  if not found or lid=any(seen) or leg.currency is distinct from 'USD' or leg.date is distinct from e->>'source_date' or leg.type is distinct from e->>'kind' or leg.quantity is distinct from (e->>'quantity')::numeric then raise exception 'Raw source trade identity not proven.';end if;
  if (select count(*) from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.date=leg.date and t.type=leg.type and t.quantity=leg.quantity)<>1 or (select count(*) from jsonb_array_elements(p->'events') f where f->>'source_date'=leg.date and f->>'kind'=leg.type and (f->>'quantity')::numeric=leg.quantity)<>1 then raise exception 'Ambiguous raw source trade identity.';end if;
  seen:=array_append(seen,lid);
 end loop;
 select coalesce(jsonb_agg(t.id::text order by t.id),'[]'::jsonb) into unmatched from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=pid and t.symbol=sym and t.type in('buy','sell') and not t.id=any(seen);
 if unmatched is distinct from p->'unmatched_legacy_ids' then raise exception 'Unmatched historical rows must be explicitly acknowledged.';end if;
 summary:=summary||jsonb_build_object('unmatched_legacy_count',jsonb_array_length(unmatched),'owner_zero_confirmed_date',today,'ledger_mutated',false,'financial_fingerprint_unchanged',true);
 select * into j from public.exact_corporate_cash_source_evidence where id=idv and user_id=uid;
 if found then
  if j.account_id<>aid or j.portfolio_id<>pid or j.symbol<>sym or j.source_events is distinct from p->'events' or j.statement_hash<>p->>'statement_hash' or j.original_rows is distinct from original or j.anchor_id<>anchor or j.expected_cash<>cash or j.owner_zero_confirmed_date<>today or j.owner_confirmation_hash<>p->>'owner_confirmation_hash' or exists(select 1 from public.exact_corporate_cash_source_revocations r where r.commit_id=j.id) then raise exception 'Conflicting, stale or revoked source evidence.';end if;
  return summary||jsonb_build_object('ok',true,'id',idv,'symbol',sym,'already_recorded',true);
 end if;
 if exists(select 1 from public.exact_corporate_cash_source_evidence c where c.user_id=uid and c.portfolio_id=pid and c.symbol=sym) or exists(select 1 from public.exact_execution_evidence_commits c where c.user_id=uid and c.portfolio_id=pid and c.symbol=sym) or exists(select 1 from public.verified_trade_history_repairs c where c.user_id=uid and c.portfolio_id=pid and c.symbol=sym and c.reversed_at is null) then raise exception 'Existing historical proof requires separate explicit review.';end if;
 if exists(select 1 from public.exact_corporate_cash_source_evidence t cross join lateral jsonb_array_elements(t.source_events) f cross join lateral jsonb_array_elements(p->'events') candidate_event where t.user_id=uid and t.account_id=aid and f->>'source_hash'=candidate_event->>'source_hash') then raise exception 'Corporate cash source hash already recorded.';end if;
 if exists(select 1 from jsonb_array_elements(p->'events') f where exists(select 1 from public.exact_execution_evidence_facts t where t.user_id=uid and t.account_id=aid and t.source_hash=f->>'source_hash') or exists(select 1 from public.exact_equivalent_group_sources t where t.user_id=uid and t.account_id=aid and t.source_hash=f->>'source_hash') or exists(select 1 from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.verified_source_hash=f->>'source_hash')) then raise exception 'Source hash overlap.';end if;
 if exists(select 1 from public.exact_native_sar_source_evidence t cross join lateral jsonb_array_elements(t.exact_summary->'facts') f cross join lateral jsonb_array_elements(p->'events') candidate_event where t.user_id=uid and t.account_id=aid and f->>'source_hash'=candidate_event->>'source_hash') then raise exception 'Native source hash overlap.';end if;
 if to_regclass('public.exact_split_source_evidence') is not null then if exists(select 1 from public.exact_split_source_evidence t cross join lateral jsonb_array_elements(t.source_events) f cross join lateral jsonb_array_elements(p->'events') candidate_event where t.user_id=uid and t.account_id=aid and f->>'source_hash'=candidate_event->>'source_hash') then raise exception 'Split source hash overlap.';end if;end if;
 if to_regclass('public.verified_native_nontrade_facts') is not null then if exists(select 1 from public.verified_native_nontrade_facts t cross join lateral jsonb_array_elements(p->'events') candidate_event where t.user_id=uid and t.account_id=aid and t.source_hash=candidate_event->>'source_hash') then raise exception 'Nontrade source hash overlap.';end if;end if;
 if not p_write then return summary||jsonb_build_object('ok',true,'id',idv,'symbol',sym,'already_recorded',false);end if;
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by id) from public.accounts a where user_id=uid),'bank',(select jsonb_agg(to_jsonb(t) order by id) from public.transactions t where user_id=uid),'investment',(select jsonb_agg(to_jsonb(t) order by id) from public.investment_transactions t where user_id=uid),'holdings',(select jsonb_agg(to_jsonb(h) order by id) from public.holdings h where user_id=uid),'lots',(select jsonb_agg(to_jsonb(l) order by id) from public.investment_cost_lots l where user_id=uid),'actions',(select jsonb_agg(to_jsonb(c) order by id) from public.corporate_action_events c where user_id=uid),'snapshots',(select jsonb_agg(to_jsonb(s) order by id) from public.broker_statement_snapshots s where user_id=uid),'capital',public.verified_bundle_capital(aid,'SAR'),'verified_repairs',(select jsonb_agg(to_jsonb(r) order by id) from public.verified_trade_history_repairs r where user_id=uid)) into before_fin;
 insert into public.exact_corporate_cash_source_evidence values(idv,uid,aid,pid,sym,anchor,cash,p->>'statement_hash',today,p->>'owner_confirmation_hash',versions,original,p->'events',unmatched,summary,now());
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by id) from public.accounts a where user_id=uid),'bank',(select jsonb_agg(to_jsonb(t) order by id) from public.transactions t where user_id=uid),'investment',(select jsonb_agg(to_jsonb(t) order by id) from public.investment_transactions t where user_id=uid),'holdings',(select jsonb_agg(to_jsonb(h) order by id) from public.holdings h where user_id=uid),'lots',(select jsonb_agg(to_jsonb(l) order by id) from public.investment_cost_lots l where user_id=uid),'actions',(select jsonb_agg(to_jsonb(c) order by id) from public.corporate_action_events c where user_id=uid),'snapshots',(select jsonb_agg(to_jsonb(s) order by id) from public.broker_statement_snapshots s where user_id=uid),'capital',public.verified_bundle_capital(aid,'SAR'),'verified_repairs',(select jsonb_agg(to_jsonb(r) order by id) from public.verified_trade_history_repairs r where user_id=uid)) into after_fin;
 if before_fin is distinct from after_fin then raise exception 'Financial invariant failed.';end if;
 return summary||jsonb_build_object('ok',true,'id',idv,'symbol',sym,'already_recorded',false);
end;$$;
revoke execute on function public.evaluate_corporate_cash_source(jsonb,boolean) from public,anon,authenticated,service_role;
create function public.preview_exact_corporate_cash_source(p jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_corporate_cash_source(p,false)$$;
create function public.commit_exact_corporate_cash_source(p jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_corporate_cash_source(p,true)$$;
revoke all on function public.preview_exact_corporate_cash_source(jsonb),public.commit_exact_corporate_cash_source(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.preview_exact_corporate_cash_source(jsonb),public.commit_exact_corporate_cash_source(jsonb) to authenticated;
create function public.revoke_exact_corporate_cash_source(p_id uuid,p_reason text) returns boolean language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_reason is null or length(trim(p_reason)) not between 8 and 500 or not exists(select 1 from public.exact_corporate_cash_source_evidence j join public.accounts a on a.id=j.account_id join public.investment_portfolios p on p.id=j.portfolio_id where j.id=p_id and j.user_id=uid and a.user_id=uid and p.user_id=uid and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null) then raise exception 'Owned source evidence and explicit reason required.';end if;
 if exists(select 1 from public.exact_corporate_cash_source_revocations r where r.commit_id=p_id and r.reason<>p_reason) then raise exception 'Conflicting immutable revocation.';end if;
 insert into public.exact_corporate_cash_source_revocations(commit_id,user_id,reason) values(p_id,uid,p_reason) on conflict(commit_id) do nothing;return true;
end;$$;
create function public.list_exact_corporate_cash_source() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(j.source_summary||jsonb_build_object('id',j.id,'symbol',j.symbol,'revoked',r.commit_id is not null,'fresh',r.commit_id is null and (select jsonb_agg(to_jsonb(t) order by id) from public.investment_transactions t where t.user_id=j.user_id and t.account_id=j.account_id and t.portfolio_id=j.portfolio_id and t.symbol=j.symbol and t.type in('buy','sell')) is not distinct from j.original_rows and (select count(*)=1 and max(h.quantity)=0 from public.holdings h where h.user_id=j.user_id and h.portfolio_id=j.portfolio_id and h.symbol=j.symbol)) order by j.created_at desc),'[]'::jsonb)
 from public.exact_corporate_cash_source_evidence j left join public.exact_corporate_cash_source_revocations r on r.commit_id=j.id where j.user_id=auth.uid();
$$;
revoke all on function public.revoke_exact_corporate_cash_source(uuid,text),public.list_exact_corporate_cash_source() from public,anon,authenticated,service_role;
grant execute on function public.revoke_exact_corporate_cash_source(uuid,text),public.list_exact_corporate_cash_source() to authenticated;
create function public.guard_active_corporate_cash_scope() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.exact_corporate_cash_source_evidence c where c.user_id=new.user_id and c.account_id=new.account_id and c.portfolio_id=new.portfolio_id and c.symbol=new.symbol and not exists(select 1 from public.exact_corporate_cash_source_revocations r where r.commit_id=c.id)) then raise exception 'Active source-only corporate cash evidence requires explicit revocation and review.';end if;
 return new;
end;$$;
revoke execute on function public.guard_active_corporate_cash_scope() from public,anon,authenticated,service_role;
create trigger corporate_cash_ordinary_scope before insert on public.exact_execution_evidence_commits for each row execute function public.guard_active_corporate_cash_scope();
create trigger corporate_cash_group_scope before insert on public.exact_equivalent_group_commits for each row execute function public.guard_active_corporate_cash_scope();
create trigger corporate_cash_native_scope before insert on public.exact_native_sar_source_evidence for each row execute function public.guard_active_corporate_cash_scope();
do $$begin if to_regclass('public.exact_split_source_evidence') is not null then execute 'create trigger corporate_cash_split_scope before insert on public.exact_split_source_evidence for each row execute function public.guard_active_corporate_cash_scope()';end if;end$$;
create function public.guard_active_corporate_cash_hash() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.exact_corporate_cash_source_evidence c cross join lateral jsonb_array_elements(c.source_events) f where c.user_id=new.user_id and c.account_id=new.account_id and f->>'source_hash'=new.source_hash and not exists(select 1 from public.exact_corporate_cash_source_revocations r where r.commit_id=c.id)) then raise exception 'Active corporate cash source hash; duplicate attribution forbidden.';end if;return new;
end;$$;
revoke execute on function public.guard_active_corporate_cash_hash() from public,anon,authenticated,service_role;
create trigger corporate_cash_ordinary_hash before insert on public.exact_execution_evidence_facts for each row execute function public.guard_active_corporate_cash_hash();
create trigger corporate_cash_group_hash before insert on public.exact_equivalent_group_sources for each row execute function public.guard_active_corporate_cash_hash();
do $$begin if to_regclass('public.verified_native_nontrade_facts') is not null then execute 'create trigger corporate_cash_nontrade_hash before insert on public.verified_native_nontrade_facts for each row execute function public.guard_active_corporate_cash_hash()';end if;end$$;
create function public.guard_active_corporate_cash_event_hash() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.exact_corporate_cash_source_evidence c cross join lateral jsonb_array_elements(c.source_events) f cross join lateral jsonb_array_elements(new.source_events) n where c.user_id=new.user_id and c.account_id=new.account_id and f->>'source_hash'=n->>'source_hash' and not exists(select 1 from public.exact_corporate_cash_source_revocations r where r.commit_id=c.id)) then raise exception 'Active corporate cash source hash; duplicate attribution forbidden.';end if;return new;
end;$$;
revoke execute on function public.guard_active_corporate_cash_event_hash() from public,anon,authenticated,service_role;
create trigger corporate_cash_native_event_hash before insert on public.exact_native_sar_source_evidence for each row execute function public.guard_active_corporate_cash_event_hash();
do $$begin if to_regclass('public.exact_split_source_evidence') is not null then execute 'create trigger corporate_cash_split_event_hash before insert on public.exact_split_source_evidence for each row execute function public.guard_active_corporate_cash_event_hash()';end if;end$$;
commit;
