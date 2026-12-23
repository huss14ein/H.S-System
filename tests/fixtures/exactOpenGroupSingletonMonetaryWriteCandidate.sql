begin;
-- TEST ONLY: preserve source claims; original IDs; actual cash and capital never posted.
create table public.exact_open_group_singleton_monetary_corrections(
 id uuid primary key,user_id uuid not null references auth.users(id),commit_id uuid not null unique references public.exact_equivalent_group_commits(id),group_id uuid not null,request jsonb not null,
 before_trade jsonb not null,after_trade jsonb not null,before_lot jsonb not null,after_lot jsonb not null,before_holding jsonb not null,after_holding jsonb not null,
 after_symbol_rows jsonb not null,after_symbol_lots jsonb not null,proof jsonb not null,created_at timestamptz default now()
);
alter table public.exact_open_group_singleton_monetary_corrections enable row level security;
revoke all on public.exact_open_group_singleton_monetary_corrections from public,anon,authenticated,service_role;
grant select on public.exact_open_group_singleton_monetary_corrections to authenticated;
create policy owner_open_money on public.exact_open_group_singleton_monetary_corrections for select to authenticated using(user_id=auth.uid());
create trigger immutable_open_money before update or delete on public.exact_open_group_singleton_monetary_corrections for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.open_group_monetary_unchanged(p_uid uuid,p_account uuid,p_trade uuid,p_lot uuid,p_holding uuid) returns jsonb language sql stable security definer set search_path='' as $$
select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(x) order by id) from public.accounts x where user_id=p_uid),'bank',(select jsonb_agg(to_jsonb(x) order by id) from public.transactions x where user_id=p_uid),'trades',(select jsonb_agg(to_jsonb(x) order by id) from public.investment_transactions x where user_id=p_uid and id<>p_trade),'lots',(select jsonb_agg(to_jsonb(x) order by id) from public.investment_cost_lots x where user_id=p_uid and id<>p_lot),'holdings',(select jsonb_agg(to_jsonb(x) order by id) from public.holdings x where user_id=p_uid and id<>p_holding),'capital',public.verified_bundle_capital(p_account,'SAR'))
$$;
revoke all on function public.open_group_monetary_unchanged(uuid,uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function public.commit_exact_open_group_singleton_monetary(p_text text) returns jsonb language plpgsql security definer set search_path='' as $$
declare p jsonb;uid uuid:=auth.uid();rid uuid;cid uuid;gid uuid;anchor uuid;cash numeric;today date:=(timezone('Asia/Riyadh',now()))::date; c public.exact_equivalent_group_commits%rowtype; j public.exact_open_group_singleton_monetary_corrections%rowtype; pr jsonb; t public.investment_transactions%rowtype;l public.investment_cost_lots%rowtype;h public.holdings%rowtype; before_fin jsonb;nt jsonb;nl jsonb;nh jsonb;after_rows jsonb;after_lots jsonb;basis numeric;newavg numeric;newgross numeric;newlot numeric;newunrealized numeric;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_text is null or length(p_text)>200000 then raise exception 'Invalid reviewed request.';end if;p:=p_text::jsonb;rid:=(p->>'id')::uuid;cid:=(p->>'commit_id')::uuid;gid:=(p->>'group_id')::uuid;anchor:=(p->>'anchor_id')::uuid;cash:=(p->>'expected_cash')::numeric;
 if rid is null or cid is null or gid is null or anchor is null or cash is null or jsonb_typeof(p->'expected_cash') is distinct from 'string' or p->>'expected_cash' !~ '^-?\d+(\.\d+)?$' then raise exception 'Reviewed correction IDs required.';end if;
 select * into c from public.exact_equivalent_group_commits where id=cid and user_id=uid for update;
 if not found or exists(select 1 from public.exact_equivalent_group_revocations where commit_id=cid) then raise exception 'Active owned source claim required.';end if;
 perform 1 from public.accounts where id=c.account_id and user_id=uid and balance=cash for update;
 if not found or exists(select 1 from public.exact_equivalent_group_revocations where commit_id=c.id) then raise exception 'Active source claim and current broker balance required.';end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=c.account_id and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independent cash anchor required.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=c.account_id and portfolio_id=c.portfolio_id and symbol=c.symbol and type in ('buy','sell') order by id for update;
 perform 1 from public.investment_cost_lots where user_id=uid and portfolio_id=c.portfolio_id and symbol=c.symbol order by id for update;
 perform 1 from public.holdings where user_id=uid and portfolio_id=c.portfolio_id and symbol=c.symbol for update;
 select * into j from public.exact_open_group_singleton_monetary_corrections where id=rid and user_id=uid;
 if found then
  if j.request is distinct from p or not exists(select 1 from public.holdings x where user_id=uid and to_jsonb(x)=j.after_holding) or (select jsonb_agg(to_jsonb(x) order by id) from public.investment_transactions x where user_id=uid and account_id=c.account_id and portfolio_id=c.portfolio_id and symbol=c.symbol and type in('buy','sell')) is distinct from j.after_symbol_rows or (select jsonb_agg(to_jsonb(x) order by id) from public.investment_cost_lots x where user_id=uid and portfolio_id=c.portfolio_id and symbol=c.symbol) is distinct from j.after_symbol_lots then raise exception 'Conflicting/stale correction retry.';end if;
  return j.proof||jsonb_build_object('already_recorded',true);
 end if;
 pr:=public.preview_exact_open_group_singleton_monetary(p_text);
 select * into t from public.investment_transactions where user_id=uid and id=(pr->>'unique_trade_id')::uuid;
 select * into l from public.investment_cost_lots where user_id=uid and id=(pr->>'unique_lot_id')::uuid;
 select * into h from public.holdings where user_id=uid and portfolio_id=c.portfolio_id and symbol=c.symbol;
 before_fin:=public.open_group_monetary_unchanged(uid,c.account_id,t.id,l.id,h.id);
 basis:=(pr->>'exact_open_basis_usd')::numeric;newavg:=(pr->>'exact_holding_avg_usd')::numeric;newgross:=(pr->>'source_gross_usd')::numeric;newlot:=(pr->>'source_lot_price_usd')::numeric;
 -- A NULL unrealized cache is intentionally retained. Existing non-null cache may
 -- be recomputed from unchanged stored mark (not independently verified market return).
 newunrealized:=case when h.unrealized_pnl is null then null else h.current_value-basis end;
 update public.investment_transactions x set total=newgross where x.id=t.id and x.user_id=uid returning to_jsonb(x) into nt;
 update public.investment_cost_lots x set cost_per_share=newlot where x.id=l.id and x.user_id=uid returning to_jsonb(x) into nl;
 update public.holdings x set avg_cost=newavg,unrealized_pnl=newunrealized where x.id=h.id and x.user_id=uid returning to_jsonb(x) into nh;
 if nt-'total'-'updated_at' is distinct from to_jsonb(t)-'total'-'updated_at' or nl-'cost_per_share' is distinct from to_jsonb(l)-'cost_per_share' or nh-'avg_cost'-'unrealized_pnl'-'updated_at' is distinct from to_jsonb(h)-'avg_cost'-'unrealized_pnl'-'updated_at' or (nt->>'total')::numeric<>newgross or (nl->>'cost_per_share')::numeric<>newlot or (nh->>'avg_cost')::numeric<>newavg or (nh->>'unrealized_pnl')::numeric is distinct from newunrealized then raise exception 'Exact precision or unexpected row mutation; rollback.';end if;
 if before_fin is distinct from public.open_group_monetary_unchanged(uid,c.account_id,t.id,l.id,h.id) then raise exception 'Unexpected cash, capital, other financial mutation; rollback.';end if;
 select jsonb_agg(to_jsonb(x) order by id) into after_rows from public.investment_transactions x where user_id=uid and account_id=c.account_id and portfolio_id=c.portfolio_id and symbol=c.symbol and type in('buy','sell');
 select jsonb_agg(to_jsonb(x) order by id) into after_lots from public.investment_cost_lots x where user_id=uid and portfolio_id=c.portfolio_id and symbol=c.symbol;
 pr:=pr||jsonb_build_object('financial_mutation',true,'cash_delta','0','market_mark_unchanged',true,'unrealized_cache_requires_separate_review',false,'id',rid,'source_claim_retained',true);
 insert into public.exact_open_group_singleton_monetary_corrections values(rid,uid,cid,gid,p,to_jsonb(t),nt,to_jsonb(l),nl,to_jsonb(h),nh,after_rows,after_lots,pr,now());
 return pr;
end;$$;
revoke all on function public.commit_exact_open_group_singleton_monetary(text) from public,anon,authenticated,service_role;
grant execute on function public.commit_exact_open_group_singleton_monetary(text) to authenticated;

create table public.exact_open_group_singleton_monetary_reversals(
 id uuid primary key,user_id uuid not null references auth.users(id),correction_id uuid not null unique references public.exact_open_group_singleton_monetary_corrections(id),request jsonb not null,after_trade jsonb not null,after_lot jsonb not null,after_holding jsonb not null,after_symbol_rows jsonb not null,after_symbol_lots jsonb not null,created_at timestamptz default now()
);
alter table public.exact_open_group_singleton_monetary_reversals enable row level security;
revoke all on public.exact_open_group_singleton_monetary_reversals from public,anon,authenticated,service_role;
grant select on public.exact_open_group_singleton_monetary_reversals to authenticated;
create policy owner_open_money_reversal on public.exact_open_group_singleton_monetary_reversals for select to authenticated using(user_id=auth.uid());
create trigger immutable_open_money_reversal before update or delete on public.exact_open_group_singleton_monetary_reversals for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.evaluate_reverse_exact_open_group_singleton_monetary(p_text text,p_write boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare p jsonb;uid uuid:=auth.uid();rid uuid;cid uuid;anchor uuid;cash numeric;reason text;today date:=(timezone('Asia/Riyadh',now()))::date;j public.exact_open_group_singleton_monetary_corrections%rowtype;r public.exact_open_group_singleton_monetary_reversals%rowtype;c public.exact_equivalent_group_commits%rowtype;t public.investment_transactions%rowtype;l public.investment_cost_lots%rowtype;h public.holdings%rowtype;before_fin jsonb;nt jsonb;nl jsonb;nh jsonb;rows_now jsonb;lots_now jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_text is null or length(p_text)>200000 then raise exception 'Invalid reviewed reversal.';end if;p:=p_text::jsonb;rid:=(p->>'id')::uuid;cid:=(p->>'correction_id')::uuid;anchor:=(p->>'anchor_id')::uuid;cash:=(p->>'expected_cash')::numeric;reason:=p->>'reason';
 if rid is null or cid is null or anchor is null or cash is null or jsonb_typeof(p->'expected_cash') is distinct from 'string' or p->>'expected_cash' !~ '^-?\d+(\.\d+)?$' or reason is null or length(trim(reason)) not between 8 and 500 then raise exception 'Explicit reversal scope required.';end if;
 select * into j from public.exact_open_group_singleton_monetary_corrections where id=cid and user_id=uid;if not found then raise exception 'Owned correction required.';end if;
 select * into c from public.exact_equivalent_group_commits where id=j.commit_id and user_id=uid for update;if not found or exists(select 1 from public.exact_equivalent_group_revocations where commit_id=c.id) then raise exception 'Active source claim required.';end if;
 perform 1 from public.accounts a join public.investment_portfolios f on f.account_id=a.id where a.id=c.account_id and a.user_id=uid and a.type='Investment' and a.currency='SAR' and a.balance=cash and nullif(trim(coalesce(a.owner,'')),'') is null and f.id=c.portfolio_id and f.user_id=uid and f.currency='USD' and nullif(trim(coalesce(f.owner,'')),'') is null for update of a;if not found then raise exception 'Owned matched broker required.';end if;
 if exists(select 1 from public.exact_equivalent_group_revocations where commit_id=c.id) then raise exception 'Source revoked before account lock; no reversal.';end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=c.account_id and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independent cash anchor required.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=c.account_id and portfolio_id=c.portfolio_id and symbol=c.symbol and type in('buy','sell') order by id for update;
 perform 1 from public.investment_cost_lots where user_id=uid and portfolio_id=c.portfolio_id and symbol=c.symbol order by id for update;
 select * into t from public.investment_transactions where user_id=uid and id=(j.after_trade->>'id')::uuid;
 select * into l from public.investment_cost_lots where user_id=uid and id=(j.after_lot->>'id')::uuid;
 select * into h from public.holdings where user_id=uid and id=(j.after_holding->>'id')::uuid for update;
 select jsonb_agg(to_jsonb(x) order by id) into rows_now from public.investment_transactions x where user_id=uid and account_id=c.account_id and portfolio_id=c.portfolio_id and symbol=c.symbol and type in('buy','sell');
 select jsonb_agg(to_jsonb(x) order by id) into lots_now from public.investment_cost_lots x where user_id=uid and portfolio_id=c.portfolio_id and symbol=c.symbol;
 select * into r from public.exact_open_group_singleton_monetary_reversals where correction_id=cid and user_id=uid;
 if found then if r.id<>rid or r.request is distinct from p or rows_now is distinct from r.after_symbol_rows or lots_now is distinct from r.after_symbol_lots or to_jsonb(h) is distinct from r.after_holding then raise exception 'Conflicting or stale reversal retry.';end if;return jsonb_build_object('ok',true,'already_reversed',true,'cash_delta','0');end if;
 if rows_now is distinct from j.after_symbol_rows or lots_now is distinct from j.after_symbol_lots or to_jsonb(h) is distinct from j.after_holding or exists(select 1 from public.period_locks where user_id=uid and year_month in(left(t.date,7),to_char(today,'YYYY-MM'))) or exists(select 1 from public.corporate_action_events e where e.user_id=uid and e.portfolio_id=c.portfolio_id and e.status='applied' and (e.symbol=c.symbol or e.linked_symbol=c.symbol) and e.action_type not in('dividend_cash','dividend_drip')) then raise exception 'Successor CAS changed or period locked; reversal blocked.';end if;
 if not p_write then return jsonb_build_object('ok',true,'id',rid,'symbol',c.symbol,'old_gross_usd',t.total::text,'source_gross_usd',j.before_trade->>'total','exact_holding_avg_usd',j.before_holding->>'avg_cost','cash_delta','0','financial_mutation',false,'reversal',true);end if;
 before_fin:=public.open_group_monetary_unchanged(uid,c.account_id,t.id,l.id,h.id);
 update public.investment_transactions x set total=(j.before_trade->>'total')::numeric where x.id=t.id and x.user_id=uid returning to_jsonb(x) into nt;
 update public.investment_cost_lots x set cost_per_share=(j.before_lot->>'cost_per_share')::numeric where x.id=l.id and x.user_id=uid returning to_jsonb(x) into nl;
 update public.holdings x set avg_cost=(j.before_holding->>'avg_cost')::numeric,unrealized_pnl=(j.before_holding->>'unrealized_pnl')::numeric where x.id=h.id and x.user_id=uid returning to_jsonb(x) into nh;
 if nt-'updated_at' is distinct from j.before_trade-'updated_at' or nl is distinct from j.before_lot or nh-'updated_at' is distinct from j.before_holding-'updated_at' or before_fin is distinct from public.open_group_monetary_unchanged(uid,c.account_id,t.id,l.id,h.id) then raise exception 'Original exact rows/unchanged fingerprint not restored.';end if;
 select jsonb_agg(to_jsonb(x) order by id) into rows_now from public.investment_transactions x where user_id=uid and account_id=c.account_id and portfolio_id=c.portfolio_id and symbol=c.symbol and type in('buy','sell');select jsonb_agg(to_jsonb(x) order by id) into lots_now from public.investment_cost_lots x where user_id=uid and portfolio_id=c.portfolio_id and symbol=c.symbol;
 insert into public.exact_open_group_singleton_monetary_reversals values(rid,uid,cid,p,nt,nl,nh,rows_now,lots_now,now());
 return jsonb_build_object('ok',true,'cash_delta','0','source_only_restored',true,'source_gross_usd',j.before_trade->>'total','exact_holding_avg_usd',j.before_holding->>'avg_cost','source_claim_retained',true);
end;$$;
revoke all on function public.evaluate_reverse_exact_open_group_singleton_monetary(text,boolean) from public,anon,authenticated,service_role;
create function public.preview_reverse_exact_open_group_singleton_monetary(p_text text) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_reverse_exact_open_group_singleton_monetary(p_text,false)$$;
create function public.reverse_exact_open_group_singleton_monetary(p_text text) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_reverse_exact_open_group_singleton_monetary(p_text,true)$$;
revoke all on function public.preview_reverse_exact_open_group_singleton_monetary(text),public.reverse_exact_open_group_singleton_monetary(text) from public,anon,authenticated,service_role;
grant execute on function public.preview_reverse_exact_open_group_singleton_monetary(text) to authenticated;
grant execute on function public.reverse_exact_open_group_singleton_monetary(text) to authenticated;
-- Never revoke a source claim while its correction is still applied.
create function public.block_open_group_corrected_source_revocation() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.exact_open_group_singleton_monetary_corrections c where commit_id=new.commit_id and not exists(select 1 from public.exact_open_group_singleton_monetary_reversals r where r.correction_id=c.id)) or exists(select 1 from public.exact_group_singleton_date_corrections c where c.group_commit_id=new.commit_id and not exists(select 1 from public.exact_group_singleton_date_reversals r where r.correction_id=c.id)) then raise exception 'Applied singleton correction requires audited reversal before source revocation.';end if;return new;end;$$;
revoke all on function public.block_open_group_corrected_source_revocation() from public,anon,authenticated,service_role;
create trigger block_corrected_source_revocation before insert on public.exact_equivalent_group_revocations for each row execute function public.block_open_group_corrected_source_revocation();


alter function public.read_exact_execution_evidence_scope(uuid) rename to read_pre_open_money_execution_evidence_scope;
create function public.read_exact_execution_evidence_scope(p_portfolio uuid) returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();base jsonb;r jsonb;out_rows jsonb:='[]';c public.exact_equivalent_group_commits%rowtype;j public.exact_open_group_singleton_monetary_corrections%rowtype;events jsonb;
begin
 base:=public.read_pre_open_money_execution_evidence_scope(p_portfolio);
 for r in select value from jsonb_array_elements(base->'symbols') loop
  select * into c from public.exact_equivalent_group_commits where user_id=uid and portfolio_id=p_portfolio and symbol=r->>'symbol' and not exists(select 1 from public.exact_equivalent_group_revocations x where x.commit_id=exact_equivalent_group_commits.id);
  if not found then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  select * into j from public.exact_open_group_singleton_monetary_corrections where user_id=uid and commit_id=c.id;
  if not found then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  if exists(select 1 from public.exact_open_group_singleton_monetary_reversals where user_id=uid and correction_id=j.id) then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  if (select jsonb_agg(to_jsonb(t) order by id) from public.investment_transactions t where t.user_id=uid and t.account_id=c.account_id and t.portfolio_id=p_portfolio and t.symbol=c.symbol and t.type in('buy','sell')) is distinct from j.after_symbol_rows or
     (select jsonb_agg(to_jsonb(l) order by id) from public.investment_cost_lots l where l.user_id=uid and l.portfolio_id=p_portfolio and l.symbol=c.symbol) is distinct from j.after_symbol_lots or
     not exists(select 1 from public.holdings h where h.user_id=uid and h.portfolio_id=p_portfolio and h.symbol=c.symbol and h.quantity=(c.exact_summary->>'quantity')::numeric and h.avg_cost=(j.after_holding->>'avg_cost')::numeric) or
     exists(select 1 from public.corporate_action_events e where e.user_id=uid and e.portfolio_id=p_portfolio and e.status='applied' and (e.symbol=c.symbol or e.linked_symbol=c.symbol) and e.action_type not in('dividend_cash','dividend_drip')) then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  select jsonb_agg(jsonb_build_object('id',x->>'id','sourceHash',x->>'source_hash','date',x->>'trade_date','time',x->>'trade_time','rank',(x->>'rank')::int,'type',x->>'type','quantity',x->>'quantity','displayedPriceUsd',x->>'displayed_price_usd','sourceReportedCashSar',abs((x->>'source_reported_signed_sar')::numeric)::text) order by x->>'trade_date',(x->>'rank')::int) into events from jsonb_array_elements(c.exact_summary->'facts') x;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',c.symbol,'state','verified_gross_basis','auditId',c.id::text,'fifoRealizedExactUsd',c.exact_summary->>'fifo_realized_exact_usd','finalQuantity',c.exact_summary->>'quantity','executionRows',events,'exactBasisSource','verified_equivalent_group_facts','expectedWacBasis',c.exact_summary->'wac_basis','expectedWacAverage',c.exact_summary->'wac_average','ledgerMonetaryCorrectionApplied',true,'actualLedgerClosed',false));
 end loop;
 return jsonb_set(base,'{symbols}',out_rows);
end;$$;
revoke all on function public.read_exact_execution_evidence_scope(uuid) from public,anon,service_role;
grant execute on function public.read_exact_execution_evidence_scope(uuid) to authenticated;
create or replace function public.read_exact_equivalent_group_settlement_scope(p_portfolio uuid) returns jsonb
language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();aid uuid;c public.exact_equivalent_group_commits%rowtype;g jsonb;current_rows jsonb;expected_rows jsonb;groups jsonb:='[]';members jsonb;facts jsonb;groupid uuid;scope_has_corporate_action boolean;
begin
 select a.id into aid from public.investment_portfolios p join public.accounts a on a.id=p.account_id where p.id=p_portfolio and p.user_id=uid and a.user_id=uid and a.type='Investment' and a.currency='SAR' and p.currency='USD' and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null;
 if not found then raise exception 'Owned personal USD portfolio and SAR broker required.';end if;
 for c in select * from public.exact_equivalent_group_commits x where x.user_id=uid and x.account_id=aid and x.portfolio_id=p_portfolio and not exists(select 1 from public.exact_equivalent_group_revocations r where r.commit_id=x.id) order by x.symbol loop
  select jsonb_agg(to_jsonb(t) order by id) into current_rows from public.investment_transactions t where t.user_id=uid and t.account_id=aid and t.portfolio_id=p_portfolio and t.symbol=c.symbol and t.type in('buy','sell');
  expected_rows:=c.original_rows;
  if to_regclass('public.exact_group_singleton_date_corrections') is not null then
   select x.after_symbol_rows into expected_rows from public.exact_group_singleton_date_corrections x where x.user_id=uid and x.group_commit_id=c.id;
   if not found then expected_rows:=c.original_rows;end if;
  end if;
  if to_regclass('public.exact_group_singleton_date_reversals') is not null then
   select r.after_symbol_rows into expected_rows from public.exact_group_singleton_date_reversals r join public.exact_group_singleton_date_corrections x on x.id=r.correction_id where r.user_id=uid and x.group_commit_id=c.id;
   if not found then
    select x.after_symbol_rows into expected_rows from public.exact_group_singleton_date_corrections x where x.user_id=uid and x.group_commit_id=c.id;
    if not found then expected_rows:=c.original_rows;end if;
   end if;
  end if;
  if to_regclass('public.exact_open_group_singleton_monetary_corrections') is not null then
   select coalesce((select r.after_symbol_rows from public.exact_open_group_singleton_monetary_reversals r where r.correction_id=x.id and r.user_id=uid),x.after_symbol_rows) into expected_rows from public.exact_open_group_singleton_monetary_corrections x where x.user_id=uid and x.commit_id=c.id;
   if not found then
    select x.after_symbol_rows into expected_rows from public.exact_group_singleton_date_corrections x where x.user_id=uid and x.group_commit_id=c.id;
    if not found then expected_rows:=c.original_rows;else select coalesce((select r.after_symbol_rows from public.exact_group_singleton_date_reversals r join public.exact_group_singleton_date_corrections x on x.id=r.correction_id where r.user_id=uid and x.group_commit_id=c.id),expected_rows) into expected_rows;end if;
   end if;
  end if;
  if current_rows is distinct from expected_rows then continue;end if;
  select exists(select 1 from public.corporate_action_events e where e.user_id=uid and e.portfolio_id=p_portfolio and e.status='applied' and (e.symbol=c.symbol or e.linked_symbol=c.symbol) and e.action_type not in('dividend_cash','dividend_drip')) into scope_has_corporate_action;
  if scope_has_corporate_action then continue;end if;
  for g in select value from jsonb_array_elements(c.groups) loop
   groupid:=(g->>'id')::uuid;
   select jsonb_agg(jsonb_build_object('sourceId',s.evidence_id,'sourceHash',s.source_hash,'accountId',aid,'portfolioId',p_portfolio,'symbol',c.symbol,'date',s.fact->>'trade_date','type',s.fact->>'type','quantity',s.fact->>'quantity','cashAmount',abs((s.fact->>'source_reported_signed_sar')::numeric)::text,'cashCurrency','SAR','grossPriceBasisUsd',s.fact->>'price_basis_gross_usd') order by s.source_hash) into facts from public.exact_equivalent_group_sources s where s.commit_id=c.id and s.user_id=uid and s.group_id=groupid;
   select jsonb_agg(l.legacy_id order by l.legacy_id) into members from public.exact_equivalent_group_legacy l where l.commit_id=c.id and l.user_id=uid and l.group_id=groupid;
   if facts is null or members is null or jsonb_array_length(facts)<>jsonb_array_length(g->'source_ids') or jsonb_array_length(members)<>jsonb_array_length(g->'legacy_ids') then continue;end if;
   groups:=groups||jsonb_build_array(jsonb_build_object('accountId',aid,'portfolioId',p_portfolio,'symbol',c.symbol,'groupId',groupid,'sourceEvents',facts,'legacyIds',members,'authority','immutable_equivalent_source_group'));
  end loop;
 end loop;
 return jsonb_build_object('accountId',aid,'portfolioId',p_portfolio,'groups',groups,'isAccountClosingBalance',false,'nativeCurrency','SAR');
end;$$;
revoke all on function public.read_exact_equivalent_group_settlement_scope(uuid) from public,anon,service_role;
grant execute on function public.read_exact_equivalent_group_settlement_scope(uuid) to authenticated;


commit;
