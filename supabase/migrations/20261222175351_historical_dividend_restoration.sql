-- Atomic statement-backed dividend restoration AFTER a separately verified cash anchor.
-- The dividend is economic income; the balancing basis reclassification is explicitly NOT
-- a withdrawal. The pair cancels on cash replay in its original currency, and accounts.balance
-- is never touched. This is not a tool to make an unmatched account balance look matched.
begin;
create table public.historical_dividend_restorations (
  id uuid primary key,
  user_id uuid not null references auth.users(id),
  account_id uuid not null references public.accounts(id),
  portfolio_id uuid not null references public.investment_portfolios(id),
  anchor_id uuid not null references public.reconciliation_adjustments(id),
  anchor_date date not null,
  batch_id uuid not null,
  source_hash text not null check (source_hash ~ '^[0-9a-f]{64}$'),
  posted_date date not null check (posted_date <= anchor_date),
  symbol text not null,
  currency text not null check (currency in ('SAR','USD')),
  amount numeric not null check (amount > 0 and amount <= 100000000),
  dividend_id uuid not null unique,
  basis_id uuid not null unique check (basis_id <> dividend_id),
  created_at timestamptz not null default now(),
  reversed_at timestamptz,
  unique (user_id, account_id, source_hash)
);
alter table public.historical_dividend_restorations enable row level security;
revoke all on public.historical_dividend_restorations from public, anon, authenticated;
-- Only the owner-scoped, approved-Admin RPCs below may create or reverse audit rows.
-- Direct client writes would bypass their anchor, duplicate and period checks.
grant select on public.historical_dividend_restorations to authenticated;
create policy historical_dividend_own_read on public.historical_dividend_restorations
  for select to authenticated using ((select auth.uid()) = user_id);
create policy historical_dividend_own_insert on public.historical_dividend_restorations
  for insert to authenticated with check ((select auth.uid()) = user_id and reversed_at is null
    and exists (select 1 from public.users u where u.id=(select auth.uid()) and lower(trim(u.role))='admin' and u.approved is true and not u.signup_rejected)
    and exists (select 1 from public.accounts a where a.id=historical_dividend_restorations.account_id and a.user_id=(select auth.uid()) and a.type='Investment' and lower(trim(coalesce(a.owner,''))) in ('','null','undefined'))
    and exists (select 1 from public.investment_portfolios p where p.id=historical_dividend_restorations.portfolio_id and p.account_id=historical_dividend_restorations.account_id and p.user_id=(select auth.uid()) and lower(trim(coalesce(p.owner,''))) in ('','null','undefined'))
    and exists (select 1 from public.reconciliation_adjustments r where r.id=historical_dividend_restorations.anchor_id and r.user_id=(select auth.uid())
      and r.entity_id=historical_dividend_restorations.account_id and r.entity_type='account' and r.mechanism='reconcile_balance'
      and r.status='applied' and r.effective_date=historical_dividend_restorations.anchor_date));
create policy historical_dividend_own_reverse on public.historical_dividend_restorations
  for update to authenticated using ((select auth.uid()) = user_id and reversed_at is null)
  with check ((select auth.uid()) = user_id and reversed_at is not null
    and exists (select 1 from public.users u where u.id=(select auth.uid()) and lower(trim(u.role))='admin' and u.approved is true and not u.signup_rejected));

alter table public.investment_transactions add column historical_dividend_restoration_id uuid
  references public.historical_dividend_restorations(id) on delete restrict;
create index historical_dividend_ledger_link_idx on public.investment_transactions(historical_dividend_restoration_id)
  where historical_dividend_restoration_id is not null;

create function public.guard_historical_dividend_legs()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare j public.historical_dividend_restorations%rowtype;
begin
  if tg_op = 'UPDATE' and old.historical_dividend_restoration_id is not null then
    raise exception 'Historical statement restoration cannot be edited; reverse its batch.';
  end if;
  if tg_op = 'DELETE' then
    if old.historical_dividend_restoration_id is null then return old; end if;
    select * into j from public.historical_dividend_restorations where id=old.historical_dividend_restoration_id;
    if not found or j.reversed_at is null then
      raise exception 'Historical statement restoration cannot be deleted; reverse its batch.';
    end if;
    return old;
  end if;
  if new.historical_dividend_restoration_id is null then
    if new.type='dividend' then
      -- Same account lock as restoration, so ordinary recording cannot race the batch.
      perform 1 from public.accounts where id=new.account_id and user_id=new.user_id for update;
      if exists(select 1 from public.historical_dividend_restorations r where r.user_id=new.user_id
        and r.account_id=new.account_id and r.reversed_at is null
        and regexp_replace(upper(trim(new.symbol)), '[.]SR$', '')=regexp_replace(r.symbol,'[.]SR$','')
        and left(new.date,10)::date between r.posted_date-1 and r.posted_date+1
        and (new.currency is distinct from r.currency or abs(new.total-r.amount)<=0.01)) then
        raise exception 'Possible duplicate of a verified historical dividend.';
      end if;
    end if;
    return new;
  end if;
  if tg_op <> 'INSERT' then raise exception 'Historical statement restoration cannot be attached to existing ledger rows.'; end if;
  select * into j from public.historical_dividend_restorations where id=new.historical_dividend_restoration_id;
  if not found or j.reversed_at is not null or new.user_id is distinct from j.user_id
    or new.account_id is distinct from j.account_id or new.portfolio_id is distinct from j.portfolio_id
    or new.currency is distinct from j.currency or new.total is distinct from j.amount
    or new.quantity is distinct from 0::numeric or new.price is distinct from 0::numeric then
    raise exception 'Historical statement ledger leg differs from its audit.';
  end if;
  if new.id=j.dividend_id and new.type='dividend' and new.symbol=j.symbol and new.date=j.posted_date::text then return new; end if;
  if new.id=j.basis_id and new.type='withdrawal' and new.symbol='CASH' and new.date=j.anchor_date::text
    and new.note like 'reconciliation:historical_basis:%' then return new; end if;
  raise exception 'Historical statement ledger leg differs from its audit.';
end;
$$;
revoke all on function public.guard_historical_dividend_legs() from public, anon;
create trigger historical_dividend_ledger_guard before insert or update or delete
  on public.investment_transactions for each row execute function public.guard_historical_dividend_legs();

-- At commit, every active audit must have two exact legs; a reversed audit must have none.
-- Direct one-sided insert/delete or audit status edit therefore also fails atomically.
create function public.assert_historical_dividend_pair()
returns trigger language plpgsql security invoker set search_path = '' as $$
declare k uuid; j public.historical_dividend_restorations%rowtype; n integer;
begin
  if tg_table_name='historical_dividend_restorations' then k:=new.id;
  elsif tg_op='DELETE' then k:=old.historical_dividend_restoration_id;
  else k:=new.historical_dividend_restoration_id; end if;
  if k is null then return null; end if;
  select * into j from public.historical_dividend_restorations where id=k;
  if not found then raise exception 'Historical dividend audit is missing.'; end if;
  select count(*) into n from public.investment_transactions where historical_dividend_restoration_id=k and user_id=j.user_id;
  if (j.reversed_at is null and n<>2) or (j.reversed_at is not null and n<>0) then
    raise exception 'Historical dividend pair is incomplete.';
  end if;
  return null;
end;
$$;
revoke execute on function public.assert_historical_dividend_pair() from public, anon;
create constraint trigger historical_dividend_audit_integrity after insert or update on public.historical_dividend_restorations
  deferrable initially deferred for each row execute function public.assert_historical_dividend_pair();
create constraint trigger historical_dividend_legs_integrity after insert or delete on public.investment_transactions
  deferrable initially deferred for each row execute function public.assert_historical_dividend_pair();

create function public.guard_historical_dividend_anchor()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if old.status='applied' and (new.status is distinct from old.status
      or new.reversed_by_adjustment_id is distinct from old.reversed_by_adjustment_id)
    and exists(select 1 from public.historical_dividend_restorations r where r.anchor_id=old.id and r.reversed_at is null)
    then raise exception 'Reverse active historical dividend batches before reversing their cash anchor.'; end if;
  return new;
end;
$$;
revoke execute on function public.guard_historical_dividend_anchor() from public, anon;
create trigger historical_dividend_anchor_guard before update on public.reconciliation_adjustments
  for each row execute function public.guard_historical_dividend_anchor();

create function public.restore_historical_dividends(
  p_account_id uuid, p_portfolio_id uuid, p_anchor_id uuid,
  p_expected_balance numeric, p_batch_id uuid, p_rows jsonb
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  uid uuid := auth.uid();
  anchor public.reconciliation_adjustments%rowtype;
  r record; j public.historical_dividend_restorations%rowtype;
  row_count integer; existing_count integer; current_balance numeric;
  jid uuid; did uuid; bid uuid; found_count integer;
begin
  if uid is null then raise exception 'Authentication required.'; end if;
  if not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
    then raise exception 'Only approved account owners with Admin role can restore or reverse statement history.'; end if;
  if p_batch_id is null or p_expected_balance is null or p_rows is null or jsonb_typeof(p_rows)<>'array' then
    raise exception 'Verified batch, balance and statement rows are required.';
  end if;
  row_count := jsonb_array_length(p_rows);
  if row_count < 1 or row_count > 500 then raise exception 'Invalid batch size.'; end if;
  -- Lock the owner account; never write its current balance.
  select balance into current_balance from public.accounts
    where id=p_account_id and user_id=uid and type='Investment' and lower(trim(coalesce(owner,''))) in ('','null','undefined') for update;
  if not found then raise exception 'Investment account not found.'; end if;
  if not exists(select 1 from public.investment_portfolios
    where id=p_portfolio_id and user_id=uid and account_id=p_account_id and lower(trim(coalesce(owner,''))) in ('','null','undefined')) then
    raise exception 'Portfolio does not belong to the account.';
  end if;
  -- Verify entire request before any insert; exact retry is safe even after new real activity.
  select count(*) into existing_count from public.historical_dividend_restorations
    where user_id=uid and batch_id=p_batch_id;
  if existing_count <> 0 and existing_count <> row_count then raise exception 'Conflicting batch retry.'; end if;
  for r in select * from jsonb_to_recordset(p_rows)
    as x(source_hash text, posted_date date, symbol text, currency text, amount numeric)
  loop
    if r.source_hash is null or r.source_hash !~ '^[0-9a-f]{64}$' or r.posted_date is null
       or r.symbol is null or r.symbol !~ '^[A-Z0-9][A-Z0-9._-]{0,31}$'
       or r.currency is null or r.currency not in ('SAR','USD') or r.amount is null
       or not(r.amount > 0 and r.amount <= 100000000) then raise exception 'Invalid statement dividend.'; end if;
    select count(*) into found_count from jsonb_to_recordset(p_rows)
      as x(source_hash text, posted_date date, symbol text, currency text, amount numeric)
      where x.source_hash = r.source_hash or (x.symbol=r.symbol and x.posted_date=r.posted_date
        and x.currency=r.currency and x.amount=r.amount);
    if found_count <> 1 then raise exception 'Duplicate or ambiguous source in batch.'; end if;
    if existing_count <> 0 then
      select * into j from public.historical_dividend_restorations
        where user_id=uid and batch_id=p_batch_id and source_hash=r.source_hash;
      if not found or j.reversed_at is not null or j.account_id<>p_account_id or j.portfolio_id<>p_portfolio_id
        or j.anchor_id<>p_anchor_id or j.posted_date<>r.posted_date or j.symbol<>r.symbol
        or j.currency<>r.currency or j.amount<>r.amount
        or not exists (select 1 from public.investment_transactions where id=j.dividend_id and user_id=uid)
        or not exists (select 1 from public.investment_transactions where id=j.basis_id and user_id=uid)
      then raise exception 'Conflicting or incomplete batch retry.'; end if;
    end if;
  end loop;
  if existing_count <> 0 then
    return jsonb_build_object('ok',true,'already_applied',true,'rows',row_count,'cash_delta',0);
  end if;

  select * into anchor from public.reconciliation_adjustments
  where id=p_anchor_id and user_id=uid and entity_type='account' and entity_id=p_account_id
    and mechanism='reconcile_balance' and status='applied' and reversed_by_adjustment_id is null;
  if not found or anchor.actual_value is distinct from current_balance
    or current_balance is distinct from p_expected_balance
    or anchor.effective_date<>(timezone('Asia/Riyadh',now()))::date then
    raise exception 'A same-day independently verified current cash anchor must match exactly.';
  end if;
  if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(anchor.effective_date,'YYYY-MM'))
    then raise exception 'Cash anchor period locked.'; end if;

  for r in select * from jsonb_to_recordset(p_rows)
    as x(source_hash text, posted_date date, symbol text, currency text, amount numeric)
  loop
    if r.posted_date > anchor.effective_date then raise exception 'Statement date is after anchor.'; end if;
    if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(r.posted_date,'YYYY-MM'))
      then raise exception 'Statement period locked.'; end if;
    if exists(select 1 from public.historical_dividend_restorations
      where user_id=uid and account_id=p_account_id and source_hash=r.source_hash)
      then raise exception 'Statement reference was already used.'; end if;
    -- A near-date, equivalent or ambiguously denominated dividend must be reviewed first.
    if exists(select 1 from public.investment_transactions t where t.user_id=uid and t.account_id=p_account_id
      and t.type='dividend' and regexp_replace(upper(trim(t.symbol)),'[.]SR$','')=regexp_replace(r.symbol,'[.]SR$','')
      and (case when t.date ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}' then left(t.date,10)::date else null end)
        between r.posted_date-35 and r.posted_date+35
      and ((t.currency is not distinct from r.currency and abs(t.total-r.amount)<=0.01)
        or t.currency is distinct from r.currency))
    then raise exception 'Possible pre-existing dividend; review before restoration.'; end if;
  end loop;

  for r in select * from jsonb_to_recordset(p_rows)
    as x(source_hash text, posted_date date, symbol text, currency text, amount numeric)
  loop
    jid:=gen_random_uuid(); did:=gen_random_uuid(); bid:=gen_random_uuid();
    insert into public.historical_dividend_restorations(id,user_id,account_id,portfolio_id,anchor_id,anchor_date,
      batch_id,source_hash,posted_date,symbol,currency,amount,dividend_id,basis_id)
    values(jid,uid,p_account_id,p_portfolio_id,p_anchor_id,anchor.effective_date,
      p_batch_id,r.source_hash,r.posted_date,r.symbol,r.currency,r.amount,did,bid);
    insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,note,idempotency_key,historical_dividend_restoration_id)
    values
      (did,uid,p_account_id,p_portfolio_id,r.posted_date::text,'dividend',r.symbol,0,0,r.amount,r.currency,
       'historical_statement: verified dividend; current cash already anchored', 'hist-dividend:'||r.source_hash,jid),
      (bid,uid,p_account_id,p_portfolio_id,anchor.effective_date::text,'withdrawal','CASH',0,0,r.amount,r.currency,
       'reconciliation:historical_basis: statement restoration; NOT an actual withdrawal', 'hist-basis:'||r.source_hash,jid);
  end loop;
  return jsonb_build_object('ok',true,'already_applied',false,'rows',row_count,'cash_delta',0);
end;
$$;
revoke execute on function public.restore_historical_dividends(uuid,uuid,uuid,numeric,uuid,jsonb) from public, anon;
grant execute on function public.restore_historical_dividends(uuid,uuid,uuid,numeric,uuid,jsonb) to authenticated;

create function public.reverse_historical_dividend_batch(p_account_id uuid,p_batch_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare uid uuid:=auth.uid(); j record; n integer:=0; removed integer;
begin
  if uid is null then raise exception 'Authentication required.'; end if;
  if not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
    then raise exception 'Only approved account owners with Admin role can restore or reverse statement history.'; end if;
  perform 1 from public.accounts where id=p_account_id and user_id=uid and type='Investment' and lower(trim(coalesce(owner,''))) in ('','null','undefined') for update;
  if not found then raise exception 'Investment account not found.'; end if;
  if not exists(select 1 from public.historical_dividend_restorations where user_id=uid and account_id=p_account_id and batch_id=p_batch_id)
    then raise exception 'Batch not found.'; end if;
  for j in select * from public.historical_dividend_restorations
    where user_id=uid and account_id=p_account_id and batch_id=p_batch_id and reversed_at is null
  loop
    if exists(select 1 from public.period_locks where user_id=uid
      and year_month in(to_char(j.posted_date,'YYYY-MM'),to_char(j.anchor_date,'YYYY-MM'))) then
      raise exception 'Statement or anchor period locked.';
    end if;
    update public.historical_dividend_restorations set reversed_at=now() where id=j.id and user_id=uid;
    delete from public.investment_transactions where user_id=uid and historical_dividend_restoration_id=j.id
      and id in(j.dividend_id,j.basis_id);
    get diagnostics removed = row_count;
    if removed<>2 then raise exception 'Incomplete pair; reversal rolled back.'; end if;
    n:=n+1;
  end loop;
  return jsonb_build_object('ok',true,'reversed_rows',n,'cash_delta',0);
end;
$$;
revoke execute on function public.reverse_historical_dividend_batch(uuid,uuid) from public, anon;
grant execute on function public.reverse_historical_dividend_batch(uuid,uuid) to authenticated;
commit;
