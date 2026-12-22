-- Restore only a corroborated principal transfer between two separately reconciled accounts.
-- Preserve each statement posting date, record principal once and reclassify the verified
-- cash basis without changing either current stored balance. No fees, FX or guesses.
begin;
create table public.historical_transfer_restorations (
  id uuid primary key, user_id uuid not null references auth.users(id),
  debit_account_id uuid not null references public.accounts(id),
  credit_account_id uuid not null references public.accounts(id),
  debit_anchor_id uuid not null references public.reconciliation_adjustments(id),
  credit_anchor_id uuid not null references public.reconciliation_adjustments(id),
  debit_date date not null, credit_date date not null, anchor_date date not null,
  debit_source_hash text not null check(debit_source_hash ~ '^[0-9a-f]{64}$'),
  credit_source_hash text not null check(credit_source_hash ~ '^[0-9a-f]{64}$'),
  currency text not null check(currency in ('SAR','USD')),
  amount numeric not null check(amount>0 and amount<=100000000 and amount=round(amount,2)),
  investment_portfolio_id uuid references public.investment_portfolios(id),
  debit_is_investment boolean not null, credit_is_investment boolean not null,
  debit_principal_id uuid not null unique, credit_principal_id uuid not null unique,
  debit_basis_id uuid not null unique, credit_basis_id uuid not null unique,
  created_at timestamptz not null default now(), reversed_at timestamptz,
  unique(user_id,debit_account_id,debit_source_hash), unique(user_id,credit_account_id,credit_source_hash),
  check(debit_account_id<>credit_account_id and debit_source_hash<>credit_source_hash),
  check(debit_date<=anchor_date and credit_date<=anchor_date and abs(debit_date-credit_date)<=7),
  check(not(debit_is_investment and credit_is_investment)),
  check((investment_portfolio_id is not null)=(debit_is_investment or credit_is_investment))
);
alter table public.historical_transfer_restorations enable row level security;
revoke all on public.historical_transfer_restorations from public, anon, authenticated;
-- Only the owner-scoped, approved-Admin RPCs below may create or reverse audit rows.
-- Direct client writes would bypass their anchor, duplicate and period checks.
grant select on public.historical_transfer_restorations to authenticated;
create policy historical_transfer_read on public.historical_transfer_restorations for select to authenticated
  using((select auth.uid())=user_id);
create policy historical_transfer_insert on public.historical_transfer_restorations for insert to authenticated
  with check((select auth.uid())=user_id and reversed_at is null
    and exists(select 1 from public.users u where u.id=(select auth.uid()) and lower(trim(u.role))='admin' and u.approved is true and not u.signup_rejected)
    and exists(select 1 from public.accounts a where a.id=historical_transfer_restorations.debit_account_id and a.user_id=(select auth.uid()))
    and exists(select 1 from public.accounts a where a.id=historical_transfer_restorations.credit_account_id and a.user_id=(select auth.uid()))
    and exists(select 1 from public.reconciliation_adjustments a where a.id=historical_transfer_restorations.debit_anchor_id and a.entity_id=historical_transfer_restorations.debit_account_id and a.user_id=(select auth.uid()))
    and exists(select 1 from public.reconciliation_adjustments a where a.id=historical_transfer_restorations.credit_anchor_id and a.entity_id=historical_transfer_restorations.credit_account_id and a.user_id=(select auth.uid()))
    and (investment_portfolio_id is null or exists(select 1 from public.investment_portfolios p where p.id=historical_transfer_restorations.investment_portfolio_id and p.user_id=(select auth.uid()))));
create policy historical_transfer_reverse on public.historical_transfer_restorations for update to authenticated
  using((select auth.uid())=user_id and reversed_at is null)
  with check((select auth.uid())=user_id and reversed_at is not null
    and exists(select 1 from public.users u where u.id=(select auth.uid()) and lower(trim(u.role))='admin' and u.approved is true and not u.signup_rejected));
alter table public.transactions add column historical_transfer_restoration_id uuid references public.historical_transfer_restorations(id) on delete restrict;
alter table public.investment_transactions add column historical_transfer_restoration_id uuid references public.historical_transfer_restorations(id) on delete restrict;
create index historical_transfer_cash_legs_idx on public.transactions(historical_transfer_restoration_id) where historical_transfer_restoration_id is not null;
create index historical_transfer_investment_legs_idx on public.investment_transactions(historical_transfer_restoration_id) where historical_transfer_restoration_id is not null;

-- Validate every imported leg against the authoritative immutable audit and block individual mutations.
create function public.guard_historical_transfer_legs() returns trigger language plpgsql security invoker set search_path='' as $$
declare j public.historical_transfer_restorations%rowtype;
  leg_account uuid; expected_signed numeric; expected_date date; expected_investment boolean; is_principal boolean;
  is_debit boolean; expected_other uuid; is_investment boolean:=tg_table_name='investment_transactions';
begin
  if tg_op='UPDATE' and old.historical_transfer_restoration_id is not null then raise exception 'Reverse the complete historical transfer instead of editing a leg.'; end if;
  if tg_op='DELETE' then
    if old.historical_transfer_restoration_id is null then return old; end if;
    select * into j from public.historical_transfer_restorations where id=old.historical_transfer_restoration_id;
    if not found or j.reversed_at is null then raise exception 'Reverse the complete historical transfer instead of deleting a leg.'; end if;
    return old;
  end if;
  if new.historical_transfer_restoration_id is null then return new; end if;
  if tg_op<>'INSERT' then raise exception 'Cannot attach restoration to an existing row.'; end if;
  select * into j from public.historical_transfer_restorations where id=new.historical_transfer_restoration_id;
  if not found or j.reversed_at is not null or new.user_id is distinct from j.user_id then raise exception 'Historical transfer audit is not valid.'; end if;
  if new.id=j.debit_principal_id or new.id=j.debit_basis_id then
    is_debit:=true; leg_account:=j.debit_account_id; expected_other:=j.credit_account_id; expected_investment:=j.debit_is_investment;
    is_principal:=new.id=j.debit_principal_id; expected_signed:=case when is_principal then -j.amount else j.amount end;
    expected_date:=case when is_principal then j.debit_date else j.anchor_date end;
  elsif new.id=j.credit_principal_id or new.id=j.credit_basis_id then
    is_debit:=false; leg_account:=j.credit_account_id; expected_other:=j.debit_account_id; expected_investment:=j.credit_is_investment;
    is_principal:=new.id=j.credit_principal_id; expected_signed:=case when is_principal then j.amount else -j.amount end;
    expected_date:=case when is_principal then j.credit_date else j.anchor_date end;
  else raise exception 'Unexpected historical transfer leg.'; end if;
  if is_investment<>expected_investment or new.date::date is distinct from expected_date then raise exception 'Historical transfer leg differs from audit.'; end if;
  if is_investment then
    if new.account_id is distinct from leg_account or new.portfolio_id is distinct from j.investment_portfolio_id or new.currency is distinct from j.currency
      or new.symbol<>'CASH' or new.total<>abs(expected_signed) or new.quantity<>0 or new.price<>0
      or new.type is distinct from (case when expected_signed<0 then 'withdrawal' else 'deposit' end)
      or (is_principal and new.linked_cash_account_id is distinct from expected_other)
      or (not is_principal and (new.linked_cash_account_id is not null or coalesce(new.note,'') not like 'reconciliation:historical_transfer_basis:%'))
    then raise exception 'Investment transfer leg differs from audit.'; end if;
  else
    if new."accountId" is distinct from leg_account or new.amount is distinct from expected_signed or new.status is distinct from 'Approved'
      or new.type is distinct from (case when expected_signed<0 then 'expense' else 'income' end)
      or (is_principal and (new.category is distinct from 'Transfer' or new."transferGroupId" is distinct from j.id
        or new."transferRole" is distinct from (case when is_debit then 'principal_out' else 'principal_in' end)))
      or (not is_principal and (new.category is distinct from 'Reconciliation Adjustment' or new."transferGroupId" is not null or new."transferRole" is not null
        or coalesce(new.note,'') not like 'reconciliation:historical_transfer_basis:%'))
    then raise exception 'Cash transfer leg differs from audit.'; end if;
  end if;
  return new;
end;
$$;
revoke execute on function public.guard_historical_transfer_legs() from public,anon;
create trigger historical_transfer_cash_guard before insert or update or delete on public.transactions for each row execute function public.guard_historical_transfer_legs();
create trigger historical_transfer_investment_guard before insert or update or delete on public.investment_transactions for each row execute function public.guard_historical_transfer_legs();

create function public.assert_historical_transfer_legs() returns trigger language plpgsql security invoker set search_path='' as $$
declare k uuid; j public.historical_transfer_restorations%rowtype; n integer;
begin
  if tg_table_name='historical_transfer_restorations' then k:=new.id;
  elsif tg_op='DELETE' then k:=old.historical_transfer_restoration_id;
  else k:=new.historical_transfer_restoration_id; end if;
  if k is null then return null; end if;
  select * into j from public.historical_transfer_restorations where id=k;
  if not found then raise exception 'Historical transfer audit is missing.'; end if;
  select (select count(*) from public.transactions where historical_transfer_restoration_id=k and user_id=j.user_id)
    +(select count(*) from public.investment_transactions where historical_transfer_restoration_id=k and user_id=j.user_id) into n;
  if (j.reversed_at is null and n<>4) or (j.reversed_at is not null and n<>0) then raise exception 'Historical transfer group is incomplete.'; end if;
  return null;
end;
$$;
revoke execute on function public.assert_historical_transfer_legs() from public,anon;
create constraint trigger historical_transfer_audit_integrity after insert or update on public.historical_transfer_restorations deferrable initially deferred for each row execute function public.assert_historical_transfer_legs();
create constraint trigger historical_transfer_cash_integrity after insert or delete on public.transactions deferrable initially deferred for each row execute function public.assert_historical_transfer_legs();
create constraint trigger historical_transfer_investment_integrity after insert or delete on public.investment_transactions deferrable initially deferred for each row execute function public.assert_historical_transfer_legs();

create function public.guard_historical_transfer_anchor() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if old.status in ('applied','noop') and (new.status is distinct from old.status or new.reversed_by_adjustment_id is distinct from old.reversed_by_adjustment_id)
  and exists(select 1 from public.historical_transfer_restorations r where (r.debit_anchor_id=old.id or r.credit_anchor_id=old.id) and r.reversed_at is null)
 then raise exception 'Reverse the historical transfer before reversing its cash anchor.'; end if; return new;
end;
$$;
revoke execute on function public.guard_historical_transfer_anchor() from public,anon;
create trigger historical_transfer_anchor_guard before update on public.reconciliation_adjustments for each row execute function public.guard_historical_transfer_anchor();

create function public.restore_historical_transfer(
 p_id uuid,p_debit_account uuid,p_credit_account uuid,p_debit_anchor uuid,p_credit_anchor uuid,
 p_debit_balance numeric,p_credit_balance numeric,p_debit_date date,p_credit_date date,
 p_debit_source_hash text,p_credit_source_hash text,p_currency text,p_amount numeric,p_investment_portfolio uuid default null
) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); d public.accounts%rowtype; c public.accounts%rowtype;
 ad public.reconciliation_adjustments%rowtype; ac public.reconciliation_adjustments%rowtype;
 j public.historical_transfer_restorations%rowtype; today date:=(timezone('Asia/Riyadh',now()))::date;
 x record; leg_signed numeric; leg_date date; leg_id uuid; basis_signed numeric; basis_id uuid;
 other_id uuid; invested boolean; n integer;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.'; end if;
 if p_id is null or p_debit_account is null or p_credit_account is null or p_debit_account=p_credit_account or
    p_debit_anchor is null or p_credit_anchor is null or p_debit_balance is null or p_credit_balance is null or
    p_debit_source_hash is null or p_credit_source_hash is null or p_debit_source_hash=p_credit_source_hash
    or p_debit_source_hash !~ '^[0-9a-f]{64}$' or p_credit_source_hash !~ '^[0-9a-f]{64}$'
    or p_currency is null or p_currency not in ('SAR','USD') or p_amount is null or not(p_amount>0 and p_amount<=100000000 and p_amount=round(p_amount,2))
    or p_debit_date is null or p_credit_date is null or abs(p_debit_date-p_credit_date)>7 then raise exception 'Invalid verified transfer evidence.'; end if;
 -- Lock the two accounts consistently to serialize restorations; never mutate balances.
 perform 1 from public.accounts where user_id=uid and id in(p_debit_account,p_credit_account) order by id for update;
 get diagnostics n=row_count; if n<>2 then raise exception 'Both owner accounts must be accessible.'; end if;
 select * into d from public.accounts where id=p_debit_account and user_id=uid;
 select * into c from public.accounts where id=p_credit_account and user_id=uid;
 if lower(trim(coalesce(d.owner,''))) not in ('','null','undefined') or lower(trim(coalesce(c.owner,''))) not in ('','null','undefined') then raise exception 'Managed accounts are excluded.'; end if;
 if not ((d.type in ('Checking','Savings') and c.type in ('Checking','Savings','Credit','Investment'))
   or (d.type='Investment' and c.type in ('Checking','Savings'))) then raise exception 'Unsupported historical principal route.'; end if;
 if coalesce(d.currency,'SAR')<>p_currency or coalesce(c.currency,'SAR')<>p_currency then raise exception 'Historical FX transfers are not supported.'; end if;
 if d.type='Investment' or c.type='Investment' then
   if not exists(select 1 from public.investment_portfolios where id=p_investment_portfolio and user_id=uid
      and account_id=case when d.type='Investment' then d.id else c.id end and lower(trim(coalesce(owner,''))) in ('','null','undefined')) then raise exception 'Verified investment portfolio required.'; end if;
 elsif p_investment_portfolio is not null then raise exception 'Unexpected investment portfolio.'; end if;
 select * into j from public.historical_transfer_restorations where id=p_id and user_id=uid;
 if found then
   if j.reversed_at is not null or j.debit_account_id<>d.id or j.credit_account_id<>c.id or j.debit_anchor_id<>p_debit_anchor or j.credit_anchor_id<>p_credit_anchor
     or j.debit_date<>p_debit_date or j.credit_date<>p_credit_date or j.debit_source_hash<>p_debit_source_hash or j.credit_source_hash<>p_credit_source_hash
     or j.currency<>p_currency or j.amount<>p_amount or j.investment_portfolio_id is distinct from p_investment_portfolio then raise exception 'Conflicting historical transfer retry.'; end if;
   select (select count(*) from public.transactions where historical_transfer_restoration_id=j.id and user_id=uid)
     +(select count(*) from public.investment_transactions where historical_transfer_restoration_id=j.id and user_id=uid) into n;
   if n<>4 then raise exception 'Historical transfer retry is incomplete.'; end if;
   return jsonb_build_object('ok',true,'already_applied',true,'cash_delta',0);
 end if;
 select * into ad from public.reconciliation_adjustments where id=p_debit_anchor and user_id=uid and entity_type='account' and entity_id=d.id and mechanism='reconcile_balance' and status in ('applied','noop') and reversed_by_adjustment_id is null;
 if not found or ad.effective_date<>today or ad.actual_value is distinct from d.balance or d.balance is distinct from p_debit_balance then raise exception 'Debit cash anchor is not current and matched.'; end if;
 select * into ac from public.reconciliation_adjustments where id=p_credit_anchor and user_id=uid and entity_type='account' and entity_id=c.id and mechanism='reconcile_balance' and status in ('applied','noop') and reversed_by_adjustment_id is null;
 if not found or ac.effective_date<>today or ac.actual_value is distinct from c.balance or c.balance is distinct from p_credit_balance then raise exception 'Credit cash anchor is not current and matched.'; end if;
 if p_debit_date>today or p_credit_date>today or exists(select 1 from public.period_locks where user_id=uid and year_month in(to_char(today,'YYYY-MM'),to_char(p_debit_date,'YYYY-MM'),to_char(p_credit_date,'YYYY-MM'))) then raise exception 'Invalid or locked historical period.'; end if;
 if exists(select 1 from public.historical_transfer_restorations h where h.user_id=uid and
    ((h.debit_account_id=d.id and h.debit_source_hash=p_debit_source_hash) or (h.credit_account_id=d.id and h.credit_source_hash=p_debit_source_hash)
    or (h.credit_account_id=c.id and h.credit_source_hash=p_credit_source_hash) or (h.debit_account_id=c.id and h.debit_source_hash=p_credit_source_hash))) then raise exception 'Statement reference already restored.'; end if;
 -- Conservative duplicate matching; any possible prior same-amount leg requires separate review.
 for x in select d.id account_id,d.type account_type,p_debit_date posted_date,-p_amount signed_amount
   union all select c.id,c.type,p_credit_date,p_amount
 loop
  if x.account_type='Investment' then
   if exists(select 1 from public.investment_transactions t where t.user_id=uid and t.account_id=x.account_id
       and t.type=case when x.signed_amount<0 then 'withdrawal' else 'deposit' end
       and left(t.date,10)::date between x.posted_date-7 and x.posted_date+7
       and coalesce(t.note,'') not like 'reconciliation:%'
       and (t.currency is distinct from p_currency or abs(t.total-abs(x.signed_amount))<=0.01)) then raise exception 'Possible pre-existing investment transfer leg.'; end if;
  else
   if exists(select 1 from public.transactions t where t.user_id=uid and t."accountId"=x.account_id
       and t.date between x.posted_date-7 and x.posted_date+7 and abs(t.amount-x.signed_amount)<=0.01
       and coalesce(t.category,'') not in ('Reconciliation Adjustment','Opening Balance')) then raise exception 'Possible pre-existing cash transfer leg.'; end if;
  end if;
 end loop;
 insert into public.historical_transfer_restorations(id,user_id,debit_account_id,credit_account_id,debit_anchor_id,credit_anchor_id,
  debit_date,credit_date,anchor_date,debit_source_hash,credit_source_hash,currency,amount,investment_portfolio_id,debit_is_investment,credit_is_investment,
  debit_principal_id,credit_principal_id,debit_basis_id,credit_basis_id)
 values(p_id,uid,d.id,c.id,ad.id,ac.id,p_debit_date,p_credit_date,today,p_debit_source_hash,p_credit_source_hash,p_currency,p_amount,p_investment_portfolio,
  d.type='Investment',c.type='Investment',gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid()) returning * into j;
 for x in select d.id account_id,c.id other_account,j.debit_principal_id principal_id,j.debit_basis_id basis_id,j.debit_date posted_date,-p_amount signed_amount,j.debit_is_investment invested
   union all select c.id,d.id,j.credit_principal_id,j.credit_basis_id,j.credit_date,p_amount,j.credit_is_investment
 loop
  if x.invested then
   insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,linked_cash_account_id,note,idempotency_key,historical_transfer_restoration_id)
    values (x.principal_id,uid,x.account_id,p_investment_portfolio,x.posted_date::text,case when x.signed_amount<0 then 'withdrawal' else 'deposit' end,'CASH',0,0,p_amount,p_currency,x.other_account,'historical_statement: corroborated transfer','hist-transfer:'||x.principal_id,p_id),
    (x.basis_id,uid,x.account_id,p_investment_portfolio,today::text,case when x.signed_amount<0 then 'deposit' else 'withdrawal' end,'CASH',0,0,p_amount,p_currency,null,'reconciliation:historical_transfer_basis: NOT a cash movement','hist-transfer-basis:'||x.basis_id,p_id);
  else
   insert into public.transactions(id,user_id,date,description,amount,type,"accountId",category,"transferGroupId","transferRole",note,status,historical_transfer_restoration_id)
    values(x.principal_id,uid,x.posted_date,'Historical statement transfer principal',x.signed_amount,case when x.signed_amount<0 then 'expense' else 'income' end,x.account_id,'Transfer',p_id,case when x.signed_amount<0 then 'principal_out' else 'principal_in' end,'historical_statement: corroborated transfer','Approved',p_id),
    (x.basis_id,uid,today,'Historical transfer basis — not actual cash movement',-x.signed_amount,case when x.signed_amount<0 then 'income' else 'expense' end,x.account_id,'Reconciliation Adjustment',null,null,'reconciliation:historical_transfer_basis: NOT a cash movement','Approved',p_id);
  end if;
 end loop;
 return jsonb_build_object('ok',true,'already_applied',false,'cash_delta',0);
end;
$$;
revoke execute on function public.restore_historical_transfer(uuid,uuid,uuid,uuid,uuid,numeric,numeric,date,date,text,text,text,numeric,uuid) from public,anon;
grant execute on function public.restore_historical_transfer(uuid,uuid,uuid,uuid,uuid,numeric,numeric,date,date,text,text,text,numeric,uuid) to authenticated;

create function public.reverse_historical_transfer(p_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();j public.historical_transfer_restorations%rowtype; n integer; m integer;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.'; end if;
 select * into j from public.historical_transfer_restorations where id=p_id and user_id=uid;
 if not found then raise exception 'Historical transfer not found.'; end if;
 perform 1 from public.accounts where user_id=uid and id in(j.debit_account_id,j.credit_account_id) order by id for update;
 get diagnostics n=row_count; if n<>2 then raise exception 'Owner accounts not accessible.'; end if;
 select * into j from public.historical_transfer_restorations where id=p_id and user_id=uid;
 if j.reversed_at is not null then return jsonb_build_object('ok',true,'already_reversed',true,'cash_delta',0); end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month in(to_char(j.anchor_date,'YYYY-MM'),to_char(j.debit_date,'YYYY-MM'),to_char(j.credit_date,'YYYY-MM'))) then raise exception 'Historical transfer period locked.'; end if;
 update public.historical_transfer_restorations set reversed_at=now() where id=p_id and user_id=uid;
 delete from public.transactions where user_id=uid and historical_transfer_restoration_id=p_id;
 get diagnostics n=row_count;
 delete from public.investment_transactions where user_id=uid and historical_transfer_restoration_id=p_id;
 get diagnostics m=row_count;
 if n+m<>4 then raise exception 'Incomplete historical transfer; reversal rolled back.'; end if;
 return jsonb_build_object('ok',true,'already_reversed',false,'cash_delta',0);
end;
$$;
revoke execute on function public.reverse_historical_transfer(uuid) from public,anon;
grant execute on function public.reverse_historical_transfer(uuid) to authenticated;
commit;
