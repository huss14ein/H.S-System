begin;
create or replace function public.apply_verified_trade_history_repair(p_id uuid,p_account uuid,p_portfolio uuid,p_symbol text,p_anchor uuid,p_balance numeric,p_before jsonb,p_events jsonb,p_old_quantity numeric,p_old_average numeric,p_expected_quantity numeric,p_expected_average numeric,p_expected_cash_delta_usd numeric)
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
 if exists(select 1 from public.investment_transactions where user_id=uid and account_id=a.id and type in('buy','sell') and symbol=p_symbol and (portfolio_id is distinct from p_portfolio or currency is distinct from 'USD' or verified_trade_history_repair_id is not null or historical_transfer_restoration_id is not null or historical_dividend_restoration_id is not null or reconciliation_adjustment_id is not null or coalesce(note,'') like 'reconciliation:%')) then raise exception 'Unsupported or already reconciled trade rows.';end if;
 select jsonb_object_agg(id::text,updated_at),jsonb_agg(to_jsonb(t) order by id),coalesce(sum(case when type='buy' then -total else total end),0) into versions,old_rows,old_cash from public.investment_transactions t where user_id=uid and account_id=a.id and portfolio_id=p_portfolio and symbol=p_symbol and type in('buy','sell');
 if versions is null or versions is distinct from p_before then raise exception 'Complete original trade history changed.';end if;
 if exists(select 1 from public.investment_transactions where user_id=uid and account_id=a.id and symbol=p_symbol and type in('buy','sell') and left(date,10)::date>today) or exists(select 1 from jsonb_to_recordset(p_events) as x(trade_date date) where trade_date>today) or exists(select 1 from public.period_locks where user_id=uid and year_month in(select to_char(trade_date,'YYYY-MM') from jsonb_to_recordset(p_events) as x(trade_date date) union select left(value->>'date',7) from jsonb_array_elements(old_rows) union select to_char(today,'YYYY-MM'))) then raise exception 'Future or locked trade periods.';end if;
 -- A linked BUY/SELL field is legacy attribution, never a linked cash transfer.
 -- Retain only exact original IDs with unchanged date, side and quantity. Permit
 -- sub-cent price precision corrections only when the rounded per-share price agrees.
 -- Reject missing, duplicate, split, or reassigned linked rows rather than guess.
 perform 1 from public.accounts c where c.id in(
   select t.linked_cash_account_id from public.investment_transactions t
   where t.user_id=uid and t.account_id=a.id and t.portfolio_id=p_portfolio
     and t.symbol=p_symbol and t.type in('buy','sell') and t.linked_cash_account_id is not null
 ) order by c.id for share;
 if exists(
   select 1 from jsonb_to_recordset(old_rows) as t(id uuid,date text,type text,quantity numeric,price numeric,total numeric,linked_cash_account_id uuid)
   where t.linked_cash_account_id is not null and (
     not exists(select 1 from public.accounts c where c.id=t.linked_cash_account_id and c.user_id=uid
       and lower(trim(coalesce(c.owner,''))) in('','null','undefined')
       and ((c.type in('Checking','Savings') and a.linked_account_ids @> jsonb_build_array(c.id::text))
         or (c.id=a.id and c.type='Investment')))
     or (select count(*) from jsonb_to_recordset(p_events) as x(id uuid,trade_date date,type text,quantity numeric,price numeric)
       where x.id=t.id and x.trade_date=left(t.date,10)::date and x.type=t.type and x.quantity=t.quantity
         and (t.linked_cash_account_id<>a.id or x.price=t.price)
         and abs(x.price-t.price)<=0.005 and round(x.price,2)=round(t.price,2)
         and abs(t.total-t.quantity*t.price)<=0.005)<>1
     or (select count(*) from jsonb_to_recordset(p_events) as x(id uuid,trade_date date,type text,quantity numeric,price numeric)
       where x.trade_date=left(t.date,10)::date and x.type=t.type and x.quantity=t.quantity
         and abs(x.price-t.price)<=0.005 and round(x.price,2)=round(t.price,2))<>1
   )
 ) then raise exception 'Linked historical trade evidence is not a one-to-one precision-preserving match.';end if;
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
  insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,note,idempotency_key,verified_execution_rank,verified_source_hash,verified_broker_cash_sar,verified_trade_history_repair_id,linked_cash_account_id)
  values(e.id,uid,a.id,p_portfolio,e.trade_date::text,e.type,p_symbol,e.quantity,e.price,e.quantity*e.price,'USD','historical_statement: verified trade history','verified-trade:'||e.source_hash,e.rank,e.source_hash,e.cash_sar,p_id,(select (value->>'linked_cash_account_id')::uuid from jsonb_array_elements(old_rows) where value->>'id'=e.id::text));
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

create or replace function public.guard_verified_trade_history_rows() returns trigger language plpgsql security invoker set search_path='' as $$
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
 if not found or j.reversed_at is not null or new.user_id is distinct from j.user_id or new.account_id is distinct from j.account_id or new.portfolio_id is distinct from j.portfolio_id or new.currency is distinct from 'USD' then raise exception 'Verified trade row differs from audit.';end if;
 if new.linked_cash_account_id is distinct from (select (value->>'linked_cash_account_id')::uuid from jsonb_array_elements(j.before_trades) where value->>'id'=new.id::text) then raise exception 'Verified trade link differs from archived original.';end if;
 if new.id=j.basis_id then
  if new.symbol<>'CASH' or new.quantity<>0 or new.price<>0 or new.total is distinct from abs(j.basis_usd) or new.type is distinct from (case when j.basis_usd>0 then 'deposit' else 'withdrawal' end) or new.note not like 'reconciliation:historical_trade_basis:%' or new.verified_source_hash is not null or new.verified_execution_rank is not null or new.verified_broker_cash_sar is not null then raise exception 'Invalid verified trade cash basis.';end if;
 else
  select * into e from jsonb_to_recordset(j.verified_events) as x(id uuid,trade_date date,rank integer,type text,quantity numeric,price numeric,source_hash text,cash_sar numeric) where id=new.id;
  if not found or new.symbol is distinct from j.symbol or new.date::date is distinct from e.trade_date or new.type is distinct from e.type or new.quantity is distinct from e.quantity or new.price is distinct from e.price or new.total is distinct from e.quantity*e.price or new.verified_source_hash is distinct from e.source_hash or new.verified_broker_cash_sar is distinct from e.cash_sar or new.verified_execution_rank is distinct from e.rank then raise exception 'Verified trade row differs from statement evidence.';end if;
 end if;
 return new;
end;$$;

create or replace function public.reverse_verified_trade_history_repair(p_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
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
 -- A reversal cannot restore a now-foreign attribution after account reassignment.
 perform 1 from public.accounts c where c.id in(
   select (value->>'linked_cash_account_id')::uuid from jsonb_array_elements(j.before_trades)
 ) order by c.id for share;
 if exists(select 1 from jsonb_to_recordset(j.before_trades) as t(linked_cash_account_id uuid)
   where t.linked_cash_account_id is not null and not exists(select 1 from public.accounts c
     where c.id=t.linked_cash_account_id and c.user_id=uid and lower(trim(coalesce(c.owner,''))) in('','null','undefined')
       and ((c.type in('Checking','Savings') and a.linked_account_ids @> jsonb_build_array(c.id::text)) or (c.id=a.id and c.type='Investment'))))
 then raise exception 'Archived linked attribution is no longer in owner scope.';end if;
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

commit;
