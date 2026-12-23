begin;
-- REVIEW ONLY neutral candidate. Source-proven correction of historical RAW
-- executions and normalized FIFO lot projections, never a split reapplication.
-- Exact WAC is a rational number. Legacy numeric average is written only when
-- finite and exact; it is otherwise non-authoritative for this audited symbol.
create table public.exact_split_ledger_corrections(
 id uuid primary key,user_id uuid not null references auth.users(id),
 source_commit_id uuid not null references public.exact_split_source_evidence(id),
 account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),symbol text not null,
 anchor_id uuid not null references public.reconciliation_adjustments(id),expected_cash numeric not null,
 reviewed_hash text not null check(reviewed_hash~'^[a-f0-9]{64}$'),
 before_state jsonb not null,after_state jsonb not null,exact_basis jsonb not null,created_at timestamptz not null default now(),
 unique(user_id,source_commit_id));
create table public.exact_split_ledger_reversals(
 id uuid primary key,correction_id uuid not null unique references public.exact_split_ledger_corrections(id),user_id uuid not null references auth.users(id),
 anchor_id uuid not null references public.reconciliation_adjustments(id),reviewed_hash text not null,
 restored_state jsonb not null,reason text not null check(length(trim(reason)) between 8 and 500),created_at timestamptz not null default now());
alter table public.exact_split_ledger_corrections enable row level security;
alter table public.exact_split_ledger_reversals enable row level security;
revoke all on public.exact_split_ledger_corrections,public.exact_split_ledger_reversals from public,anon,authenticated,service_role;
grant select on public.exact_split_ledger_corrections,public.exact_split_ledger_reversals to authenticated;
create policy split_ledger_correction_owner on public.exact_split_ledger_corrections for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_split_source_evidence s where s.id=source_commit_id and s.user_id=(select auth.uid())));
create policy split_ledger_reversal_owner on public.exact_split_ledger_reversals for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_split_ledger_corrections c where c.id=correction_id and c.user_id=(select auth.uid())));
create trigger split_ledger_correction_immutable before update or delete on public.exact_split_ledger_corrections for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger split_ledger_reversal_immutable before update or delete on public.exact_split_ledger_reversals for each row execute function public.deny_exact_execution_evidence_mutation();
create function public.split_ledger_state(p_uid uuid,p_aid uuid,p_pid uuid,p_symbol text) returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('rows',(select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=p_uid and t.account_id=p_aid and t.portfolio_id=p_pid and t.symbol=p_symbol and t.type in('buy','sell')),
 'lots',(select coalesce(jsonb_agg(to_jsonb(l) order by l.id),'[]'::jsonb) from public.investment_cost_lots l where l.user_id=p_uid and l.portfolio_id=p_pid and l.symbol=p_symbol),
 'holding',(select to_jsonb(h) from public.holdings h where h.user_id=p_uid and h.portfolio_id=p_pid and h.symbol=p_symbol),
 'actions',(select jsonb_agg(to_jsonb(c) order by c.id) from public.corporate_action_events c where c.user_id=p_uid and c.portfolio_id=p_pid and c.status='applied' and (c.symbol=p_symbol or c.linked_symbol=p_symbol) and c.action_type not in('dividend_cash','dividend_drip')));
$$;
revoke all on function public.split_ledger_state(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
-- Scope-specific snapshot excluding only the rows this correction may touch.
create function public.split_ledger_other_state(p_uid uuid,p_aid uuid,p_pid uuid,p_sym text) returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('accounts',(select jsonb_agg(to_jsonb(a) order by id) from public.accounts a where user_id=p_uid),
 'bank',(select jsonb_agg(to_jsonb(t) order by id) from public.transactions t where user_id=p_uid),
 'other_trades',(select jsonb_agg(to_jsonb(t) order by id) from public.investment_transactions t where user_id=p_uid and (account_id=p_aid and portfolio_id=p_pid and symbol=p_sym and type in('buy','sell')) is not true),
 'other_holdings',(select jsonb_agg(to_jsonb(h) order by id) from public.holdings h where user_id=p_uid and (portfolio_id=p_pid and symbol=p_sym) is not true),
 'other_lots',(select jsonb_agg(to_jsonb(l) order by id) from public.investment_cost_lots l where user_id=p_uid and (portfolio_id=p_pid and symbol=p_sym) is not true),
 'actions',(select jsonb_agg(to_jsonb(c) order by id) from public.corporate_action_events c where user_id=p_uid),
 'snapshots',(select jsonb_agg(to_jsonb(s) order by id) from public.broker_statement_snapshots s where user_id=p_uid),
 'capital',public.verified_bundle_capital(p_aid,'SAR'));
$$;
revoke all on function public.split_ledger_other_state(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
create function public.split_ledger_correction_kernel(p_source uuid,p_anchor uuid,p_request uuid,p_review_hash text,p_write boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();s public.exact_split_source_evidence%rowtype;j public.exact_split_ledger_corrections%rowtype;
 st jsonb;after_st jsonb;other_st jsonb;proof jsonb;summ jsonb;avg jsonb;f jsonb;link jsonb;r jsonb;l jsonb;norm jsonb;lot_fact jsonb;
 trade_id uuid;lot_id uuid;source_id uuid;seen uuid[]:='{}';expected_lots jsonb:='[]';trade_plan jsonb:='[]';lot_plan jsonb:='[]';
 newqty numeric;newcost numeric;newgross numeric;rawpx numeric;newdate date;cash numeric;oldqty numeric;targetqty numeric;
 avgfinite text;review_hash text;trade_diffs int:=0;lot_diffs int:=0;consumed int:=0; n int;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_source is null or p_anchor is null or p_request is null then raise exception 'Explicit source, anchor and request IDs required.';end if;
 select * into s from public.exact_split_source_evidence c where c.id=p_source and c.user_id=uid and not exists(select 1 from public.exact_split_source_revocations r where r.commit_id=c.id);
 if not found then raise exception 'Active owned split source evidence required.';end if;
 select a.balance into cash from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=s.account_id and p.id=s.portfolio_id and a.user_id=uid and p.user_id=uid and a.type='Investment' and a.currency='SAR' and p.currency='USD' and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null for update of a,p;
 if not found or exists(select 1 from public.exact_split_source_revocations rev where rev.commit_id=s.id) or not exists(select 1 from public.reconciliation_adjustments a where a.id=p_anchor and a.user_id=uid and a.entity_type='account' and a.entity_id=s.account_id and a.effective_date=timezone('Asia/Riyadh',now())::date and a.mechanism='reconcile_balance' and a.status in('applied','noop') and a.reversed_by_adjustment_id is null and a.actual_value=cash) then raise exception 'Current independently reconciled cash anchor required.';end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(timezone('Asia/Riyadh',now()),'YYYY-MM')) then raise exception 'Current period locked.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=s.account_id and portfolio_id=s.portfolio_id and symbol=s.symbol and type in('buy','sell') order by id for update;
 perform 1 from public.investment_cost_lots where user_id=uid and portfolio_id=s.portfolio_id and symbol=s.symbol order by id for update;
 perform 1 from public.holdings where user_id=uid and portfolio_id=s.portfolio_id and symbol=s.symbol for update;
 st:=public.split_ledger_state(uid,s.account_id,s.portfolio_id,s.symbol);
 select * into j from public.exact_split_ledger_corrections c where c.user_id=uid and c.source_commit_id=s.id;
 if found then
  if j.id<>p_request or j.anchor_id<>p_anchor or j.expected_cash<>cash or j.reviewed_hash is distinct from p_review_hash or j.after_state is distinct from st or exists(select 1 from public.exact_split_ledger_reversals r where r.correction_id=j.id) then raise exception 'Existing, stale or reversed correction; no duplicate apply.';end if;
  return j.exact_basis||jsonb_build_object('ok',true,'already_recorded',true,'id',j.id,'ledger_corrected',true);
 end if;
 if st->'rows' is distinct from s.original_rows or st->'actions' is distinct from coalesce(s.original_actions,'null'::jsonb) then raise exception 'Split source claim stale; exact raw ledger/action re-review required.';end if;
 if st->'holding' is null or st->'holding'='null'::jsonb or st->'holding'->>'unrealized_pnl' is not null then raise exception 'Single holding with no authoritative unrealized cache required.';end if;
 proof:=public.preview_exact_split_source_evidence(s.source_events,s.action);
 if proof is distinct from s.exact_proof then raise exception 'Immutable source replay differs.';end if;
 summ:=proof->'normalized_summary';avg:=summ->'wac_average';
 targetqty:=(summ->>'quantity')::numeric;
 if (st->'holding'->>'quantity')::numeric is distinct from targetqty then raise exception 'Confirmed holding quantity mismatch.';end if;
 -- Exact original unit trades: price/date/gross may be restored, quantity never transformed.
 for link in select value from jsonb_array_elements(s.legacy_links) loop
  source_id:=(link->>'source_id')::uuid;trade_id:=(link->>'legacy_id')::uuid;
  if trade_id=any(seen) then raise exception 'Duplicate source identity.';end if;seen:=array_append(seen,trade_id);
  select value into f from jsonb_array_elements(s.source_events) where value->>'id'=source_id::text;
  if not found then raise exception 'Missing original source fact.';end if;
  select value into r from jsonb_array_elements(st->'rows') where value->>'id'=trade_id::text;
  if not found or r->>'type' is distinct from f->>'type' or (r->>'quantity')::numeric is distinct from (f->>'quantity')::numeric or r->>'currency'<>'USD' or r->>'verified_trade_history_repair_id' is not null then raise exception 'Raw source identity changed.';end if;
  if exists(select 1 from public.period_locks where user_id=uid and year_month in(left(r->>'date',7),left(f->>'trade_date',7))) then raise exception 'Historical period locked.';end if;
  newdate:=(f->>'trade_date')::date;rawpx:=(f->>'price')::numeric;newgross:=rawpx*(f->>'quantity')::numeric;
  if r->>'date'<>newdate::text or (r->>'price')::numeric<>rawpx or (r->>'total')::numeric<>newgross then
   trade_plan:=trade_plan||jsonb_build_array(jsonb_build_object('id',trade_id,'date',newdate::text,'price',rawpx::text,'total',newgross::text));
   trade_diffs:=trade_diffs+1;
  end if;
 end loop;
 if cardinality(seen)<>jsonb_array_length(st->'rows') then raise exception 'Complete original source identity required.';end if;
 -- Every expected positive lot must have precisely one existing source row.
 for lot_fact in select value from jsonb_array_elements(summ->'lots') loop
  select (value->>'legacy_id')::uuid into trade_id from jsonb_array_elements(s.legacy_links) where value->>'source_id'=lot_fact->>'execution_id';
  if not found or (select count(*) from jsonb_array_elements(st->'lots') x where x->>'source_transaction_id'=trade_id::text)<>1 then raise exception 'Expected normalized FIFO lot identity missing or ambiguous.';end if;
  expected_lots:=expected_lots||jsonb_build_array(jsonb_build_object('trade_id',trade_id,'qty',lot_fact->>'quantity','cost',lot_fact->>'unit_basis_usd'));
 end loop;
 -- All old lots must bind to a proven source buy. Fully consumed lots remain
 -- with exact normalized cost/date and zero units; never delete or create IDs.
 for l in select value from jsonb_array_elements(st->'lots') loop
  lot_id:=(l->>'id')::uuid;trade_id:=(l->>'source_transaction_id')::uuid;
  if trade_id is null or l->>'book_currency'<>'USD' or (select count(*) from jsonb_array_elements(st->'lots') x where x->>'source_transaction_id'=trade_id::text)<>1 then raise exception 'Unproven or ambiguous legacy lot source.';end if;
  select (value->>'source_id')::uuid into source_id from jsonb_array_elements(s.legacy_links) where value->>'legacy_id'=trade_id::text;
  if not found then raise exception 'Lot source not in complete proof.';end if;
  select value into norm from jsonb_array_elements(summ->'facts') where value->>'id'=source_id::text and value->>'type'='buy';
  if not found then raise exception 'Lot does not link to source buy.';end if;
  select value into lot_fact from jsonb_array_elements(expected_lots) where value->>'trade_id'=trade_id::text;
  if found then newqty:=(lot_fact->>'qty')::numeric;newcost:=(lot_fact->>'cost')::numeric;
  else newqty:=0;newcost:=(norm->>'displayed_price_usd')::numeric; if (l->>'quantity_remaining')::numeric<>0 then consumed:=consumed+1;end if;end if;
  newdate:=(norm->>'trade_date')::date;
  if newqty<>round(newqty,6) or newcost<>round(newcost,4) then raise exception 'Exact normalized lot would exceed stored quantity/cost scale.';end if;
  if (l->>'quantity_remaining')::numeric<>newqty or (l->>'cost_per_share')::numeric<>newcost or (l->>'acquisition_date')::date<>newdate then
   lot_plan:=lot_plan||jsonb_build_array(jsonb_build_object('id',lot_id,'qty',newqty::text,'cost',newcost::text,'date',newdate::text));
   lot_diffs:=lot_diffs+1;
  end if;
 end loop;
 begin avgfinite:=public.exact_split_finite_decimal((avg->>'numerator')::numeric,1,(avg->>'denominator')::numeric);
 exception when others then if sqlerrm not like 'Non-terminating split normalized decimal%' then raise;end if;avgfinite:=null;end;
 review_hash:=encode(sha256(convert_to(jsonb_build_object('source',p_source,'anchor',p_anchor,'request',p_request,'cash',cash::text,'state',st,'source_proof',proof)::text,'UTF8')),'hex');
 if p_write and p_review_hash is distinct from review_hash then raise exception 'Stale review fingerprint; preview again.';end if;
 summ:=jsonb_build_object('currency','USD','quantity',targetqty::text,'fifo_realized_exact_usd',summ->>'fifo_realized_exact_usd','wac_basis',summ->'wac_basis','wac_average',avg,'finite_exact_wac',avgfinite,'numeric_avg_cache_authoritative',avgfinite is not null,'trade_differences',trade_diffs,'lot_differences',lot_diffs,'consumed_lots_retained_zero',consumed,'source_reported_net_cash_sar',summ->>'source_reported_net_cash_sar','unclassified_sar',summ->>'unclassified_difference_sar','net_realized','unavailable','corporate_action_reapplied',false,'cash_delta','0');
 if not p_write then return summ||jsonb_build_object('ok',true,'id',p_request,'symbol',s.symbol,'review_hash',review_hash,'ledger_corrected',false);end if;
 other_st:=public.split_ledger_other_state(uid,s.account_id,s.portfolio_id,s.symbol);
 for r in select value from jsonb_array_elements(trade_plan) loop update public.investment_transactions set date=r->>'date',price=(r->>'price')::numeric,total=(r->>'total')::numeric where id=(r->>'id')::uuid and user_id=uid;end loop;
 for l in select value from jsonb_array_elements(lot_plan) loop update public.investment_cost_lots set quantity_remaining=(l->>'qty')::numeric,cost_per_share=(l->>'cost')::numeric,acquisition_date=(l->>'date')::date where id=(l->>'id')::uuid and user_id=uid;end loop;
 update public.holdings set avg_cost=case when avgfinite is null then avg_cost else avgfinite::numeric end,realized_pnl=(summ->>'fifo_realized_exact_usd')::numeric where user_id=uid and portfolio_id=s.portfolio_id and symbol=s.symbol;
 after_st:=public.split_ledger_state(uid,s.account_id,s.portfolio_id,s.symbol);
 if public.split_ledger_other_state(uid,s.account_id,s.portfolio_id,s.symbol) is distinct from other_st or after_st->'actions' is distinct from st->'actions' or jsonb_array_length(after_st->'lots')<>jsonb_array_length(st->'lots') or jsonb_array_length(after_st->'rows')<>jsonb_array_length(st->'rows') or
  (select sum(quantity_remaining) from public.investment_cost_lots where user_id=uid and portfolio_id=s.portfolio_id and symbol=s.symbol)<>targetqty or
  (select count(*) from public.investment_cost_lots where user_id=uid and portfolio_id=s.portfolio_id and symbol=s.symbol and quantity_remaining>0)<>jsonb_array_length(expected_lots) or
  ((after_st->'holding')-'avg_cost'-'realized_pnl'-'updated_at') is distinct from ((st->'holding')-'avg_cost'-'realized_pnl'-'updated_at') then raise exception 'Economic or untouched state invariant failed.';end if;
 if exists(select 1 from jsonb_array_elements(after_st->'rows') a where not exists(select 1 from jsonb_array_elements(st->'rows') b where (a-'date'-'price'-'total'-'updated_at')=(b-'date'-'price'-'total'-'updated_at'))) or exists(select 1 from jsonb_array_elements(after_st->'lots') a where not exists(select 1 from jsonb_array_elements(st->'lots') b where (a-'acquisition_date'-'quantity_remaining'-'cost_per_share'-'updated_at')=(b-'acquisition_date'-'quantity_remaining'-'cost_per_share'-'updated_at'))) then raise exception 'Historical row IDs or unrelated fields changed.';end if;
 if exists(select 1 from jsonb_array_elements(trade_plan) p where not exists(select 1 from jsonb_array_elements(after_st->'rows') a where a->>'id'=p->>'id' and a->>'date'=p->>'date' and (a->>'price')::numeric=(p->>'price')::numeric and (a->>'total')::numeric=(p->>'total')::numeric)) or exists(select 1 from jsonb_array_elements(lot_plan) p where not exists(select 1 from jsonb_array_elements(after_st->'lots') a where a->>'id'=p->>'id' and a->>'acquisition_date'=p->>'date' and (a->>'quantity_remaining')::numeric=(p->>'qty')::numeric and (a->>'cost_per_share')::numeric=(p->>'cost')::numeric)) or (after_st->'holding'->>'realized_pnl')::numeric<>(summ->>'fifo_realized_exact_usd')::numeric or (avgfinite is not null and (after_st->'holding'->>'avg_cost')::numeric<>avgfinite::numeric) then raise exception 'Exact target values not persisted.';end if;
 insert into public.exact_split_ledger_corrections(id,user_id,source_commit_id,account_id,portfolio_id,symbol,anchor_id,expected_cash,reviewed_hash,before_state,after_state,exact_basis) values(p_request,uid,s.id,s.account_id,s.portfolio_id,s.symbol,p_anchor,cash,review_hash,st,after_st,summ);
 return summ||jsonb_build_object('ok',true,'id',p_request,'symbol',s.symbol,'ledger_corrected',true,'unrelated_financial_fingerprint_unchanged',true);
end;$$;
revoke all on function public.split_ledger_correction_kernel(uuid,uuid,uuid,text,boolean) from public,anon,authenticated,service_role;
create function public.preview_exact_split_ledger_correction(p_source uuid,p_anchor uuid,p_request uuid) returns jsonb language sql security definer set search_path='' as $$select public.split_ledger_correction_kernel(p_source,p_anchor,p_request,null,false)$$;
create function public.commit_exact_split_ledger_correction(p_source uuid,p_anchor uuid,p_request uuid,p_review_hash text) returns jsonb language sql security definer set search_path='' as $$select public.split_ledger_correction_kernel(p_source,p_anchor,p_request,p_review_hash,true)$$;
revoke all on function public.preview_exact_split_ledger_correction(uuid,uuid,uuid),public.commit_exact_split_ledger_correction(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.preview_exact_split_ledger_correction(uuid,uuid,uuid),public.commit_exact_split_ledger_correction(uuid,uuid,uuid,text) to authenticated;
-- Reversal separately verifies the exact successor state. It restores exact
-- historical fields and keeps current cash/action/market mark unchanged.
create function public.split_ledger_reversal_kernel(p_correction uuid,p_anchor uuid,p_request uuid,p_reason text,p_review_hash text,p_write boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();j public.exact_split_ledger_corrections%rowtype;rprev public.exact_split_ledger_reversals%rowtype;st jsonb;restored jsonb;other_st jsonb;r jsonb;l jsonb;cash numeric;fingerprint text;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_request is null or p_reason is null or length(trim(p_reason)) not between 8 and 500 then raise exception 'Explicit audited reversal reason required.';end if;
 select * into j from public.exact_split_ledger_corrections where id=p_correction and user_id=uid;if not found then raise exception 'Owned applied correction required.';end if;
 select a.balance into cash from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=j.account_id and p.id=j.portfolio_id and a.user_id=uid and p.user_id=uid and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null for update of a,p;
 if not found or not exists(select 1 from public.reconciliation_adjustments a where id=p_anchor and user_id=uid and entity_type='account' and entity_id=j.account_id and effective_date=timezone('Asia/Riyadh',now())::date and actual_value=cash and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null) then raise exception 'Current independent cash anchor required.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=j.account_id and portfolio_id=j.portfolio_id and symbol=j.symbol and type in('buy','sell') order by id for update;
 perform 1 from public.investment_cost_lots where user_id=uid and portfolio_id=j.portfolio_id and symbol=j.symbol order by id for update;
 perform 1 from public.holdings where user_id=uid and portfolio_id=j.portfolio_id and symbol=j.symbol for update;
 st:=public.split_ledger_state(uid,j.account_id,j.portfolio_id,j.symbol);
 select * into rprev from public.exact_split_ledger_reversals where correction_id=j.id and user_id=uid;
 if found then if rprev.id<>p_request or rprev.reviewed_hash is distinct from p_review_hash or rprev.restored_state is distinct from st or rprev.reason<>trim(p_reason) then raise exception 'Conflicting reversal retry.';end if;return jsonb_build_object('ok',true,'already_reversed',true,'cash_delta','0');end if;
 if st is distinct from j.after_state then raise exception 'Applied successor stale; no reversal.';end if;
 if exists(select 1 from jsonb_array_elements(j.before_state->'rows') b where exists(select 1 from public.period_locks where user_id=uid and year_month=left(b->>'date',7))) or exists(select 1 from jsonb_array_elements(j.after_state->'rows') b where exists(select 1 from public.period_locks where user_id=uid and year_month=left(b->>'date',7))) then raise exception 'Historical period locked.';end if;
 fingerprint:=encode(sha256(convert_to(jsonb_build_object('correction',p_correction,'anchor',p_anchor,'request',p_request,'reason',trim(p_reason),'cash',cash::text,'state',st)::text,'UTF8')),'hex');
 if not p_write then return jsonb_build_object('ok',true,'id',p_request,'symbol',j.symbol,'review_hash',fingerprint,'cash_delta','0','source_only_restored',false);end if;
 if p_review_hash is distinct from fingerprint then raise exception 'Stale reversal review; preview again.';end if;
 other_st:=public.split_ledger_other_state(uid,j.account_id,j.portfolio_id,j.symbol);
 for r in select value from jsonb_array_elements(j.before_state->'rows') loop update public.investment_transactions set date=r->>'date',price=(r->>'price')::numeric,total=(r->>'total')::numeric where id=(r->>'id')::uuid and user_id=uid and (date,price,total) is distinct from (r->>'date',(r->>'price')::numeric,(r->>'total')::numeric);end loop;
 for l in select value from jsonb_array_elements(j.before_state->'lots') loop update public.investment_cost_lots set quantity_remaining=(l->>'quantity_remaining')::numeric,cost_per_share=(l->>'cost_per_share')::numeric,acquisition_date=(l->>'acquisition_date')::date where id=(l->>'id')::uuid and user_id=uid and (quantity_remaining,cost_per_share,acquisition_date) is distinct from ((l->>'quantity_remaining')::numeric,(l->>'cost_per_share')::numeric,(l->>'acquisition_date')::date);end loop;
 update public.holdings set avg_cost=(j.before_state->'holding'->>'avg_cost')::numeric,realized_pnl=(j.before_state->'holding'->>'realized_pnl')::numeric where user_id=uid and portfolio_id=j.portfolio_id and symbol=j.symbol;
 restored:=public.split_ledger_state(uid,j.account_id,j.portfolio_id,j.symbol);
 if public.split_ledger_other_state(uid,j.account_id,j.portfolio_id,j.symbol) is distinct from other_st or restored->'actions' is distinct from j.before_state->'actions' or ((restored->'holding')-'updated_at') is distinct from ((j.before_state->'holding')-'updated_at') or
 (select jsonb_agg(value-'updated_at' order by value->>'id') from jsonb_array_elements(restored->'rows')) is distinct from (select jsonb_agg(value-'updated_at' order by value->>'id') from jsonb_array_elements(j.before_state->'rows')) or
 (select jsonb_agg(value-'updated_at' order by value->>'id') from jsonb_array_elements(restored->'lots')) is distinct from (select jsonb_agg(value-'updated_at' order by value->>'id') from jsonb_array_elements(j.before_state->'lots')) then raise exception 'Restoration invariant failed.';end if;
 insert into public.exact_split_ledger_reversals(id,correction_id,user_id,anchor_id,reviewed_hash,restored_state,reason) values(p_request,j.id,uid,p_anchor,fingerprint,restored,trim(p_reason));
 return jsonb_build_object('ok',true,'id',p_request,'cash_delta','0','source_only_restored',true,'unrelated_financial_fingerprint_unchanged',true);
end;$$;
revoke all on function public.split_ledger_reversal_kernel(uuid,uuid,uuid,text,text,boolean) from public,anon,authenticated,service_role;
create function public.preview_exact_split_ledger_reversal(p_correction uuid,p_anchor uuid,p_request uuid,p_reason text) returns jsonb language sql security definer set search_path='' as $$select public.split_ledger_reversal_kernel(p_correction,p_anchor,p_request,p_reason,null,false)$$;
create function public.reverse_exact_split_ledger_correction(p_correction uuid,p_anchor uuid,p_request uuid,p_reason text,p_review_hash text) returns jsonb language sql security definer set search_path='' as $$select public.split_ledger_reversal_kernel(p_correction,p_anchor,p_request,p_reason,p_review_hash,true)$$;
revoke all on function public.preview_exact_split_ledger_reversal(uuid,uuid,uuid,text),public.reverse_exact_split_ledger_correction(uuid,uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.preview_exact_split_ledger_reversal(uuid,uuid,uuid,text),public.reverse_exact_split_ledger_correction(uuid,uuid,uuid,text,text) to authenticated;
create function public.block_active_split_ledger_source_revocation() returns trigger language plpgsql security definer set search_path='' as $$begin
 if exists(select 1 from public.exact_split_ledger_corrections c where c.source_commit_id=new.commit_id and not exists(select 1 from public.exact_split_ledger_reversals r where r.correction_id=c.id)) then raise exception 'Reverse applied split ledger correction before revoking source.';end if;return new;
end;$$;
revoke execute on function public.block_active_split_ledger_source_revocation() from public,anon,authenticated,service_role;
create trigger split_ledger_source_revoke_guard before insert on public.exact_split_source_revocations for each row execute function public.block_active_split_ledger_source_revocation();
-- Exact canonical rational basis read, not a net-RoI or current market mark.
-- This read calls owner-scoped historical state, never writes. Market quote
-- refresh changing only current price/value/unrealized does not stale history.
create function public.read_exact_split_ledger_basis(p_portfolio uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid();j public.exact_split_ledger_corrections%rowtype;st jsonb;out_rows jsonb:='[]';s public.exact_split_source_evidence%rowtype;r public.exact_split_ledger_reversals%rowtype;
begin
 if uid is null or not exists(select 1 from public.investment_portfolios p join public.accounts a on a.id=p.account_id where p.id=p_portfolio and p.user_id=uid and a.user_id=uid and nullif(trim(coalesce(p.owner,'')),'') is null and nullif(trim(coalesce(a.owner,'')),'') is null) then raise exception 'Owned personal portfolio required.';end if;
 for j in select * from public.exact_split_ledger_corrections c where c.user_id=uid and c.portfolio_id=p_portfolio order by c.symbol loop
  select * into s from public.exact_split_source_evidence where id=j.source_commit_id and user_id=uid and not exists(select 1 from public.exact_split_source_revocations rv where rv.commit_id=j.source_commit_id);
  if not found then continue;end if;
  st:=public.split_ledger_state(uid,j.account_id,p_portfolio,j.symbol);
  select * into r from public.exact_split_ledger_reversals where correction_id=j.id and user_id=uid;
  if found then
   out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',j.symbol,'state',case when st->'rows'=r.restored_state->'rows' and st->'lots'=r.restored_state->'lots' and st->'actions' is not distinct from r.restored_state->'actions' then 'reversed_source_only' else 'stale' end,'source_commit',s.id));continue;
  end if;
  if st->'rows' is distinct from j.after_state->'rows' or st->'lots' is distinct from j.after_state->'lots' or st->'actions' is distinct from j.after_state->'actions' or (st->'holding'->>'quantity',st->'holding'->>'avg_cost',st->'holding'->>'realized_pnl') is distinct from (j.after_state->'holding'->>'quantity',j.after_state->'holding'->>'avg_cost',j.after_state->'holding'->>'realized_pnl') then
   out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',j.symbol,'state','stale'));continue;
  end if;
  out_rows:=out_rows||jsonb_build_array(j.exact_basis||jsonb_build_object('symbol',j.symbol,'state','verified_split_adjusted_gross_basis','correction_id',j.id,'source_commit_id',s.id,'source_basis','verified_split_adjusted_source_facts','current_market_value','unavailable','portfolio_roi','unavailable'));
 end loop;
 return out_rows;
end;$$;
revoke all on function public.read_exact_split_ledger_basis(uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_exact_split_ledger_basis(uuid) to authenticated;

-- Extend the one canonical gross reader, preserving all earlier source-group
-- and native readers. Split-normalized facts enter only after exact ledger CAS
-- proves raw fields and positive lots corrected (never a net realized claim).
alter function public.read_exact_execution_evidence_scope(uuid) rename to read_pre_split_ledger_correction_scope;
create function public.read_exact_execution_evidence_scope(p_portfolio uuid) returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();base jsonb;corrections jsonb;r jsonb;b jsonb;s public.exact_split_source_evidence%rowtype;summary jsonb;events jsonb;out_rows jsonb:='[]';
begin
 base:=public.read_pre_split_ledger_correction_scope(p_portfolio);
 corrections:=public.read_exact_split_ledger_basis(p_portfolio);
 for r in select value from jsonb_array_elements(base->'symbols') loop
  select value into b from jsonb_array_elements(corrections) where value->>'symbol'=r->>'symbol';
  if not found then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  if b->>'state'='stale' then out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',r->>'symbol','state','incomplete','actualLedgerClosed',false,'reason','Split-adjusted ledger correction changed; exact replay requires re-review.'));continue;end if;
  if b->>'state'='reversed_source_only' then out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',r->>'symbol','state','incomplete','actualLedgerClosed',false,'reason','Audited split ledger correction reversed; original source evidence retained only.'));continue;end if;
  if b->>'state' is distinct from 'verified_split_adjusted_gross_basis' then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  select * into s from public.exact_split_source_evidence where id=(b->>'source_commit_id')::uuid and user_id=uid and portfolio_id=p_portfolio;
  if not found then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  summary:=s.exact_proof->'normalized_summary';
  select jsonb_agg(jsonb_build_object('id',x->>'id','sourceHash',x->>'source_hash','date',x->>'trade_date','time',x->>'trade_time','rank',(x->>'rank')::int,'type',x->>'type','quantity',x->>'quantity','displayedPriceUsd',x->>'displayed_price_usd','sourceReportedCashSar',abs((x->>'source_reported_signed_sar')::numeric)::text) order by x->>'trade_date',(x->>'rank')::int) into events from jsonb_array_elements(summary->'facts') x;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',s.symbol,'state','verified_gross_basis','auditId',b->>'correction_id','fifoRealizedExactUsd',summary->>'fifo_realized_exact_usd','finalQuantity',summary->>'quantity','executionRows',events,'exactBasisSource','verified_split_adjusted_source_facts','expectedWacBasis',summary->'wac_basis','expectedWacAverage',summary->'wac_average','numericAverageCacheAuthoritative',(b->>'numeric_avg_cache_authoritative')::boolean,'ledgerSplitCorrectionApplied',true,'actualLedgerClosed',false));
 end loop;return jsonb_set(base,'{symbols}',out_rows);
end;$$;
revoke all on function public.read_exact_execution_evidence_scope(uuid) from public,anon,service_role;
grant execute on function public.read_exact_execution_evidence_scope(uuid) to authenticated;

-- Native statement cash membership for the corrected raw source rows. Quantity
-- stays original execution units (not the normalized split units), and exact
-- cash is sourced directly, never calculated from a USD price or FX rate.
create function public.read_exact_split_trade_settlement_scope(p_portfolio uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid();b jsonb;s public.exact_split_source_evidence%rowtype;link jsonb;e jsonb;facts jsonb:='[]';aid uuid;
begin
 select a.id into aid from public.investment_portfolios p join public.accounts a on a.id=p.account_id where p.id=p_portfolio and p.user_id=uid and a.user_id=uid and a.type='Investment' and a.currency='SAR' and p.currency='USD' and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null;
 if not found then raise exception 'Owned personal USD portfolio and SAR broker required.';end if;
 for b in select value from jsonb_array_elements(public.read_exact_split_ledger_basis(p_portfolio)) where value->>'state'='verified_split_adjusted_gross_basis' loop
  select * into s from public.exact_split_source_evidence x where x.id=(b->>'source_commit_id')::uuid and x.user_id=uid and x.account_id=aid and x.portfolio_id=p_portfolio;
  if not found then raise exception 'Source proof scope changed.';end if;
  for link in select value from jsonb_array_elements(s.legacy_links) loop
   select value into e from jsonb_array_elements(s.source_events) where value->>'id'=link->>'source_id';
   if not found then raise exception 'Raw source fact unavailable.';end if;
   facts:=facts||jsonb_build_array(jsonb_build_object('sourceId',e->>'id','legacyId',link->>'legacy_id','sourceHash',e->>'source_hash','accountId',aid,'portfolioId',p_portfolio,'symbol',s.symbol,'date',e->>'trade_date','type',e->>'type','quantity',e->>'quantity','cashAmount',e->>'cash_sar','cashCurrency','SAR','authority','immutable_split_adjusted_raw_source'));
  end loop;
 end loop;
 return jsonb_build_object('portfolioId',p_portfolio,'accountId',aid,'facts',facts,'sourceAuthority','immutable_split_adjusted_raw_source','completeAccountCash',false,'netRealized','unavailable');
end;$$;
revoke all on function public.read_exact_split_trade_settlement_scope(uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_exact_split_trade_settlement_scope(uuid) to authenticated;

-- Existing source audit remains usable after an exact successor correction or
-- audited reversal. It must not misleadingly report stale solely because the
-- original raw rows were corrected by this verified immutable successor.
alter function public.list_exact_split_source_evidence() rename to list_pre_split_ledger_source_evidence;
create function public.list_exact_split_source_evidence() returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();base jsonb;r jsonb;b jsonb;j record;out_rows jsonb:='[]';
begin
 base:=public.list_pre_split_ledger_source_evidence();
 for r in select value from jsonb_array_elements(base) loop
  select c.portfolio_id,c.source_commit_id into j from public.exact_split_ledger_corrections c where c.user_id=uid and c.source_commit_id=(r->>'id')::uuid;
  if not found or (r->>'revoked')::boolean then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  select value into b from jsonb_array_elements(public.read_exact_split_ledger_basis(j.portfolio_id)) where value->>'symbol'=r->>'symbol';
  if not found then out_rows:=out_rows||jsonb_build_array(r);continue;end if;
  out_rows:=out_rows||jsonb_build_array(r||jsonb_build_object('fresh',b->>'state' in('verified_split_adjusted_gross_basis','reversed_source_only'),'ledger_corrected',b->>'state'='verified_split_adjusted_gross_basis','ledger_reversed',b->>'state'='reversed_source_only'));
 end loop;return out_rows;
end;$$;
revoke all on function public.list_exact_split_source_evidence() from public,anon,service_role;
grant execute on function public.list_exact_split_source_evidence() to authenticated;
commit;
