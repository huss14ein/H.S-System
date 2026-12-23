-- Read-only exact verified-gross FIFO contract. Existing rounded holding values,
-- account cash, capital, ROI, quote marks, lot rows and source rows untouched.
-- Reference fixed FX is not per-execution FX evidence.
create function public.read_exact_verified_realized_scope(p_portfolio uuid) returns jsonb
language plpgsql stable security invoker set search_path='' as $$
declare uid uuid:=auth.uid();p public.investment_portfolios%rowtype;a public.accounts%rowtype;
 sym text;j public.verified_trade_history_repairs%rowtype;events jsonb;out_rows jsonb:='[]';n integer;hold_qty numeric;reason text;
begin
 if uid is null or p_portfolio is null then raise exception 'Owned portfolio required.';end if;
 select * into p from public.investment_portfolios where id=p_portfolio and user_id=uid and currency='USD' and nullif(trim(coalesce(owner,'')),'') is null;
 if not found then raise exception 'Owned personal USD portfolio required.';end if;
 select * into a from public.accounts where id=p.account_id and user_id=uid and type='Investment' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null;
 if not found then raise exception 'Owned personal SAR platform with explicit currency required.';end if;
 for sym in select distinct symbol from(
   select upper(trim(h.symbol)) symbol from public.holdings h where h.user_id=uid and h.portfolio_id=p.id
   union select upper(trim(t.symbol)) from public.investment_transactions t where t.user_id=uid and t.account_id=a.id and t.portfolio_id=p.id and t.type in('buy','sell')
   union select upper(trim(r.symbol)) from public.verified_trade_history_repairs r where r.user_id=uid and r.account_id=a.id and r.portfolio_id=p.id and r.reversed_at is null
 )s where symbol<>'' order by symbol loop
   reason:=null;
   select count(*) into n from public.verified_trade_history_repairs r where r.user_id=uid and r.account_id=a.id and r.portfolio_id=p.id and upper(trim(r.symbol))=sym and r.reversed_at is null;
   if n<>1 then reason:='Exactly one complete active audit required.';
   else
    select * into j from public.verified_trade_history_repairs r where r.user_id=uid and r.account_id=a.id and r.portfolio_id=p.id and upper(trim(r.symbol))=sym and r.reversed_at is null;
    if jsonb_typeof(j.verified_events) is distinct from 'array' or jsonb_array_length(j.verified_events)=0 or j.after_summary->>'fifo_realized_exact' is null or j.after_summary->>'quantity' is null then reason:='Exact audit fields missing.';
    elsif exists(select 1 from public.corporate_action_events c where c.user_id=uid and c.portfolio_id=p.id and c.status='applied' and (upper(trim(c.symbol))=sym or upper(trim(c.linked_symbol))=sym) and c.action_type not in('dividend_cash','dividend_drip')) then reason:='Corporate action outside ordinary verified replay.';
    elsif (select count(*) from public.holdings h where h.user_id=uid and h.portfolio_id=p.id and upper(trim(h.symbol))=sym)<>1 then reason:='Ambiguous current holding identity.';
    else
     select h.quantity into hold_qty from public.holdings h where h.user_id=uid and h.portfolio_id=p.id and upper(trim(h.symbol))=sym;
     if hold_qty is distinct from (j.after_summary->>'quantity')::numeric then reason:='Current holding quantity differs from source audit.';
     elsif (select count(*) from public.investment_transactions t where t.user_id=uid and t.account_id=a.id and t.portfolio_id=p.id and upper(trim(t.symbol))=sym and t.type in('buy','sell'))<>jsonb_array_length(j.verified_events) then reason:='Later or missing source executions.';
     elsif exists(
      select 1 from jsonb_to_recordset(j.verified_events) e(id uuid,trade_date date,trade_time time,rank integer,type text,quantity numeric,price numeric,source_hash text,cash_sar numeric)
      left join public.investment_transactions t on t.id=e.id and t.user_id=uid and t.account_id=a.id and t.portfolio_id=p.id
      where t.id is null or upper(trim(t.symbol)) is distinct from sym or t.verified_trade_history_repair_id is distinct from j.id
      or t.date is distinct from e.trade_date::text or t.type is distinct from e.type or t.currency is distinct from 'USD'
      or t.quantity is distinct from e.quantity or t.price is distinct from e.price or t.total is distinct from e.quantity*e.price
      or t.verified_execution_rank is distinct from e.rank or t.verified_source_hash is distinct from e.source_hash
      or t.verified_broker_cash_sar is distinct from e.cash_sar
     ) then reason:='Current ledger does not match immutable audited source.';
     end if;
    end if;
   end if;
   if reason is not null then out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',sym,'state','incomplete','reason',reason));continue;end if;
   -- Serialize decimal fields as text before crossing JavaScript JSON boundary.
   select jsonb_agg(jsonb_build_object('id',e.id::text,'sourceHash',e.source_hash,'date',e.trade_date::text,'time',e.trade_time::text,'rank',e.rank,'type',e.type,'quantity',e.quantity::text,'displayedPriceUsd',e.price::text,'sourceReportedCashSar',e.cash_sar::text) order by e.trade_date,e.rank) into events from jsonb_to_recordset(j.verified_events) e(id uuid,trade_date date,trade_time time,rank integer,type text,quantity numeric,price numeric,source_hash text,cash_sar numeric);
   out_rows:=out_rows||jsonb_build_array(jsonb_build_object('symbol',sym,'state','verified_gross_basis','auditId',j.id::text,'fifoRealizedExactUsd',j.after_summary->>'fifo_realized_exact','finalQuantity',j.after_summary->>'quantity','executionRows',events));
 end loop;
 return jsonb_build_object('portfolioId',p.id::text,'referenceFxSarPerUsd','3.75','referenceFxKind','finova_reference_not_execution_fx','symbols',out_rows);
end;$$;
revoke execute on function public.read_exact_verified_realized_scope(uuid) from public,anon,service_role;
grant execute on function public.read_exact_verified_realized_scope(uuid) to authenticated;
