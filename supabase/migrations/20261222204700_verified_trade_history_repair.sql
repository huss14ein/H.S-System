begin;
-- Audited whole-symbol reconstruction from a complete verified trade statement.
-- This deliberately excludes corporate actions, foreign-currency conversions,
-- and separately charged commissions. No current balance or capital mutation.
create table public.verified_trade_history_repairs(
 id uuid primary key,user_id uuid not null references auth.users(id),
 account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 symbol text not null,anchor_id uuid not null references public.reconciliation_adjustments(id),
 before_trades jsonb not null,before_lots jsonb not null,before_holding jsonb not null,
 verified_events jsonb not null,after_summary jsonb not null,basis_id uuid,basis_usd numeric not null,
 created_at timestamptz not null default now(),reversed_at timestamptz
);
alter table public.verified_trade_history_repairs enable row level security;
revoke all on public.verified_trade_history_repairs from public,anon,authenticated;
grant select on public.verified_trade_history_repairs to authenticated;
create policy owner_verified_trade_history_read on public.verified_trade_history_repairs for select to authenticated using(user_id=(select auth.uid()));
create unique index one_active_verified_symbol_repair on public.verified_trade_history_repairs(user_id,portfolio_id,symbol) where reversed_at is null;
alter table public.investment_transactions add column verified_broker_cash_sar numeric check(verified_broker_cash_sar>=0);
alter table public.investment_transactions add column verified_source_hash text check(verified_source_hash ~ '^[0-9a-f]{64}$');
alter table public.investment_transactions add column verified_trade_history_repair_id uuid references public.verified_trade_history_repairs(id);
create unique index unique_verified_trade_source on public.investment_transactions(user_id,account_id,verified_source_hash) where verified_source_hash is not null;

create function public.preview_verified_usd_trade_history(p_events jsonb) returns jsonb
language plpgsql immutable security invoker set search_path='' as $$
declare e record; item jsonb;l jsonb; lots jsonb:='[]'; new_lots jsonb;
 q numeric:=0;wac_basis numeric:=0;fifo_realized numeric:=0;weighted_realized numeric:=0;net_cash numeric:=0;broker_cash_sar numeric:=0;left_q numeric;take_q numeric;lot_qty numeric; n integer; hashes text[]:='{}'; ids uuid[]:='{}'; last_date date;last_rank integer;last_time time;
begin
 if jsonb_typeof(p_events) is distinct from 'array' or jsonb_array_length(p_events)=0 or jsonb_array_length(p_events)>5000 then raise exception 'Complete verified trade events required.';end if;
 for e in select * from jsonb_to_recordset(p_events) as x(id uuid,trade_date date,trade_time time,rank integer,type text,quantity numeric,price numeric,source_hash text,cash_sar numeric) order by trade_date,rank loop
  if e.id is null or e.id=any(ids) or e.trade_date is null or e.trade_time is null or e.rank is null or e.rank<0 or e.type is null or e.type not in('buy','sell') or e.quantity is null or e.quantity<=0 or e.price is null or e.price<=0 or e.quantity<>round(e.quantity,6) or e.price<>round(e.price,4) or e.source_hash is null or e.source_hash !~ '^[0-9a-f]{64}$' or e.source_hash=any(hashes) or e.cash_sar is null or abs(e.cash_sar-e.quantity*e.price*3.75)>0.02 then raise exception 'Invalid or ambiguous source event; verify statement and fees.';end if;
  if e.trade_date=last_date and (e.rank=last_rank or e.trade_time<last_time) then raise exception 'Duplicate or nonchronological verified intraday rank.';end if;
  last_date:=e.trade_date;last_rank:=e.rank;last_time:=e.trade_time;ids:=array_append(ids,e.id);hashes:=array_append(hashes,e.source_hash);
  if e.type='buy' then
   q:=q+e.quantity;wac_basis:=wac_basis+e.quantity*e.price;net_cash:=net_cash-e.quantity*e.price;
   broker_cash_sar:=broker_cash_sar-e.cash_sar;
   lots:=lots||jsonb_build_array(jsonb_build_object('source_transaction_id',e.id,'date',e.trade_date,'rank',e.rank,'quantity',e.quantity,'price',e.price));
  else
   if e.quantity>q or q<=0 then raise exception 'Statement sale exceeds owned quantity; review corporate actions or opening history.';end if;
   weighted_realized:=weighted_realized+e.quantity*(e.price-wac_basis/q);
   wac_basis:=wac_basis-e.quantity*wac_basis/q;q:=q-e.quantity;net_cash:=net_cash+e.quantity*e.price;
   if q=0 then wac_basis:=0;end if;
   broker_cash_sar:=broker_cash_sar+e.cash_sar;
   left_q:=e.quantity;new_lots:='[]';
   for l in select value from jsonb_array_elements(lots) loop
    lot_qty:=(l->>'quantity')::numeric;take_q:=least(left_q,lot_qty);left_q:=left_q-take_q;
    fifo_realized:=fifo_realized+take_q*(e.price-(l->>'price')::numeric);
    if lot_qty>take_q then new_lots:=new_lots||jsonb_build_array(jsonb_set(l,'{quantity}',to_jsonb(lot_qty-take_q)));end if;
   end loop;
   if left_q<>0 then raise exception 'Incomplete FIFO replay.';end if;lots:=new_lots;
  end if;
 end loop;
 select coalesce(sum((value->>'quantity')::numeric),0) into lot_qty from jsonb_array_elements(lots);
 if lot_qty<>q then raise exception 'FIFO quantity integrity failed.';end if;
 return jsonb_build_object('quantity',q,'average',case when q=0 then 0 else round(wac_basis/q,4) end,'average_exact',case when q=0 then 0 else wac_basis/q end,'fifo_realized',round(fifo_realized,2),'fifo_realized_exact',fifo_realized,'weighted_realized',round(weighted_realized,2),'weighted_realized_exact',weighted_realized,'gross_cash_usd',net_cash,'broker_cash_sar_exact',broker_cash_sar,'lots',lots,'count',jsonb_array_length(p_events));
end;$$;
revoke execute on function public.preview_verified_usd_trade_history(jsonb) from public,anon;
grant execute on function public.preview_verified_usd_trade_history(jsonb) to authenticated;

create function public.apply_verified_trade_history_repair(p_id uuid,p_account uuid,p_portfolio uuid,p_symbol text,p_anchor uuid,p_balance numeric,p_before jsonb,p_events jsonb,p_old_quantity numeric,p_old_average numeric,p_expected_quantity numeric,p_expected_average numeric,p_expected_cash_delta_usd numeric)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();a public.accounts%rowtype;h public.holdings%rowtype;
 today date:=(timezone('Asia/Riyadh',now()))::date; summary jsonb;old_rows jsonb;old_lots jsonb;versions jsonb;
 old_cash numeric;cash_delta numeric;basis_id uuid;capital_before numeric;holding_count integer;e record;l jsonb; result_quantity numeric;result_average numeric;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_id is null or p_account is null or p_portfolio is null or p_anchor is null or p_symbol is null or p_symbol !~ '^[A-Z0-9.\-]{1,20}$' or p_balance is null or p_old_quantity is null or p_old_average is null or p_expected_quantity is null or p_expected_average is null or p_expected_cash_delta_usd is null or jsonb_typeof(p_before) is distinct from 'object' then raise exception 'Invalid repair scope.';end if;
 select * into a from public.accounts where user_id=uid and id=p_account for update;
 if not found or a.type<>'Investment' or lower(trim(coalesce(a.owner,''))) not in('','null','undefined') or coalesce(a.currency,'SAR')<>'SAR' or a.balance is distinct from p_balance or not exists(select 1 from public.investment_portfolios where id=p_portfolio and user_id=uid and account_id=a.id and currency='USD' and lower(trim(coalesce(owner,''))) in('','null','undefined')) then raise exception 'Verified matched SAR account and USD portfolio required.';end if;
 if not exists(select 1 from public.reconciliation_adjustments where user_id=uid and id=p_anchor and entity_type='account' and entity_id=a.id and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=a.balance) then raise exception 'Current matched cash anchor required.';end if;
 if exists(select 1 from public.verified_trade_history_repairs where user_id=uid and portfolio_id=p_portfolio and symbol=p_symbol and reversed_at is null) then raise exception 'Active historical symbol repair exists.';end if;
 if exists(select 1 from public.corporate_action_events where user_id=uid and portfolio_id=p_portfolio and status='applied' and (symbol=p_symbol or linked_symbol=p_symbol) and action_type not in('dividend_cash','dividend_drip')) then raise exception 'Corporate actions require separate verified replay.';end if;
 select count(*) into holding_count from public.holdings where user_id=uid and portfolio_id=p_portfolio and symbol=p_symbol;
 if holding_count<>1 then raise exception 'Exactly one independently verified holding required.';end if;
 select * into h from public.holdings where user_id=uid and portfolio_id=p_portfolio and symbol=p_symbol for update;
 if h.quantity is distinct from p_old_quantity or h.avg_cost is distinct from p_old_average then raise exception 'Holding book changed.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=a.id and symbol=p_symbol and type in('buy','sell') order by id for update;
 if exists(select 1 from public.investment_transactions where user_id=uid and account_id=a.id and type in('buy','sell') and symbol=p_symbol and (portfolio_id is distinct from p_portfolio or currency is distinct from 'USD' or verified_trade_history_repair_id is not null or historical_transfer_restoration_id is not null or historical_dividend_restoration_id is not null or reconciliation_adjustment_id is not null or linked_cash_account_id is not null or coalesce(note,'') like 'reconciliation:%')) then raise exception 'Unsupported or already reconciled trade rows.';end if;
 select jsonb_object_agg(id::text,updated_at),jsonb_agg(to_jsonb(t) order by id),coalesce(sum(case when type='buy' then -total else total end),0) into versions,old_rows,old_cash from public.investment_transactions t where user_id=uid and account_id=a.id and portfolio_id=p_portfolio and symbol=p_symbol and type in('buy','sell');
 if versions is null or versions is distinct from p_before then raise exception 'Complete original trade history changed.';end if;
 if exists(select 1 from public.investment_transactions where user_id=uid and account_id=a.id and symbol=p_symbol and type in('buy','sell') and left(date,10)::date>today) or exists(select 1 from jsonb_to_recordset(p_events) as x(trade_date date) where trade_date>today) or exists(select 1 from public.period_locks where user_id=uid and year_month in(select to_char(trade_date,'YYYY-MM') from jsonb_to_recordset(p_events) as x(trade_date date) union select left(value->>'date',7) from jsonb_array_elements(old_rows) union select to_char(today,'YYYY-MM'))) then raise exception 'Future or locked trade periods.';end if;
 summary:=public.preview_verified_usd_trade_history(p_events);
 result_quantity:=(summary->>'quantity')::numeric;result_average:=(summary->>'average')::numeric;
 cash_delta:=(summary->>'gross_cash_usd')::numeric-old_cash;
 if result_quantity is distinct from p_expected_quantity or result_average is distinct from p_expected_average or cash_delta is distinct from p_expected_cash_delta_usd then raise exception 'Verified holding/cash delta mismatch.';end if;
 if exists(select 1 from jsonb_to_recordset(p_events) as x(id uuid,source_hash text) join public.investment_transactions t on t.id=x.id or (t.user_id=uid and t.account_id=a.id and t.verified_source_hash=x.source_hash) where t.user_id is distinct from uid or t.account_id is distinct from a.id or t.portfolio_id is distinct from p_portfolio or t.symbol is distinct from p_symbol or t.type not in('buy','sell')) then raise exception 'Source or row identifier already used outside this history.';end if;
 select coalesce(jsonb_agg(to_jsonb(lotrow) order by id),'[]'::jsonb) into old_lots from public.investment_cost_lots lotrow where user_id=uid and portfolio_id=p_portfolio and symbol=p_symbol;
 capital_before:=public.verified_bundle_capital(a.id,'SAR');
 if cash_delta<>0 then basis_id:=gen_random_uuid();end if;
 insert into public.verified_trade_history_repairs(id,user_id,account_id,portfolio_id,symbol,anchor_id,before_trades,before_lots,before_holding,verified_events,after_summary,basis_id,basis_usd) values(p_id,uid,a.id,p_portfolio,p_symbol,p_anchor,old_rows,old_lots,to_jsonb(h),p_events,summary,basis_id,-cash_delta);
 -- Archived source history remains intact in the owner-only audit.
 delete from public.investment_cost_lots where user_id=uid and portfolio_id=p_portfolio and symbol=p_symbol;
 delete from public.investment_transactions where user_id=uid and account_id=a.id and portfolio_id=p_portfolio and symbol=p_symbol and type in('buy','sell');
 for e in select * from jsonb_to_recordset(p_events) as x(id uuid,trade_date date,trade_time time,rank integer,type text,quantity numeric,price numeric,source_hash text,cash_sar numeric) order by trade_date,rank loop
  insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,note,idempotency_key,verified_execution_rank,verified_source_hash,verified_broker_cash_sar,verified_trade_history_repair_id)
  values(e.id,uid,a.id,p_portfolio,e.trade_date::text,e.type,p_symbol,e.quantity,e.price,e.quantity*e.price,'USD','historical_statement: verified trade history','verified-trade:'||e.source_hash,e.rank,e.source_hash,e.cash_sar,p_id);
 end loop;
 if basis_id is not null then
  insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,note,idempotency_key,verified_trade_history_repair_id)
  values(basis_id,uid,a.id,p_portfolio,today::text,case when cash_delta>0 then 'withdrawal' else 'deposit' end,'CASH',0,0,abs(cash_delta),'USD','reconciliation:historical_trade_basis: historical replay only, no cash movement','verified-trade-basis:'||p_id,p_id);
 end if;
 for l in select value from jsonb_array_elements(summary->'lots') loop
  insert into public.investment_cost_lots(user_id,portfolio_id,symbol,market,acquisition_date,quantity_remaining,cost_per_share,book_currency,source_transaction_id,verified_acquisition_rank)
  values(uid,p_portfolio,p_symbol,'US',(l->>'date')::date,(l->>'quantity')::numeric,(l->>'price')::numeric,'USD',(l->>'source_transaction_id')::uuid,(l->>'rank')::integer);
 end loop;
 update public.holdings set quantity=result_quantity,avg_cost=result_average,realized_pnl=(summary->>'fifo_realized')::numeric,
 current_value=case when result_quantity=0 then 0 when h.current_price is not null then round(h.current_price*result_quantity,2) when result_quantity=h.quantity then h.current_value else null end,
 unrealized_pnl=case when h.unrealized_pnl is null then null when h.current_price is not null then round((h.current_price-result_average)*result_quantity,2) else null end
 where user_id=uid and id=h.id;
 if (select balance from public.accounts where user_id=uid and id=a.id) is distinct from p_balance or public.verified_bundle_capital(a.id,'SAR') is distinct from capital_before then raise exception 'Cash or capital changed: full repair rolled back.';end if;
 return jsonb_build_object('ok',true,'cash_delta',0,'capital',capital_before,'summary',summary,'basis_usd',-cash_delta);
end;$$;
revoke execute on function public.apply_verified_trade_history_repair(uuid,uuid,uuid,text,uuid,numeric,jsonb,jsonb,numeric,numeric,numeric,numeric,numeric) from public,anon;
-- Not exposed until the separately tested UI and production approval are available.
revoke execute on function public.apply_verified_trade_history_repair(uuid,uuid,uuid,text,uuid,numeric,jsonb,jsonb,numeric,numeric,numeric,numeric,numeric) from authenticated;

create function public.guard_verified_trade_history_rows() returns trigger language plpgsql security invoker set search_path='' as $$
declare j public.verified_trade_history_repairs%rowtype;e record;
begin
 if tg_op='UPDATE' and old.verified_trade_history_repair_id is not null then raise exception 'Reverse the complete verified trade repair instead of editing a row.';end if;
 if tg_op='DELETE' then
  if old.verified_trade_history_repair_id is null then return old;end if;
  select * into j from public.verified_trade_history_repairs where id=old.verified_trade_history_repair_id;
  if not found or j.reversed_at is null then raise exception 'Reverse the complete verified trade repair instead of deleting a row.';end if;
  return old;
 end if;
 if new.verified_trade_history_repair_id is null then
  if new.verified_source_hash is not null or new.verified_execution_rank is not null or new.verified_broker_cash_sar is not null then raise exception 'Verified trade metadata requires an audited repair.';end if;
  return new;
 end if;
 if tg_op<>'INSERT' then raise exception 'Cannot attach a verified trade repair to an existing row.';end if;
 select * into j from public.verified_trade_history_repairs where id=new.verified_trade_history_repair_id;
 if not found or j.reversed_at is not null or new.user_id is distinct from j.user_id or new.account_id is distinct from j.account_id or new.portfolio_id is distinct from j.portfolio_id or new.currency is distinct from 'USD' or new.linked_cash_account_id is not null then raise exception 'Verified trade row differs from audit.';end if;
 if new.id=j.basis_id then
  if new.symbol<>'CASH' or new.quantity<>0 or new.price<>0 or new.total is distinct from abs(j.basis_usd) or new.type is distinct from (case when j.basis_usd>0 then 'deposit' else 'withdrawal' end) or new.note not like 'reconciliation:historical_trade_basis:%' or new.verified_source_hash is not null or new.verified_execution_rank is not null or new.verified_broker_cash_sar is not null then raise exception 'Invalid verified trade cash basis.';end if;
 else
  select * into e from jsonb_to_recordset(j.verified_events) as x(id uuid,trade_date date,rank integer,type text,quantity numeric,price numeric,source_hash text,cash_sar numeric) where id=new.id;
  if not found or new.symbol is distinct from j.symbol or new.date::date is distinct from e.trade_date or new.type is distinct from e.type or new.quantity is distinct from e.quantity or new.price is distinct from e.price or new.total is distinct from e.quantity*e.price or new.verified_source_hash is distinct from e.source_hash or new.verified_broker_cash_sar is distinct from e.cash_sar or new.verified_execution_rank is distinct from e.rank then raise exception 'Verified trade row differs from statement evidence.';end if;
 end if;
 return new;
end;$$;
revoke execute on function public.guard_verified_trade_history_rows() from public,anon;
create trigger verified_trade_history_row_guard before insert or update or delete on public.investment_transactions for each row execute function public.guard_verified_trade_history_rows();

create function public.assert_verified_trade_repair_integrity() returns trigger language plpgsql security invoker set search_path='' as $$
declare k uuid;j public.verified_trade_history_repairs%rowtype;n integer;
begin
 if tg_table_name='verified_trade_history_repairs' then k:=new.id;
 elsif tg_op='DELETE' then k:=old.verified_trade_history_repair_id;else k:=new.verified_trade_history_repair_id;end if;
 if k is null then return null;end if;
 select * into j from public.verified_trade_history_repairs where id=k;
 if not found then raise exception 'Verified trade repair audit missing.';end if;
 select count(*) into n from public.investment_transactions where user_id=j.user_id and verified_trade_history_repair_id=k;
 if (j.reversed_at is null and n<>jsonb_array_length(j.verified_events)+(case when j.basis_id is null then 0 else 1 end)) or (j.reversed_at is not null and n<>0) then raise exception 'Verified trade repair group incomplete.';end if;return null;
end;$$;
revoke execute on function public.assert_verified_trade_repair_integrity() from public,anon;
create constraint trigger verified_trade_audit_integrity after insert or update on public.verified_trade_history_repairs deferrable initially deferred for each row execute function public.assert_verified_trade_repair_integrity();
create constraint trigger verified_trade_ledger_integrity after insert or delete on public.investment_transactions deferrable initially deferred for each row execute function public.assert_verified_trade_repair_integrity();

create function public.guard_verified_trade_anchor() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if old.status in('applied','noop') and (new.status is distinct from old.status or new.reversed_by_adjustment_id is distinct from old.reversed_by_adjustment_id) and exists(select 1 from public.verified_trade_history_repairs where anchor_id=old.id and reversed_at is null) then raise exception 'Reverse verified historical trade repairs before reversing their cash anchor.';end if;return new;
end;$$;
revoke execute on function public.guard_verified_trade_anchor() from public,anon;
create trigger verified_trade_anchor_guard before update on public.reconciliation_adjustments for each row execute function public.guard_verified_trade_anchor();

create function public.reverse_verified_trade_history_repair(p_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();j public.verified_trade_history_repairs%rowtype;h public.holdings%rowtype;a public.accounts%rowtype;old_h public.holdings%rowtype;n integer;expected_n integer;before_cap numeric;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 select * into j from public.verified_trade_history_repairs where id=p_id and user_id=uid;
 if not found then raise exception 'Verified trade repair not found.';end if;
 select * into a from public.accounts where id=j.account_id and user_id=uid for update;
 if not found then raise exception 'Verified account unavailable.';end if;
 select * into j from public.verified_trade_history_repairs where id=p_id and user_id=uid for update;
 if j.reversed_at is not null then return jsonb_build_object('ok',true,'already_reversed',true,'cash_delta',0);end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month in(select left(value->>'trade_date',7) from jsonb_array_elements(j.verified_events) union select left(value->>'date',7) from jsonb_array_elements(j.before_trades) union select to_char(j.created_at at time zone 'Asia/Riyadh','YYYY-MM'))) then raise exception 'Historical repair period is locked.';end if;
 if exists(select 1 from public.investment_transactions where user_id=uid and account_id=j.account_id and symbol=j.symbol and type in('buy','sell') and verified_trade_history_repair_id is distinct from j.id) or exists(select 1 from public.corporate_action_events where user_id=uid and portfolio_id=j.portfolio_id and status='applied' and (symbol=j.symbol or linked_symbol=j.symbol) and action_type not in('dividend_cash','dividend_drip')) then raise exception 'Later trade or corporate action requires review before reversal.';end if;
 old_h:=jsonb_populate_record(null::public.holdings,j.before_holding);
 select * into h from public.holdings where id=old_h.id and user_id=uid for update;
 if not found or h.quantity is distinct from (j.after_summary->>'quantity')::numeric or h.avg_cost is distinct from (j.after_summary->>'average')::numeric or h.realized_pnl is distinct from (j.after_summary->>'fifo_realized')::numeric then raise exception 'Holding changed since repair; review before reversal.';end if;
 expected_n:=jsonb_array_length(j.verified_events)+case when j.basis_id is null then 0 else 1 end;
 select count(*) into n from public.investment_transactions where user_id=uid and verified_trade_history_repair_id=j.id;
 if n<>expected_n then raise exception 'Incomplete audited repair.';end if;
 -- Check the current FIFO lots against the repaired book, not random lot UUIDs.
 if exists(
   (select source_transaction_id::text,acquisition_date::text,verified_acquisition_rank,quantity_remaining,cost_per_share from public.investment_cost_lots where user_id=uid and portfolio_id=j.portfolio_id and symbol=j.symbol
   except all select value->>'source_transaction_id',value->>'date',(value->>'rank')::integer,(value->>'quantity')::numeric,(value->>'price')::numeric from jsonb_array_elements(j.after_summary->'lots'))
   union all
   (select value->>'source_transaction_id',value->>'date',(value->>'rank')::integer,(value->>'quantity')::numeric,(value->>'price')::numeric from jsonb_array_elements(j.after_summary->'lots')
   except all select source_transaction_id::text,acquisition_date::text,verified_acquisition_rank,quantity_remaining,cost_per_share from public.investment_cost_lots where user_id=uid and portfolio_id=j.portfolio_id and symbol=j.symbol)
 ) then raise exception 'FIFO lots changed; review before reversal.';end if;
 before_cap:=public.verified_bundle_capital(a.id,'SAR');
 update public.verified_trade_history_repairs set reversed_at=now() where id=j.id and user_id=uid;
 delete from public.investment_cost_lots where user_id=uid and portfolio_id=j.portfolio_id and symbol=j.symbol;
 delete from public.investment_transactions where user_id=uid and verified_trade_history_repair_id=j.id;
 get diagnostics n=row_count;if n<>expected_n then raise exception 'Incomplete trade repair reversal.';end if;
 insert into public.investment_transactions select (jsonb_populate_record(null::public.investment_transactions,value)).* from jsonb_array_elements(j.before_trades);
 insert into public.investment_cost_lots select (jsonb_populate_record(null::public.investment_cost_lots,value)).* from jsonb_array_elements(j.before_lots);
 update public.holdings set quantity=old_h.quantity,avg_cost=old_h.avg_cost,realized_pnl=old_h.realized_pnl,
 current_value=case when old_h.quantity=0 then 0 when h.current_price is not null then round(h.current_price*old_h.quantity,2) else old_h.current_value end,
 unrealized_pnl=case when old_h.unrealized_pnl is null then null when h.current_price is not null then round((h.current_price-old_h.avg_cost)*old_h.quantity,2) else old_h.unrealized_pnl end
 where id=h.id and user_id=uid;
 if (select balance from public.accounts where id=a.id and user_id=uid) is distinct from a.balance or public.verified_bundle_capital(a.id,'SAR') is distinct from before_cap then raise exception 'Reversal balance/capital integrity failed.';end if;
 return jsonb_build_object('ok',true,'already_reversed',false,'cash_delta',0);
end;$$;
revoke execute on function public.reverse_verified_trade_history_repair(uuid) from public,anon,authenticated;

-- Multiple independently verified symbols apply together; any failed constituent
-- aborts the entire request. Each constituent has an owner-visible private audit.
create function public.apply_verified_trade_history_batch(p_plans jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();p record;results jsonb:='[]';r jsonb;seen text[]:='{}';scope_account uuid;scope_portfolio uuid;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if jsonb_typeof(p_plans) is distinct from 'array' or jsonb_array_length(p_plans)<1 or jsonb_array_length(p_plans)>25 then raise exception 'Verified trade plans required.';end if;
 for p in select * from jsonb_to_recordset(p_plans) as x(p_id uuid,p_account uuid,p_portfolio uuid,p_symbol text,p_anchor uuid,p_balance numeric,p_before jsonb,p_events jsonb,p_old_quantity numeric,p_old_average numeric,p_expected_quantity numeric,p_expected_average numeric,p_expected_cash_delta_usd numeric) order by p_symbol loop
  if p.p_symbol=any(seen) then raise exception 'Repeated repair symbol.';end if;
  if scope_account is null then scope_account:=p.p_account;scope_portfolio:=p.p_portfolio;
  elsif p.p_account is distinct from scope_account or p.p_portfolio is distinct from scope_portfolio then raise exception 'Batch must share account and portfolio.';end if;
  seen:=array_append(seen,p.p_symbol);
  r:=public.apply_verified_trade_history_repair(p.p_id,p.p_account,p.p_portfolio,p.p_symbol,p.p_anchor,p.p_balance,p.p_before,p.p_events,p.p_old_quantity,p.p_old_average,p.p_expected_quantity,p.p_expected_average,p.p_expected_cash_delta_usd);
  if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'Symbol repair failed.';end if;
  results:=results||jsonb_build_array(jsonb_build_object('symbol',p.p_symbol,'outcome',r));
 end loop;
 return jsonb_build_object('ok',true,'cash_delta',0,'results',results);
end;$$;
revoke execute on function public.apply_verified_trade_history_batch(jsonb) from public,anon;
grant execute on function public.apply_verified_trade_history_batch(jsonb) to authenticated;
grant execute on function public.reverse_verified_trade_history_repair(uuid) to authenticated;
commit;
