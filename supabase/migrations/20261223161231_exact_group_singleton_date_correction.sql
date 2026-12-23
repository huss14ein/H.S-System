begin;
-- TEST ONLY: one uniquely identified date-only source/legacy singleton. No
-- reassignment of equivalent members, no amount/cash/capital changes, no lot rebuild.
create table public.exact_group_singleton_date_corrections(
 id uuid primary key,user_id uuid not null references auth.users(id),group_commit_id uuid not null references public.exact_equivalent_group_commits(id),group_id uuid not null,
 transaction_id uuid not null,lot_id uuid not null,anchor_id uuid not null references public.reconciliation_adjustments(id),expected_cash numeric not null,
 before_trade jsonb not null,after_trade jsonb not null,before_lot jsonb not null,after_lot jsonb not null,after_symbol_rows jsonb not null,created_at timestamptz not null default now(),unique(group_commit_id)
);
alter table public.exact_group_singleton_date_corrections enable row level security;
revoke all on public.exact_group_singleton_date_corrections from public,anon,authenticated,service_role;
grant select on public.exact_group_singleton_date_corrections to authenticated;
create policy exact_group_singleton_date_read on public.exact_group_singleton_date_corrections for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_equivalent_group_commits g where g.id=group_commit_id and g.user_id=(select auth.uid())));
create trigger exact_group_singleton_date_immutable before update or delete on public.exact_group_singleton_date_corrections for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.evaluate_exact_group_singleton_date_correction(p jsonb,p_write boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();idv uuid:=(p->>'id')::uuid;cid uuid:=(p->>'commit_id')::uuid;gid uuid:=(p->>'group_id')::uuid;anchor uuid:=(p->>'anchor_id')::uuid;cash numeric:=(p->>'expected_cash')::numeric;today date:=(timezone('Asia/Riyadh',now()))::date;
 c public.exact_equivalent_group_commits%rowtype;j public.exact_group_singleton_date_corrections%rowtype;t public.investment_transactions%rowtype;l public.investment_cost_lots%rowtype;source jsonb;legacy uuid;before_rows jsonb;after_rows jsonb;before_fin jsonb;after_fin jsonb;old_trade jsonb;new_trade jsonb;old_lot jsonb;new_lot jsonb;date_new date;n int;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if idv is null or cid is null or gid is null or anchor is null or cash is null or jsonb_typeof(p->'expected_cash') is distinct from 'string' or p->>'expected_cash' !~ '^-?\d+(\.\d+)?$' or jsonb_typeof(p->'expected_lot') is distinct from 'object' then raise exception 'Exact reviewed singleton plan required.';end if;
 select * into c from public.exact_equivalent_group_commits where id=cid and user_id=uid and ledger_field_difference_count=1;
 if not found or exists(select 1 from public.exact_equivalent_group_revocations where commit_id=cid) then raise exception 'Active source group with one discrepancy required.';end if;
 perform 1 from public.accounts a join public.investment_portfolios f on f.account_id=a.id where a.id=c.account_id and f.id=c.portfolio_id and a.user_id=uid and f.user_id=uid and a.balance=cash and a.type='Investment' and a.currency='SAR' and f.currency='USD' and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(f.owner,'')),'') is null for update of a;
 if not found then raise exception 'Owned matched broker required.';end if;
 if exists(select 1 from public.exact_equivalent_group_revocations where commit_id=c.id) then raise exception 'Source revoked before account lock; no correction.';end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=c.account_id and effective_date=today and mechanism='reconcile_balance' and status in ('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independent cash anchor required.';end if;
 select count(*) into n from public.exact_equivalent_group_sources where commit_id=cid and group_id=gid and user_id=uid;
 if n<>1 then raise exception 'Only uniquely identified source singleton eligible.';end if;
 select fact into source from public.exact_equivalent_group_sources where commit_id=cid and group_id=gid and user_id=uid;
 select count(*) into n from public.exact_equivalent_group_legacy where commit_id=cid and group_id=gid and user_id=uid;
 if n<>1 then raise exception 'Only uniquely identified legacy singleton eligible.';end if;
 select legacy_id into legacy from public.exact_equivalent_group_legacy where commit_id=cid and group_id=gid and user_id=uid;
 perform 1 from public.investment_transactions where user_id=uid and account_id=c.account_id and portfolio_id=c.portfolio_id and symbol=c.symbol and type in('buy','sell') order by id for update;
 select jsonb_agg(to_jsonb(x) order by x.id) into before_rows from public.investment_transactions x where x.user_id=uid and x.account_id=c.account_id and x.portfolio_id=c.portfolio_id and x.symbol=c.symbol and x.type in('buy','sell');
 select * into j from public.exact_group_singleton_date_corrections where id=idv and user_id=uid;
 if found then
  if exists(select 1 from public.exact_group_singleton_date_reversals where correction_id=j.id) then raise exception 'Correction reversed; new review required.';end if;
  if j.group_commit_id<>cid or j.group_id<>gid or j.anchor_id<>anchor or j.expected_cash<>cash or j.before_lot is distinct from p->'expected_lot' or before_rows is distinct from j.after_symbol_rows or not exists(select 1 from public.investment_cost_lots x where x.id=j.lot_id and to_jsonb(x)=j.after_lot) then raise exception 'Conflicting or stale correction retry.';end if;
  return jsonb_build_object('ok',true,'already_recorded',true,'cash_delta','0');
 end if;
 if before_rows is distinct from c.original_rows then raise exception 'Complete source group CAS changed.';end if;
 if exists(select 1 from public.investment_transactions x where x.user_id=uid and x.portfolio_id=c.portfolio_id and x.symbol=c.symbol and x.type='sell') or exists(select 1 from public.corporate_action_events x where x.user_id=uid and x.portfolio_id=c.portfolio_id and x.status='applied' and (x.symbol=c.symbol or x.linked_symbol=c.symbol) and x.action_type not in ('dividend_cash','dividend_drip')) then raise exception 'Only open buy-only history, no corporate action, eligible.';end if;
 select * into t from public.investment_transactions where id=legacy and user_id=uid and account_id=c.account_id and portfolio_id=c.portfolio_id and symbol=c.symbol for update;
 date_new:=(source->>'trade_date')::date;
 if not found or t.type<>'buy' or t.currency<>'USD' or t.linked_cash_account_id is not null or t.verified_trade_history_repair_id is not null or t.verified_broker_cash_sar is not null or t.verified_source_hash is not null or t.date=date_new::text or t.quantity<>(source->>'quantity')::numeric or t.price<>(source->>'displayed_price_usd')::numeric or t.total<>(source->>'price_basis_gross_usd')::numeric or abs((source->>'source_reported_signed_sar')::numeric)<>t.total*3.75 then raise exception 'Not exact date-only cash-neutral singleton.';end if;
 if date_new>today or exists(select 1 from public.period_locks where user_id=uid and year_month in(left(t.date,7),to_char(date_new,'YYYY-MM'),to_char(today,'YYYY-MM'))) then raise exception 'Date or period lock invalid.';end if;
 select count(*) into n from public.investment_cost_lots x where x.user_id=uid and x.portfolio_id=c.portfolio_id and x.symbol=c.symbol and x.source_transaction_id=legacy;
 if n<>1 then raise exception 'Exact unique remaining lot required.';end if;
 select * into l from public.investment_cost_lots x where x.user_id=uid and x.portfolio_id=c.portfolio_id and x.symbol=c.symbol and x.source_transaction_id=legacy for update;
 if to_jsonb(l) is distinct from p->'expected_lot' or l.acquisition_date<>t.date::date or l.quantity_remaining<>t.quantity or l.cost_per_share<>t.price or l.book_currency<>'USD' then raise exception 'Lot date or cost basis CAS differs.';end if;
 if not exists(select 1 from public.holdings h where h.user_id=uid and h.portfolio_id=c.portfolio_id and h.symbol=c.symbol and h.quantity=(c.exact_summary->>'quantity')::numeric) then raise exception 'Current quantity differs.';end if;
 old_trade:=to_jsonb(t);old_lot:=to_jsonb(l);
 if not p_write then return jsonb_build_object('ok',true,'id',idv,'symbol',c.symbol,'old_date',t.date,'new_date',date_new::text,'cash_delta','0','lot_id_preserved',true,'trade_id_preserved',true);end if;
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by a.id) from public.accounts a where a.user_id=uid),'bank',(select jsonb_agg(to_jsonb(b) order by b.id) from public.transactions b where b.user_id=uid),'other_trades',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_transactions x where x.user_id=uid and x.id<>t.id),'holdings',(select jsonb_agg(to_jsonb(h) order by h.id) from public.holdings h where h.user_id=uid),'other_lots',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_cost_lots x where x.user_id=uid and x.id<>l.id),'capital',public.verified_bundle_capital(c.account_id,'SAR')) into before_fin;
 update public.investment_transactions x set date=date_new::text where x.id=t.id and x.user_id=uid returning to_jsonb(x) into new_trade;
 update public.investment_cost_lots x set acquisition_date=date_new where x.id=l.id and x.user_id=uid returning to_jsonb(x) into new_lot;
 if new_trade-'date'-'updated_at' is distinct from old_trade-'date'-'updated_at' or new_lot-'acquisition_date' is distinct from old_lot-'acquisition_date' then raise exception 'Unexpected singleton row mutation.';end if;
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by a.id) from public.accounts a where a.user_id=uid),'bank',(select jsonb_agg(to_jsonb(b) order by b.id) from public.transactions b where b.user_id=uid),'other_trades',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_transactions x where x.user_id=uid and x.id<>t.id),'holdings',(select jsonb_agg(to_jsonb(h) order by h.id) from public.holdings h where h.user_id=uid),'other_lots',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_cost_lots x where x.user_id=uid and x.id<>l.id),'capital',public.verified_bundle_capital(c.account_id,'SAR')) into after_fin;
 if before_fin is distinct from after_fin then raise exception 'Unexpected financial mutation; rollback.';end if;
 select jsonb_agg(to_jsonb(x) order by x.id) into after_rows from public.investment_transactions x where x.user_id=uid and x.account_id=c.account_id and x.portfolio_id=c.portfolio_id and x.symbol=c.symbol and x.type in('buy','sell');
 insert into public.exact_group_singleton_date_corrections values(idv,uid,cid,gid,t.id,l.id,anchor,cash,old_trade,new_trade,old_lot,new_lot,after_rows,now());
 return jsonb_build_object('ok',true,'id',idv,'symbol',c.symbol,'old_date',t.date,'new_date',date_new::text,'cash_delta','0','lot_id_preserved',true,'trade_id_preserved',true,'ledger_date_corrected',true);
end;$$;
revoke all on function public.evaluate_exact_group_singleton_date_correction(jsonb,boolean) from public,anon,authenticated,service_role;
create function public.preview_exact_group_singleton_date_correction(p jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_exact_group_singleton_date_correction(p,false)$$;
create function public.commit_exact_group_singleton_date_correction(p jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_exact_group_singleton_date_correction(p,true)$$;
revoke all on function public.preview_exact_group_singleton_date_correction(jsonb),public.commit_exact_group_singleton_date_correction(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.preview_exact_group_singleton_date_correction(jsonb),public.commit_exact_group_singleton_date_correction(jsonb) to authenticated;

create table public.exact_group_singleton_date_reversals(
 id uuid primary key,user_id uuid not null references auth.users(id),correction_id uuid not null unique references public.exact_group_singleton_date_corrections(id),anchor_id uuid not null references public.reconciliation_adjustments(id),expected_cash numeric not null,reason text not null check(length(trim(reason)) between 8 and 500),before_trade jsonb not null,after_trade jsonb not null,before_lot jsonb not null,after_lot jsonb not null,after_symbol_rows jsonb not null,created_at timestamptz not null default now()
);
alter table public.exact_group_singleton_date_reversals enable row level security;
revoke all on public.exact_group_singleton_date_reversals from public,anon,authenticated,service_role;
grant select on public.exact_group_singleton_date_reversals to authenticated;
create policy owner_singleton_date_reversal_read on public.exact_group_singleton_date_reversals for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_group_singleton_date_corrections c where c.id=correction_id and c.user_id=(select auth.uid())));
create trigger singleton_date_reversal_immutable before update or delete on public.exact_group_singleton_date_reversals for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.evaluate_exact_group_singleton_date_reversal(p jsonb,p_write boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();rid uuid:=(p->>'id')::uuid;cid uuid:=(p->>'correction_id')::uuid;anchor uuid:=(p->>'anchor_id')::uuid;cash numeric:=(p->>'expected_cash')::numeric;reason text:=p->>'reason';today date:=(timezone('Asia/Riyadh',now()))::date;j public.exact_group_singleton_date_corrections%rowtype;c public.exact_equivalent_group_commits%rowtype;r public.exact_group_singleton_date_reversals%rowtype;t public.investment_transactions%rowtype;l public.investment_cost_lots%rowtype;current_rows jsonb;after_rows jsonb;after_trade jsonb;after_lot jsonb;before_fin jsonb;after_fin jsonb;old_date date;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if rid is null or cid is null or anchor is null or cash is null or jsonb_typeof(p->'expected_cash') is distinct from 'string' or p->>'expected_cash' !~ '^-?\d+(\.\d+)?$' or reason is null or length(trim(reason)) not between 8 and 500 then raise exception 'Explicit reviewed reversal scope and reason required.';end if;
 select * into j from public.exact_group_singleton_date_corrections where id=cid and user_id=uid;if not found then raise exception 'Owned correction required.';end if;
 select * into c from public.exact_equivalent_group_commits where id=j.group_commit_id and user_id=uid;if not found or exists(select 1 from public.exact_equivalent_group_revocations where commit_id=c.id) then raise exception 'Active owned source group required.';end if;
 perform 1 from public.accounts a join public.investment_portfolios f on f.account_id=a.id where a.id=c.account_id and f.id=c.portfolio_id and a.user_id=uid and f.user_id=uid and a.balance=cash and a.type='Investment' and a.currency='SAR' and f.currency='USD' and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(f.owner,'')),'') is null for update of a;
 if not found then raise exception 'Owned matched broker required.';end if;
 if exists(select 1 from public.exact_equivalent_group_revocations where commit_id=c.id) then raise exception 'Source revoked before account lock; no correction.';end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=c.account_id and effective_date=today and mechanism='reconcile_balance' and status in ('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independent cash anchor required.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=c.account_id and portfolio_id=c.portfolio_id and symbol=c.symbol and type in('buy','sell') order by id for update;
 select jsonb_agg(to_jsonb(x) order by x.id) into current_rows from public.investment_transactions x where x.user_id=uid and x.account_id=c.account_id and x.portfolio_id=c.portfolio_id and x.symbol=c.symbol and x.type in('buy','sell');
 select * into t from public.investment_transactions where id=j.transaction_id and user_id=uid and account_id=c.account_id and portfolio_id=c.portfolio_id and symbol=c.symbol for update;
 if not found then raise exception 'Original singleton trade absent.';end if;
 select * into l from public.investment_cost_lots where id=j.lot_id and user_id=uid and portfolio_id=c.portfolio_id and symbol=c.symbol and source_transaction_id=t.id for update;
 if not found then raise exception 'Original singleton lot absent.';end if;
 select * into r from public.exact_group_singleton_date_reversals where correction_id=cid and user_id=uid;
 if found then
  if r.id<>rid or r.reason<>reason or r.anchor_id<>anchor or r.expected_cash<>cash or current_rows is distinct from r.after_symbol_rows or to_jsonb(l) is distinct from r.after_lot or to_jsonb(t) is distinct from r.after_trade then raise exception 'Conflicting or stale reversal retry.';end if;
  return jsonb_build_object('ok',true,'already_reversed',true,'cash_delta','0','source_only_restored',true);
 end if;
 if current_rows is distinct from j.after_symbol_rows or to_jsonb(l) is distinct from j.after_lot or to_jsonb(t) is distinct from j.after_trade then raise exception 'Correction successor CAS changed; reversal blocked.';end if;
 if exists(select 1 from public.corporate_action_events x where x.user_id=uid and x.portfolio_id=c.portfolio_id and x.status='applied' and (x.symbol=c.symbol or x.linked_symbol=c.symbol) and x.action_type not in ('dividend_cash','dividend_drip')) or not exists(select 1 from public.holdings h where h.user_id=uid and h.portfolio_id=c.portfolio_id and h.symbol=c.symbol and h.quantity=(c.exact_summary->>'quantity')::numeric) then raise exception 'Later action or holdings change; reversal blocked.';end if;
 old_date:=(j.before_trade->>'date')::date;
 if exists(select 1 from public.period_locks where user_id=uid and year_month in(left(t.date,7),to_char(old_date,'YYYY-MM'),to_char(today,'YYYY-MM'))) then raise exception 'Period locked.';end if;
 if not p_write then return jsonb_build_object('ok',true,'id',rid,'symbol',c.symbol,'old_date',t.date,'new_date',old_date::text,'cash_delta','0','source_only_restored',true);end if;
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by a.id) from public.accounts a where a.user_id=uid),'bank',(select jsonb_agg(to_jsonb(b) order by b.id) from public.transactions b where b.user_id=uid),'other_trades',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_transactions x where x.user_id=uid and x.id<>t.id),'holdings',(select jsonb_agg(to_jsonb(h) order by h.id) from public.holdings h where h.user_id=uid),'other_lots',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_cost_lots x where x.user_id=uid and x.id<>l.id),'capital',public.verified_bundle_capital(c.account_id,'SAR')) into before_fin;
 update public.investment_transactions x set date=old_date::text where x.id=t.id and x.user_id=uid returning to_jsonb(x) into after_trade;
 update public.investment_cost_lots x set acquisition_date=old_date where x.id=l.id and x.user_id=uid returning to_jsonb(x) into after_lot;
 if after_trade-'updated_at' is distinct from j.before_trade-'updated_at' or after_lot is distinct from j.before_lot then raise exception 'Exact original date rows not restored.';end if;
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by a.id) from public.accounts a where a.user_id=uid),'bank',(select jsonb_agg(to_jsonb(b) order by b.id) from public.transactions b where b.user_id=uid),'other_trades',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_transactions x where x.user_id=uid and x.id<>t.id),'holdings',(select jsonb_agg(to_jsonb(h) order by h.id) from public.holdings h where h.user_id=uid),'other_lots',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_cost_lots x where x.user_id=uid and x.id<>l.id),'capital',public.verified_bundle_capital(c.account_id,'SAR')) into after_fin;
 if before_fin is distinct from after_fin then raise exception 'Unexpected financial mutation; rollback reversal.';end if;
 select jsonb_agg(to_jsonb(x) order by x.id) into after_rows from public.investment_transactions x where x.user_id=uid and x.account_id=c.account_id and x.portfolio_id=c.portfolio_id and x.symbol=c.symbol and x.type in('buy','sell');
 insert into public.exact_group_singleton_date_reversals values(rid,uid,cid,anchor,cash,reason,to_jsonb(t),after_trade,to_jsonb(l),after_lot,after_rows,now());
 return jsonb_build_object('ok',true,'id',rid,'symbol',c.symbol,'old_date',t.date,'new_date',old_date::text,'cash_delta','0','source_only_restored',true,'ledger_date_reversed',true);
end;$$;
revoke all on function public.evaluate_exact_group_singleton_date_reversal(jsonb,boolean) from public,anon,authenticated,service_role;
create function public.preview_exact_group_singleton_date_reversal(p jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_exact_group_singleton_date_reversal(p,false)$$;
create function public.reverse_exact_group_singleton_date_correction(p jsonb) returns jsonb language sql security definer set search_path='' as $$select public.evaluate_exact_group_singleton_date_reversal(p,true)$$;
revoke all on function public.preview_exact_group_singleton_date_reversal(jsonb),public.reverse_exact_group_singleton_date_correction(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.preview_exact_group_singleton_date_reversal(jsonb),public.reverse_exact_group_singleton_date_correction(jsonb) to authenticated;
create function public.list_exact_group_singleton_date_corrections() returns jsonb language sql stable security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',j.id,'symbol',c.symbol,'old_date',j.before_trade->>'date','new_date',j.after_trade->>'date','reversed',r.id is not null) order by j.created_at desc),'[]'::jsonb) from public.exact_group_singleton_date_corrections j join public.exact_equivalent_group_commits c on c.id=j.group_commit_id left join public.exact_group_singleton_date_reversals r on r.correction_id=j.id where j.user_id=auth.uid();
$$;
revoke all on function public.list_exact_group_singleton_date_corrections() from public,anon,authenticated,service_role;
grant execute on function public.list_exact_group_singleton_date_corrections() to authenticated;


-- Canonical reader accepts the immutable successor CAS only, not arbitrary
-- later edits. Retain source evidence membership and exact rational replay.
alter function public.read_exact_execution_evidence_scope(uuid) rename to read_pre_singleton_date_execution_evidence_scope;
create function public.read_exact_execution_evidence_scope(p_portfolio uuid) returns jsonb
language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();base jsonb;out_rows jsonb:='[]';r jsonb;c public.exact_equivalent_group_commits%rowtype;j public.exact_group_singleton_date_corrections%rowtype;rev public.exact_group_singleton_date_reversals%rowtype;current_rows jsonb;events jsonb;qty numeric;n int;
begin
 base:=public.read_pre_singleton_date_execution_evidence_scope(p_portfolio);
 for r in select value from jsonb_array_elements(base->'symbols') loop
  select * into c from public.exact_equivalent_group_commits where user_id=uid and portfolio_id=p_portfolio and symbol=r->>'symbol' and not exists(select 1 from public.exact_equivalent_group_revocations v where v.commit_id=exact_equivalent_group_commits.id);
  if not found then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  select * into j from public.exact_group_singleton_date_corrections where user_id=uid and group_commit_id=c.id;
  if not found then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  select jsonb_agg(to_jsonb(t) order by id) into current_rows from public.investment_transactions t where t.user_id=uid and t.account_id=c.account_id and t.portfolio_id=c.portfolio_id and t.symbol=c.symbol and t.type in('buy','sell');
  select * into rev from public.exact_group_singleton_date_reversals where user_id=uid and correction_id=j.id;
  if found then
   if current_rows is not distinct from rev.after_symbol_rows and exists(select 1 from public.investment_cost_lots x where x.user_id=uid and x.id=j.lot_id and to_jsonb(x)=rev.after_lot) and exists(select 1 from public.holdings h where h.user_id=uid and h.portfolio_id=p_portfolio and h.symbol=c.symbol and h.quantity=(c.exact_summary->>'quantity')::numeric) and not exists(select 1 from public.corporate_action_events e where e.user_id=uid and e.portfolio_id=p_portfolio and e.status='applied' and (e.symbol=c.symbol or e.linked_symbol=c.symbol) and e.action_type not in('dividend_cash','dividend_drip')) then
    out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',c.symbol,'state','incomplete','reason','Unique date correction reversed; exact source remains source-only.','actualLedgerClosed',false,'equivalentGroupSource',jsonb_build_object('currency','USD','fifoGross',c.exact_summary->>'fifo_realized_exact_usd','wacAverage',c.exact_summary->'wac_average','quantity',c.exact_summary->>'quantity','settlementSar',c.exact_summary->>'source_reported_net_cash_sar','unclassifiedSar',c.exact_summary->>'unclassified_difference_sar','ledgerFieldDifferenceCount',c.ledger_field_difference_count,'mapping','equivalent_group_unassigned','netRealized','unavailable')));
   else out_rows:=out_rows||jsonb_build_array(r);end if;continue;
  end if;
  select count(*),max(quantity) into n,qty from public.holdings where user_id=uid and portfolio_id=p_portfolio and symbol=c.symbol;
  if current_rows is distinct from j.after_symbol_rows or not exists(select 1 from public.investment_cost_lots x where x.user_id=uid and x.id=j.lot_id and to_jsonb(x)=j.after_lot) or n<>1 or qty is distinct from (c.exact_summary->>'quantity')::numeric or exists(select 1 from public.corporate_action_events x where x.user_id=uid and x.portfolio_id=p_portfolio and x.status='applied' and (x.symbol=c.symbol or x.linked_symbol=c.symbol) and x.action_type not in('dividend_cash','dividend_drip')) then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  select jsonb_agg(jsonb_build_object('id',x->>'id','sourceHash',x->>'source_hash','date',x->>'trade_date','time',x->>'trade_time','rank',(x->>'rank')::int,'type',x->>'type','quantity',x->>'quantity','displayedPriceUsd',x->>'displayed_price_usd','sourceReportedCashSar',abs((x->>'source_reported_signed_sar')::numeric)::text) order by x->>'trade_date',(x->>'rank')::int) into events from jsonb_array_elements(c.exact_summary->'facts') x;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',c.symbol,'state','verified_gross_basis','auditId',c.id::text,'fifoRealizedExactUsd',c.exact_summary->>'fifo_realized_exact_usd','finalQuantity',c.exact_summary->>'quantity','executionRows',events,'exactBasisSource','verified_equivalent_group_facts','expectedWacBasis',c.exact_summary->'wac_basis','expectedWacAverage',c.exact_summary->'wac_average','ledgerDateCorrectionApplied',true,'actualLedgerClosed',false));
 end loop;
 return jsonb_set(base,'{symbols}',out_rows);
end;$$;
revoke execute on function public.read_exact_execution_evidence_scope(uuid) from public,anon,service_role;
grant execute on function public.read_exact_execution_evidence_scope(uuid) to authenticated;
create function public.preview_exact_group_singleton_date_text(p_text text) returns jsonb language plpgsql security definer set search_path='' as $$begin if p_text is null or length(p_text)>200000 then raise exception 'Reviewed plan size invalid.';end if;return public.evaluate_exact_group_singleton_date_correction(p_text::jsonb,false);end;$$;
create function public.commit_exact_group_singleton_date_text(p_text text) returns jsonb language plpgsql security definer set search_path='' as $$begin if p_text is null or length(p_text)>200000 then raise exception 'Reviewed plan size invalid.';end if;return public.evaluate_exact_group_singleton_date_correction(p_text::jsonb,true);end;$$;
revoke all on function public.preview_exact_group_singleton_date_text(text),public.commit_exact_group_singleton_date_text(text) from public,anon,authenticated,service_role;
grant execute on function public.preview_exact_group_singleton_date_text(text),public.commit_exact_group_singleton_date_text(text) to authenticated;
commit;
