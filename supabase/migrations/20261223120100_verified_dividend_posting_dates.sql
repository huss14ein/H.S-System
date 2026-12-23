-- Verified historical posting-date corrections only. No amount, currency, cash,
-- contribution, holding or execution-order changes. Amount/fee repairs are separate.
create table public.verified_dividend_date_corrections (
 id uuid primary key default gen_random_uuid(), batch_id uuid not null,
 user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 portfolio_id uuid not null references public.investment_portfolios(id),
 anchor_id uuid not null references public.reconciliation_adjustments(id), expected_balance numeric not null,
 transaction_id uuid not null unique references public.investment_transactions(id) on delete restrict,
 source_hash text not null check(source_hash ~ '^[a-f0-9]{64}$'),
 old_date date not null,posted_date date not null check(posted_date<>old_date),
 source_amount_sar numeric not null check(source_amount_sar>0),
 source_fx numeric not null check(source_fx>0),
 before_row jsonb not null,after_row jsonb not null,created_at timestamptz not null default now(),
 unique(user_id,account_id,source_hash)
);
alter table public.verified_dividend_date_corrections enable row level security;
revoke all on public.verified_dividend_date_corrections from public,anon,authenticated,service_role;
grant select on public.verified_dividend_date_corrections to authenticated;
create policy verified_dividend_date_owned_read on public.verified_dividend_date_corrections for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=verified_dividend_date_corrections.account_id and p.id=verified_dividend_date_corrections.portfolio_id and a.user_id=(select auth.uid()) and p.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null));
create function public.guard_verified_dividend_date_correction() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if tg_table_name='verified_dividend_date_corrections' then raise exception 'Immutable verified dividend date evidence.';end if;
 if tg_op<>'INSERT' and exists(select 1 from public.verified_dividend_date_corrections j where j.transaction_id=old.id) then raise exception 'Verified historical dividend date is locked; audited revision required.';end if;
 if tg_op<>'DELETE' and new.type='dividend' and exists(select 1 from public.verified_dividend_date_corrections j where j.user_id=new.user_id and j.account_id=new.account_id and j.transaction_id<>new.id and new.date in(j.posted_date::text,j.old_date::text) and new.symbol=j.after_row->>'symbol' and new.currency=j.after_row->>'currency' and new.total=(j.after_row->>'total')::numeric) then raise exception 'Possible duplicate verified dividend.';end if;
 if tg_op='DELETE' then return old;end if;
 return new;
end;$$;
revoke execute on function public.guard_verified_dividend_date_correction() from public,anon,authenticated,service_role;
create trigger verified_dividend_date_immutable before update or delete on public.verified_dividend_date_corrections for each row execute function public.guard_verified_dividend_date_correction();
create trigger verified_dividend_date_ledger_guard before insert or update or delete on public.investment_transactions for each row execute function public.guard_verified_dividend_date_correction();

create function public.apply_verified_dividend_posting_dates(p_batch uuid,p_account uuid,p_portfolio uuid,p_anchor uuid,p_balance numeric,p_rows jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); today date:=(timezone('Asia/Riyadh',now()))::date;
 n integer;count_done integer; r record; t public.investment_transactions%rowtype;
 before_j jsonb; after_j jsonb; before_totals jsonb;after_totals jsonb;
 before_holdings jsonb;after_holdings jsonb;before_capital numeric;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_batch is null or p_account is null or p_portfolio is null or p_anchor is null or p_balance is null or p_balance::text in ('NaN','Infinity','-Infinity') or jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'Exact account, batch, anchor and evidence required.';end if;
 n:=jsonb_array_length(p_rows);
 if n<1 or n>100 then raise exception 'Invalid batch size.';end if;
 -- Account and ledger locks serialize the short batch with ordinary dividend recording.
 perform 1 from public.accounts where id=p_account and user_id=uid and type='Investment' and nullif(trim(coalesce(owner,'')),'') is null and balance=p_balance for update;
 if not found then raise exception 'Owned current balance differs from the anchor.';end if;
 perform 1 from public.investment_portfolios where id=p_portfolio and user_id=uid and account_id=p_account and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned portfolio required.';end if;
 select count(*) into count_done from public.verified_dividend_date_corrections where user_id=uid and batch_id=p_batch;
 if count_done not in (0,n) then raise exception 'Conflicting batch retry.';end if;
 if count_done=0 and not exists(select 1 from public.reconciliation_adjustments where id=p_anchor and user_id=uid and entity_type='account' and entity_id=p_account and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=p_balance) then raise exception 'Same-day owner cash anchor required.';end if;
 if count_done=0 and exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Anchor period locked.';end if;
 if (select count(distinct (value->>'id')) from jsonb_array_elements(p_rows))<>n or (select count(distinct (value->>'source_hash')) from jsonb_array_elements(p_rows))<>n then raise exception 'Duplicate source or transaction.';end if;
 for r in select * from jsonb_to_recordset(p_rows) x(id uuid,source_hash text,old_date date,posted_date date,symbol text,currency text,amount numeric,source_amount_sar numeric,source_fx numeric,expected_updated_at timestamptz) loop
  if r.id is null or r.source_hash is null or r.source_hash !~ '^[a-f0-9]{64}$' or r.old_date is null or r.posted_date is null or r.old_date=r.posted_date or r.old_date>today or r.posted_date>today or abs(r.old_date-r.posted_date)>31 or r.symbol is null or r.currency is null or r.currency not in('SAR','USD') or r.amount is null or r.amount<=0 or r.amount::text in ('NaN','Infinity','-Infinity') or r.source_amount_sar is null or r.source_amount_sar<=0 or r.source_amount_sar::text in ('NaN','Infinity','-Infinity') or r.source_fx is null or r.source_fx<=0 or r.source_fx::text in ('NaN','Infinity','-Infinity') or r.expected_updated_at is null or r.amount*r.source_fx<>r.source_amount_sar or (r.currency='SAR' and r.source_fx<>1) then raise exception 'Date-only evidence must match amount and currency exactly.';end if;
  if count_done=n then
    if not exists(select 1 from public.verified_dividend_date_corrections j join public.investment_transactions i on i.id=j.transaction_id where j.batch_id=p_batch and j.user_id=uid and j.account_id=p_account and j.portfolio_id=p_portfolio and j.anchor_id=p_anchor and j.expected_balance=p_balance and j.transaction_id=r.id and j.source_hash=r.source_hash and j.old_date=r.old_date and j.posted_date=r.posted_date and j.source_amount_sar=r.source_amount_sar and j.source_fx=r.source_fx and j.before_row->>'symbol'=r.symbol and j.before_row->>'currency'=r.currency and (j.before_row->>'total')::numeric=r.amount and (j.before_row->>'updated_at')::timestamptz=r.expected_updated_at and j.after_row=to_jsonb(i)) then raise exception 'Conflicting or stale retry.';end if;
    continue;
  end if;
  if exists(select 1 from public.period_locks where user_id=uid and year_month in(to_char(r.old_date,'YYYY-MM'),to_char(r.posted_date,'YYYY-MM'))) then raise exception 'Historical accounting period locked.';end if;
  select * into t from public.investment_transactions where user_id=uid and account_id=p_account and portfolio_id=p_portfolio and id=r.id for update;
  if not found or t.type<>'dividend' or t.symbol is distinct from r.symbol or t.date is distinct from r.old_date::text or t.currency is distinct from r.currency or t.total is distinct from r.amount or t.updated_at is distinct from r.expected_updated_at or t.quantity<>0 or t.price<>0 or t.note is not null or t.idempotency_key is not null or t.linked_cash_account_id is not null or t.historical_dividend_restoration_id is not null or t.historical_transfer_restoration_id is not null or t.historical_external_contribution_id is not null or t.historical_false_transfer_reclassification_id is not null or t.reconciliation_adjustment_id is not null or t.verified_trade_history_repair_id is not null or t.verified_source_hash is not null then raise exception 'Dividend changed or already carries a historical linkage.';end if;
  if exists(select 1 from public.verified_dividend_date_corrections j where j.transaction_id=r.id or(j.user_id=uid and j.account_id=p_account and j.source_hash=r.source_hash)) or exists(select 1 from public.historical_dividend_restorations j where j.user_id=uid and j.account_id=p_account and j.source_hash=r.source_hash) then raise exception 'Source or transaction already corrected.';end if;
  if exists(select 1 from public.investment_transactions d where d.user_id=uid and d.account_id=p_account and d.id<>r.id and d.type='dividend' and upper(trim(d.symbol))=upper(trim(r.symbol)) and d.date between (r.posted_date-1)::text and (r.posted_date+1)::text and (d.currency is distinct from r.currency or d.total=r.amount)) then raise exception 'Possible duplicate statement dividend.';end if;
 end loop;
 if count_done=n then return jsonb_build_object('ok',true,'already_applied',true,'rows',n,'cash_delta',0);end if;
 select jsonb_agg(to_jsonb(x) order by type,currency) into before_totals from (select type,currency,count(*) n,sum(total) total from public.investment_transactions where user_id=uid and account_id=p_account group by type,currency)x;
 select jsonb_agg(to_jsonb(h) order by id) into before_holdings from public.holdings h where user_id=uid and portfolio_id=p_portfolio;
 before_capital:=public.verified_bundle_capital(p_account,'SAR');
 for r in select * from jsonb_to_recordset(p_rows) x(id uuid,source_hash text,old_date date,posted_date date,source_amount_sar numeric,source_fx numeric) loop
  select to_jsonb(t0) into before_j from public.investment_transactions t0 where id=r.id and user_id=uid;
  update public.investment_transactions set date=r.posted_date::text,note='historical_statement: verified dividend date; exact amount retained' where id=r.id and user_id=uid returning to_jsonb(investment_transactions) into after_j;
  if (before_j-'date'-'note'-'updated_at') is distinct from (after_j-'date'-'note'-'updated_at') then raise exception 'Unexpected change outside posting date.';end if;
  insert into public.verified_dividend_date_corrections(batch_id,user_id,account_id,portfolio_id,anchor_id,expected_balance,transaction_id,source_hash,old_date,posted_date,source_amount_sar,source_fx,before_row,after_row) values(p_batch,uid,p_account,p_portfolio,p_anchor,p_balance,r.id,r.source_hash,r.old_date,r.posted_date,r.source_amount_sar,r.source_fx,before_j,after_j);
 end loop;
 select jsonb_agg(to_jsonb(x) order by type,currency) into after_totals from (select type,currency,count(*) n,sum(total) total from public.investment_transactions where user_id=uid and account_id=p_account group by type,currency)x;
 select jsonb_agg(to_jsonb(h) order by id) into after_holdings from public.holdings h where user_id=uid and portfolio_id=p_portfolio;
 if after_totals is distinct from before_totals or after_holdings is distinct from before_holdings or public.verified_bundle_capital(p_account,'SAR') is distinct from before_capital or (select balance from public.accounts where id=p_account and user_id=uid) is distinct from p_balance then raise exception 'Cash, ledger amount or capital changed; rollback.';end if;
 return jsonb_build_object('ok',true,'already_applied',false,'rows',n,'cash_delta',0);
end;$$;
revoke execute on function public.apply_verified_dividend_posting_dates(uuid,uuid,uuid,uuid,numeric,jsonb) from public,anon,service_role;
grant execute on function public.apply_verified_dividend_posting_dates(uuid,uuid,uuid,uuid,numeric,jsonb) to authenticated;
