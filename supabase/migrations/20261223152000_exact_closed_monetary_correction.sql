-- Source-verified closed ordinary trade correction, preview and reversal.
-- Source gross basis and actual reported SAR settlement are distinct. No
-- reconciliation plug, external funding, account/asset value or quantity change.
create table public.exact_closed_monetary_repairs(
 id uuid primary key references public.exact_execution_evidence_commits(id) on delete restrict,
 batch_id uuid not null,user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),symbol text not null,
 original_plan jsonb not null,before_trades jsonb not null,after_trades jsonb not null,before_lots jsonb not null,after_lots jsonb not null,before_holding jsonb not null,after_holding jsonb not null,
 gross_delta_usd numeric not null,source_settlement_sar numeric not null,unclassified_reference_delta_sar numeric not null,created_at timestamptz not null default now()
);
create table public.exact_closed_monetary_reversals(
 repair_id uuid primary key references public.exact_closed_monetary_repairs(id) on delete restrict,user_id uuid not null references auth.users(id),batch_id uuid not null,restored_trades jsonb not null,restored_lots jsonb not null,restored_holding jsonb not null,created_at timestamptz not null default now()
);
alter table public.exact_closed_monetary_repairs enable row level security;
alter table public.exact_closed_monetary_reversals enable row level security;
revoke all on public.exact_closed_monetary_repairs,public.exact_closed_monetary_reversals from public,anon,authenticated,service_role;
grant select on public.exact_closed_monetary_repairs,public.exact_closed_monetary_reversals to authenticated;
create policy own_closed_repair on public.exact_closed_monetary_repairs for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_execution_evidence_commits j where j.id=exact_closed_monetary_repairs.id and j.user_id=(select auth.uid())));
create policy own_closed_reversal on public.exact_closed_monetary_reversals for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.exact_closed_monetary_repairs j where j.id=repair_id and j.user_id=(select auth.uid())));
create trigger exact_closed_repair_immutable before update or delete on public.exact_closed_monetary_repairs for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger exact_closed_reversal_immutable before update or delete on public.exact_closed_monetary_reversals for each row execute function public.deny_exact_execution_evidence_mutation();

create function public.apply_exact_closed_monetary_internal(p_batch uuid,p jsonb,p_preview boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();today date:=(timezone('Asia/Riyadh',now()))::date;aid uuid:=(p->>'account_id')::uuid;pid uuid:=(p->>'portfolio_id')::uuid;idv uuid:=(p->>'id')::uuid;anchor uuid:=(p->>'anchor_id')::uuid;
 cash numeric:=(p->>'expected_cash')::numeric;sym text:=p->>'symbol';summary jsonb;before_trades jsonb;after_trades jsonb;before_lots jsonb;after_lots jsonb;versions jsonb;after_versions jsonb;
 h public.holdings%rowtype;before_h jsonb;after_h jsonb;j public.exact_closed_monetary_repairs%rowtype;f jsonb;oldrow jsonb;newrow jsonb;lotrow record;changes jsonb:='[]';delta numeric:=0;hold_count int;cap numeric;result jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_preview is null or p_batch is null or idv is null or aid is null or pid is null or anchor is null or cash is null or cash::text in('NaN','Infinity','-Infinity') or jsonb_typeof(p->'expected_cash') is distinct from 'string' or sym is null or sym !~ '^[A-Z0-9.\-]{1,20}$' or p->>'statement_evidence_hash' is null or p->>'statement_evidence_hash' !~ '^[a-f0-9]{64}$' or p->>'reference_fx' is distinct from '3.75' or p->>'prior_audit_id' is not null or jsonb_typeof(p->'expected_changes') is distinct from 'array' or jsonb_array_length(p->'expected_changes')<1 or jsonb_typeof(p->'expected_lots') is distinct from 'array' or jsonb_typeof(p->'expected_old_realized') is distinct from 'string' or p->>'expected_old_realized' !~ '^-?\d{1,18}(\.\d{1,18})?$' then raise exception 'Exact closed ordinary correction scope required.';end if;
 perform 1 from public.accounts where id=aid and user_id=uid and type='Investment' and currency='SAR' and balance=cash and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned cash anchor mismatch.';end if;
 perform 1 from public.investment_portfolios where id=pid and user_id=uid and account_id=aid and currency='USD' and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned portfolio mismatch.';end if;
 select * into j from public.exact_closed_monetary_repairs where id=idv and user_id=uid;
 if found then
  if p_preview then raise exception 'Correction already applied; review audit before retry.';end if;
  if j.batch_id is distinct from p_batch or j.original_plan is distinct from p or exists(select 1 from public.exact_closed_monetary_reversals where repair_id=j.id) or exists(select 1 from public.exact_execution_evidence_revocations where commit_id=j.id) then raise exception 'Conflicting or reversed repair retry.';end if;
  if (select jsonb_agg(to_jsonb(t) order by id) from public.investment_transactions t where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell')) is distinct from j.after_trades or (select coalesce(jsonb_agg(to_jsonb(l) order by id),'[]') from public.investment_cost_lots l where user_id=uid and portfolio_id=pid and symbol=sym) is distinct from j.after_lots or (select to_jsonb(h0) from public.holdings h0 where user_id=uid and portfolio_id=pid and symbol=sym) is distinct from j.after_holding then raise exception 'Stale corrected state.';end if;
  return jsonb_build_object('ok',true,'already_applied',true,'id',idv,'cash_delta',0,'capital_delta',0);
 end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=anchor and user_id=uid and entity_type='account' and entity_id=aid and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=cash) then raise exception 'Current independent cash anchor required.';end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) or exists(select 1 from public.verified_trade_history_repairs where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and reversed_at is null) or exists(select 1 from public.exact_execution_evidence_commits where user_id=uid and portfolio_id=pid and symbol=sym) or exists(select 1 from public.corporate_action_events c where user_id=uid and portfolio_id=pid and status='applied' and (c.symbol=sym or c.linked_symbol=sym) and action_type not in('dividend_cash','dividend_drip')) then raise exception 'Locked, existing evidence or corporate-action scope.';end if;
 if exists(select 1 from jsonb_array_elements(p->'expected_changes') e where jsonb_typeof(e->'old_price') is distinct from 'string' or e->>'old_price' !~ '^-?\d{1,20}(\.\d{1,28})?$' or jsonb_typeof(e->'old_gross') is distinct from 'string' or e->>'old_gross' !~ '^-?\d{1,20}(\.\d{1,28})?$' or jsonb_typeof(e->'new_price') is distinct from 'string' or e->>'new_price' !~ '^\d{1,20}(\.\d{1,28})?$' or jsonb_typeof(e->'new_gross') is distinct from 'string' or e->>'new_gross' !~ '^\d{1,20}(\.\d{1,28})?$') then raise exception 'Exact finite monetary strings required.';end if;
 if exists(select 1 from jsonb_array_elements(p->'expected_lots') e where jsonb_typeof(e->'quantity_remaining') is distinct from 'string' or e->>'quantity_remaining' !~ '^\d{1,20}(\.\d{1,18})?$' or jsonb_typeof(e->'cost_per_share') is distinct from 'string' or e->>'cost_per_share' !~ '^\d{1,20}(\.\d{1,18})?$') then raise exception 'Exact finite lot strings required.';end if;
 summary:=public.preview_exact_execution_evidence(p->'events','3.75');
 if exists(select 1 from jsonb_array_elements(summary->'facts') e join public.exact_execution_evidence_facts q on q.user_id=uid and q.account_id=aid and q.source_hash=e->>'source_hash') or exists(select 1 from jsonb_array_elements(summary->'facts') e join public.investment_transactions t on t.user_id=uid and t.account_id=aid and t.verified_source_hash=e->>'source_hash') then raise exception 'Source fact already attached; never duplicate.';end if;
 if (summary->>'quantity')::numeric<>0 or jsonb_array_length(summary->'lots')<>0 then raise exception 'Only fully closed verified ordinary holdings.';end if;
 if exists(select 1 from jsonb_array_elements(summary->'facts') e join public.period_locks l on l.user_id=uid and l.year_month=substring(e->>'trade_date',1,7)) then raise exception 'Historical period locked.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell') order by id for update;
 select jsonb_object_agg(id::text,updated_at),jsonb_agg(to_jsonb(t) order by id) into versions,before_trades from public.investment_transactions t where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell');
 if versions is null or versions is distinct from p->'expected_versions' or jsonb_array_length(before_trades)<>jsonb_array_length(summary->'facts') then raise exception 'Complete ledger versions changed.';end if;
 for f in select value from jsonb_array_elements(summary->'facts') loop
  select value into oldrow from jsonb_array_elements(before_trades) where value->>'id'=f->>'id';
  if oldrow is null or oldrow->>'date' is distinct from f->>'trade_date' or oldrow->>'type' is distinct from f->>'type' or oldrow->>'currency' is distinct from 'USD' or (oldrow->>'quantity')::numeric is distinct from (f->>'quantity')::numeric or oldrow->>'verified_trade_history_repair_id' is not null or oldrow->>'verified_source_hash' is not null or (f->>'trade_date')::date>today then raise exception 'Source identity, date, quantity or scope mismatch.';end if;
  if (oldrow->>'price')::numeric is distinct from (f->>'displayed_price_usd')::numeric or (oldrow->>'total')::numeric is distinct from (f->>'price_basis_gross_usd')::numeric then
   if not exists(select 1 from jsonb_array_elements(p->'expected_changes') e where e->>'id'=f->>'id' and jsonb_typeof(e->'old_price')='string' and jsonb_typeof(e->'old_gross')='string' and jsonb_typeof(e->'new_price')='string' and jsonb_typeof(e->'new_gross')='string' and (e->>'old_price')::numeric=(oldrow->>'price')::numeric and (e->>'old_gross')::numeric=(oldrow->>'total')::numeric and (e->>'new_price')::numeric=(f->>'displayed_price_usd')::numeric and (e->>'new_gross')::numeric=(f->>'price_basis_gross_usd')::numeric) then raise exception 'Exact reviewed monetary difference absent.';end if;
   changes:=changes||jsonb_build_array(f);delta:=delta+(case when f->>'type'='buy' then -1 else 1 end)*((f->>'price_basis_gross_usd')::numeric-(oldrow->>'total')::numeric);
  end if;
 end loop;
 if jsonb_array_length(changes)<>jsonb_array_length(p->'expected_changes') then raise exception 'Extra or duplicate monetary changes.';end if;
 select count(*) into hold_count from public.holdings where user_id=uid and portfolio_id=pid and symbol=sym;
 if hold_count<>1 then raise exception 'Ambiguous closed holding.';end if;
 select * into h from public.holdings where user_id=uid and portfolio_id=pid and symbol=sym for update;
 if h.quantity<>0 or h.realized_pnl is distinct from (p->>'expected_old_realized')::numeric then raise exception 'Closed holding or realized cache changed.';end if;
 before_h:=to_jsonb(h);
 perform 1 from public.investment_cost_lots where user_id=uid and portfolio_id=pid and symbol=sym order by id for update;
 select coalesce(jsonb_agg(to_jsonb(l) order by id),'[]') into before_lots from public.investment_cost_lots l where user_id=uid and portfolio_id=pid and symbol=sym;
 if jsonb_array_length(before_lots)<>jsonb_array_length(p->'expected_lots') then raise exception 'Lot scope changed.';end if;
 for lotrow in select * from public.investment_cost_lots where user_id=uid and portfolio_id=pid and symbol=sym loop
  if not exists(select 1 from jsonb_array_elements(p->'expected_lots') e where e->>'id'=lotrow.id::text and e->>'source_transaction_id'=lotrow.source_transaction_id::text and jsonb_typeof(e->'quantity_remaining')='string' and (e->>'quantity_remaining')::numeric=lotrow.quantity_remaining and jsonb_typeof(e->'cost_per_share')='string' and (e->>'cost_per_share')::numeric=lotrow.cost_per_share and e->>'acquisition_date'=lotrow.acquisition_date::text) or lotrow.source_corporate_action_id is not null or lotrow.book_currency is distinct from 'USD' or not exists(select 1 from jsonb_array_elements(summary->'facts') e where e->>'id'=lotrow.source_transaction_id::text and e->>'type'='buy' and e->>'trade_date'=lotrow.acquisition_date::text and (e->>'displayed_price_usd')::numeric=lotrow.cost_per_share and lotrow.quantity_remaining<=(e->>'quantity')::numeric) then raise exception 'Unverified old lot lineage or current quantity.';end if;
 end loop;
 if (select count(distinct source_transaction_id) from public.investment_cost_lots where user_id=uid and portfolio_id=pid and symbol=sym)<>jsonb_array_length(before_lots) then raise exception 'Ambiguous old lot lineage.';end if;
 cap:=public.verified_bundle_capital(aid,'SAR');
 if p_preview then return jsonb_build_object('ok',true,'preview',true,'id',idv,'symbol',sym,'executions',jsonb_array_length(summary->'facts'),'monetary_changes',jsonb_array_length(changes),'lot_closures',jsonb_array_length(before_lots),'cash_delta',0,'capital_delta',0,'cash_before',cash::text,'capital_before',cap::text,'old_realized',p->>'expected_old_realized','new_realized',summary->>'fifo_realized_exact_usd','source_settlement_sar',summary->>'source_reported_net_cash_sar','reference_difference_sar',summary->>'unclassified_difference_sar','historical_cash_bridge','unavailable','net_realized','unavailable');end if;
 for f in select value from jsonb_array_elements(changes) loop
  select value into oldrow from jsonb_array_elements(before_trades) where value->>'id'=f->>'id';
  update public.investment_transactions set price=(f->>'displayed_price_usd')::numeric,total=(f->>'price_basis_gross_usd')::numeric where id=(f->>'id')::uuid and user_id=uid returning to_jsonb(investment_transactions) into newrow;
  if (oldrow-'price'-'total'-'updated_at') is distinct from (newrow-'price'-'total'-'updated_at') then raise exception 'Unexpected execution mutation.';end if;
 end loop;
 -- Source replay proves all these linked ordinary lots were consumed; retain
 -- their source transaction identities and historical per-share prices.
 update public.investment_cost_lots set quantity_remaining=0 where user_id=uid and portfolio_id=pid and symbol=sym and quantity_remaining<>0;
 update public.holdings set realized_pnl=(summary->>'fifo_realized_exact_usd')::numeric where user_id=uid and id=h.id returning to_jsonb(holdings) into after_h;
 if (before_h-'realized_pnl'-'updated_at') is distinct from (after_h-'realized_pnl'-'updated_at') then raise exception 'Unexpected holding change.';end if;
 select jsonb_object_agg(id::text,updated_at),jsonb_agg(to_jsonb(t) order by id) into after_versions,after_trades from public.investment_transactions t where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell');
 select coalesce(jsonb_agg(to_jsonb(l) order by id),'[]') into after_lots from public.investment_cost_lots l where user_id=uid and portfolio_id=pid and symbol=sym;
 if exists(select 1 from jsonb_array_elements(before_lots) b left join jsonb_array_elements(after_lots) a on a->>'id'=b->>'id' where (a-'quantity_remaining') is distinct from (b-'quantity_remaining') or (a->>'quantity_remaining')::numeric<>0) then raise exception 'Unexpected lot lineage change.';end if;
 result:=public.commit_exact_execution_evidence_internal(jsonb_set(p-'expected_changes'-'expected_lots'-'expected_old_realized','{expected_versions}',after_versions));
 if result->>'ok'<>'true' or (select balance from public.accounts where id=aid and user_id=uid) is distinct from cash or public.verified_bundle_capital(aid,'SAR') is distinct from cap then raise exception 'Cash/capital changed; rollback.';end if;
 insert into public.exact_closed_monetary_repairs(id,batch_id,user_id,account_id,portfolio_id,symbol,original_plan,before_trades,after_trades,before_lots,after_lots,before_holding,after_holding,gross_delta_usd,source_settlement_sar,unclassified_reference_delta_sar)
 values(idv,p_batch,uid,aid,pid,sym,p,before_trades,after_trades,before_lots,after_lots,before_h,after_h,delta,(summary->>'source_reported_net_cash_sar')::numeric,(summary->>'unclassified_difference_sar')::numeric);
 return jsonb_build_object('ok',true,'already_applied',false,'id',idv,'cash_delta',0,'capital_delta',0,'gross_basis_delta_usd',delta::text,'source_settlement_sar',summary->>'source_reported_net_cash_sar','reference_difference_sar',summary->>'unclassified_difference_sar','historical_cash_bridge','unavailable','net_realized','unavailable');
end;$$;
revoke all on function public.apply_exact_closed_monetary_internal(uuid,jsonb,boolean) from public,anon,authenticated,service_role;
-- Compare exact unrelated owner records before and after the whole batch; this
-- excludes only the proven closed ordinary rows themselves. Never mutate a
-- current broker mark, bank transaction, cash/capital anchor or dated ROI.
create function public.exact_closed_monetary_unchanged_facts(p_uid uuid,p_aid uuid,p_pid uuid,p_symbols text[]) returns jsonb
language sql volatile security definer set search_path='' as $$
 select jsonb_build_object(
 'accounts',(select jsonb_agg(to_jsonb(x) order by x.id) from public.accounts x where x.user_id=p_uid),
 'bank_transactions',(select jsonb_agg(to_jsonb(x) order by x.id) from public.transactions x where x.user_id=p_uid),
 'portfolios',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_portfolios x where x.user_id=p_uid),
 'unrelated_trades',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_transactions x where x.user_id=p_uid and not coalesce(x.account_id=p_aid and x.portfolio_id=p_pid and x.symbol=any(p_symbols) and x.type in('buy','sell'),false)),
 'unrelated_holdings',(select jsonb_agg(to_jsonb(x) order by x.id) from public.holdings x where x.user_id=p_uid and not coalesce(x.portfolio_id=p_pid and x.symbol=any(p_symbols),false)),
 'unrelated_lots',(select jsonb_agg(to_jsonb(x) order by x.id) from public.investment_cost_lots x where x.user_id=p_uid and not coalesce(x.portfolio_id=p_pid and x.symbol=any(p_symbols),false)),
 'anchors',(select jsonb_agg(to_jsonb(x) order by x.id) from public.reconciliation_adjustments x where x.user_id=p_uid),
 'broker_marks',(select jsonb_agg(to_jsonb(x) order by x.id) from public.broker_statement_snapshots x where x.user_id=p_uid),
 'prior_audits',(select jsonb_agg(to_jsonb(x) order by x.id) from public.verified_trade_history_repairs x where x.user_id=p_uid));
$$;
revoke all on function public.exact_closed_monetary_unchanged_facts(uuid,uuid,uuid,text[]) from public,anon,authenticated,service_role;
create function public.apply_exact_closed_monetary_batch_internal(p_batch uuid,p_plans jsonb,p_preview boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare p jsonb;first_plan jsonb;results jsonb:='[]';n int;uid uuid:=auth.uid();aid uuid;pid uuid;symbols text[];before_facts jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_batch is null or p_preview is null or jsonb_typeof(p_plans) is distinct from 'array' or jsonb_array_length(p_plans) not between 1 and 25 then raise exception 'Exact complete correction batch required.';end if;
 n:=jsonb_array_length(p_plans);first_plan:=p_plans->0;
 if (select count(distinct value->>'symbol') from jsonb_array_elements(p_plans))<>n or (select count(distinct value->>'id') from jsonb_array_elements(p_plans))<>n or exists(select 1 from jsonb_array_elements(p_plans) where value->>'account_id' is distinct from first_plan->>'account_id' or value->>'portfolio_id' is distinct from first_plan->>'portfolio_id' or value->>'anchor_id' is distinct from first_plan->>'anchor_id' or value->>'expected_cash' is distinct from first_plan->>'expected_cash') then raise exception 'Correction batch scope conflict.';end if;
 if (select count(*) from jsonb_array_elements(p_plans) p0 cross join lateral jsonb_array_elements(p0->'events'))<>(select count(distinct e->>'source_hash') from jsonb_array_elements(p_plans) p0 cross join lateral jsonb_array_elements(p0->'events') e) then raise exception 'Duplicate source events.';end if;
 if exists(select 1 from public.exact_closed_monetary_repairs where user_id=uid and batch_id=p_batch) and ((select count(*) from public.exact_closed_monetary_repairs where user_id=uid and batch_id=p_batch)<>n or exists(select 1 from jsonb_array_elements(p_plans) e left join public.exact_closed_monetary_repairs j on j.id=(e->>'id')::uuid and j.batch_id=p_batch and j.user_id=uid where j.id is null or j.original_plan is distinct from e)) then raise exception 'Conflicting immutable batch retry.';end if;
 aid:=(first_plan->>'account_id')::uuid;pid:=(first_plan->>'portfolio_id')::uuid;
 select array_agg(value->>'symbol' order by value->>'symbol') into symbols from jsonb_array_elements(p_plans);
 before_facts:=public.exact_closed_monetary_unchanged_facts(uid,aid,pid,symbols);
 for p in select value from jsonb_array_elements(p_plans) order by value->>'symbol' loop results:=results||jsonb_build_array(public.apply_exact_closed_monetary_internal(p_batch,p,p_preview));end loop;
 if public.exact_closed_monetary_unchanged_facts(uid,aid,pid,symbols) is distinct from before_facts then raise exception 'Unrelated financial data changed; rollback entire batch.';end if;
 return jsonb_build_object('ok',true,'rows',n,'preview',p_preview,'cash_delta',0,'capital_delta',0,'results',results,'historical_cash_bridge','unavailable');
end;$$;
revoke all on function public.apply_exact_closed_monetary_batch_internal(uuid,jsonb,boolean) from public,anon,authenticated,service_role;
create function public.preview_exact_closed_monetary_batch(p_batch uuid,p_plans jsonb) returns jsonb
language sql security definer set search_path='' as $$select public.apply_exact_closed_monetary_batch_internal(p_batch,p_plans,true);$$;
create function public.apply_exact_closed_monetary_batch(p_batch uuid,p_plans jsonb) returns jsonb
language sql security definer set search_path='' as $$select public.apply_exact_closed_monetary_batch_internal(p_batch,p_plans,false);$$;
revoke all on function public.preview_exact_closed_monetary_batch(uuid,jsonb), public.apply_exact_closed_monetary_batch(uuid,jsonb) from public,anon,service_role;
grant execute on function public.preview_exact_closed_monetary_batch(uuid,jsonb), public.apply_exact_closed_monetary_batch(uuid,jsonb) to authenticated;

-- Exact correction rollback restores original numeric fields and old remaining
-- lot quantities, keeping every original ID and both append-only audit journals.
create function public.reverse_exact_closed_monetary_internal(p_reversal uuid,p_original_batch uuid,p_anchor uuid,p_balance numeric,p_preview boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();today date:=(timezone('Asia/Riyadh',now()))::date;j public.exact_closed_monetary_repairs%rowtype;r public.exact_closed_monetary_reversals%rowtype;aid uuid;pid uuid;sym text;n int;done int;cap numeric;b jsonb;a jsonb;restored_trades jsonb;restored_lots jsonb;restored_h jsonb;symbols text[];before_facts jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_preview is null or p_reversal is null or p_original_batch is null or p_anchor is null or p_balance is null or p_balance::text in ('NaN','Infinity','-Infinity') then raise exception 'Exact reversal scope required.';end if;
 select count(*),min(account_id::text)::uuid,min(portfolio_id::text)::uuid into n,aid,pid from public.exact_closed_monetary_repairs where user_id=uid and batch_id=p_original_batch;
 if n<1 or n>25 or exists(select 1 from public.exact_closed_monetary_repairs where user_id=uid and batch_id=p_original_batch and (account_id<>aid or portfolio_id<>pid)) then raise exception 'Complete owned correction batch required.';end if;
 perform 1 from public.accounts where id=aid and user_id=uid and type='Investment' and currency='SAR' and balance=p_balance and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Current owned cash differs.';end if;
 perform 1 from public.investment_portfolios where id=pid and user_id=uid and account_id=aid and currency='USD' and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Current owned portfolio differs.';end if;
 select count(*) into done from public.exact_closed_monetary_reversals where user_id=uid and batch_id=p_reversal;
 if p_preview and done<>0 then raise exception 'Already reversed; review audit.';end if;
 if done not in(0,n) then raise exception 'Conflicting reversal retry.';end if;
 if done=0 and not exists(select 1 from public.reconciliation_adjustments where id=p_anchor and user_id=uid and entity_type='account' and entity_id=aid and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=p_balance) then raise exception 'Current independent cash anchor required.';end if;
 if done=0 and exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Current period locked.';end if;
 cap:=public.verified_bundle_capital(aid,'SAR');
 select array_agg(symbol order by symbol) into symbols from public.exact_closed_monetary_repairs where user_id=uid and batch_id=p_original_batch;
 before_facts:=public.exact_closed_monetary_unchanged_facts(uid,aid,pid,symbols);
 for j in select * from public.exact_closed_monetary_repairs where user_id=uid and batch_id=p_original_batch order by id loop
  sym:=j.symbol;
  if done=n then
   select * into r from public.exact_closed_monetary_reversals where repair_id=j.id and user_id=uid and batch_id=p_reversal;
   if not found or (select jsonb_agg(to_jsonb(t) order by id) from public.investment_transactions t where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell')) is distinct from r.restored_trades or (select coalesce(jsonb_agg(to_jsonb(l) order by id),'[]') from public.investment_cost_lots l where user_id=uid and portfolio_id=pid and symbol=sym) is distinct from r.restored_lots or (select to_jsonb(h) from public.holdings h where user_id=uid and portfolio_id=pid and symbol=sym) is distinct from r.restored_holding then raise exception 'Conflicting or stale reversal retry.';end if;
   continue;
  end if;
  if exists(select 1 from public.exact_closed_monetary_reversals where repair_id=j.id) or exists(select 1 from public.exact_execution_evidence_revocations where commit_id=j.id) then raise exception 'Correction already revoked; review.';end if;
  if exists(select 1 from jsonb_array_elements(j.before_trades) e join public.period_locks l on l.user_id=uid and l.year_month=substring(e->>'date',1,7)) then raise exception 'Historical period locked.';end if;
  perform 1 from public.investment_transactions where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell') order by id for update;
  perform 1 from public.investment_cost_lots where user_id=uid and portfolio_id=pid and symbol=sym order by id for update;
  perform 1 from public.holdings where user_id=uid and portfolio_id=pid and symbol=sym for update;
  if (select jsonb_agg(to_jsonb(t) order by id) from public.investment_transactions t where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell')) is distinct from j.after_trades or (select coalesce(jsonb_agg(to_jsonb(l) order by id),'[]') from public.investment_cost_lots l where user_id=uid and portfolio_id=pid and symbol=sym) is distinct from j.after_lots or (select to_jsonb(h) from public.holdings h where user_id=uid and portfolio_id=pid and symbol=sym) is distinct from j.after_holding then raise exception 'Exact corrected snapshot changed; reversal blocked.';end if;
  if p_preview then continue;end if;
  for b in select value from jsonb_array_elements(j.before_trades) loop
   select value into a from jsonb_array_elements(j.after_trades) where value->>'id'=b->>'id';
   if (b->>'price')::numeric is distinct from (a->>'price')::numeric or (b->>'total')::numeric is distinct from (a->>'total')::numeric then update public.investment_transactions set price=(b->>'price')::numeric,total=(b->>'total')::numeric where id=(b->>'id')::uuid and user_id=uid;end if;
  end loop;
  for b in select value from jsonb_array_elements(j.before_lots) loop
   update public.investment_cost_lots set quantity_remaining=(b->>'quantity_remaining')::numeric where id=(b->>'id')::uuid and user_id=uid;
  end loop;
  update public.holdings set realized_pnl=(j.before_holding->>'realized_pnl')::numeric where id=(j.before_holding->>'id')::uuid and user_id=uid;
  select jsonb_agg(to_jsonb(t) order by id) into restored_trades from public.investment_transactions t where user_id=uid and account_id=aid and portfolio_id=pid and symbol=sym and type in('buy','sell');
  select coalesce(jsonb_agg(to_jsonb(l) order by id),'[]') into restored_lots from public.investment_cost_lots l where user_id=uid and portfolio_id=pid and symbol=sym;
  select to_jsonb(h) into restored_h from public.holdings h where user_id=uid and portfolio_id=pid and symbol=sym;
  if exists(select 1 from jsonb_array_elements(j.before_trades) b0 left join jsonb_array_elements(restored_trades) a0 on a0->>'id'=b0->>'id' where (a0-'updated_at') is distinct from (b0-'updated_at')) or restored_lots is distinct from j.before_lots or (restored_h-'updated_at') is distinct from (j.before_holding-'updated_at') then raise exception 'Exact archived fields not restored.';end if;
  insert into public.exact_execution_evidence_revocations(commit_id,batch_id,user_id) values(j.id,p_reversal,uid);
  insert into public.exact_closed_monetary_reversals(repair_id,user_id,batch_id,restored_trades,restored_lots,restored_holding) values(j.id,uid,p_reversal,restored_trades,restored_lots,restored_h);
 end loop;
 if public.verified_bundle_capital(aid,'SAR') is distinct from cap or (select balance from public.accounts where id=aid and user_id=uid) is distinct from p_balance then raise exception 'Cash/capital changed; rollback reversal.';end if;
 if public.exact_closed_monetary_unchanged_facts(uid,aid,pid,symbols) is distinct from before_facts then raise exception 'Unrelated financial data changed; rollback entire reversal.';end if;
 return jsonb_build_object('ok',true,'rows',n,'cash_delta',0,'capital_delta',0,'preview',p_preview,'already_reversed',done=n,'cash_before',p_balance::text,'capital_before',cap::text,'symbols',(select jsonb_agg(symbol order by symbol) from public.exact_closed_monetary_repairs where user_id=uid and batch_id=p_original_batch));
end;$$;
revoke all on function public.reverse_exact_closed_monetary_internal(uuid,uuid,uuid,numeric,boolean) from public,anon,authenticated,service_role;
create function public.preview_reverse_exact_closed_monetary_batch(p_reversal uuid,p_original_batch uuid,p_anchor uuid,p_balance numeric) returns jsonb
language sql security definer set search_path='' as $$select public.reverse_exact_closed_monetary_internal(p_reversal,p_original_batch,p_anchor,p_balance,true);$$;
create function public.reverse_exact_closed_monetary_batch(p_reversal uuid,p_original_batch uuid,p_anchor uuid,p_balance numeric) returns jsonb
language sql security definer set search_path='' as $$select public.reverse_exact_closed_monetary_internal(p_reversal,p_original_batch,p_anchor,p_balance,false);$$;
revoke all on function public.preview_reverse_exact_closed_monetary_batch(uuid,uuid,uuid,numeric),public.reverse_exact_closed_monetary_batch(uuid,uuid,uuid,numeric) from public,anon,service_role;
grant execute on function public.preview_reverse_exact_closed_monetary_batch(uuid,uuid,uuid,numeric), public.reverse_exact_closed_monetary_batch(uuid,uuid,uuid,numeric) to authenticated;

create function public.guard_closed_monetary_evidence_revocation() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if exists(select 1 from public.exact_closed_monetary_repairs where id=new.commit_id) and not exists(select 1 from public.exact_closed_monetary_reversals where repair_id=new.commit_id and batch_id=new.batch_id) then raise exception 'Use complete monetary correction reversal.';end if;
 return new;
end;$$;
revoke execute on function public.guard_closed_monetary_evidence_revocation() from public,anon,authenticated,service_role;
create constraint trigger exact_closed_monetary_evidence_revoke_guard after insert on public.exact_execution_evidence_revocations deferrable initially deferred for each row execute function public.guard_closed_monetary_evidence_revocation();
