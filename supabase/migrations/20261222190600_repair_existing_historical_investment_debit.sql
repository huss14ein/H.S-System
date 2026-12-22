-- A separately verified bank debit already in the ledger as an expense must not be
-- charged a second time. Reclassify its original ID and add the missing investment-side pair.
begin;
alter table public.historical_transfer_restorations add column existing_debit_snapshot jsonb;
alter table public.historical_transfer_restorations add constraint historical_transfer_existing_debit_scope check (
 existing_debit_snapshot is null or (jsonb_typeof(existing_debit_snapshot)='object' and
   existing_debit_snapshot->>'id'=debit_principal_id::text and not debit_is_investment and credit_is_investment));
create or replace function public.guard_historical_transfer_legs() returns trigger language plpgsql security invoker set search_path='' as $$
declare j public.historical_transfer_restorations%rowtype;
  leg_account uuid; expected_signed numeric; expected_date date; expected_investment boolean; is_principal boolean;
  is_debit boolean; expected_other uuid; is_investment boolean:=tg_table_name='investment_transactions';
begin
  if tg_op='UPDATE' and old.historical_transfer_restoration_id is not null then
    select * into j from public.historical_transfer_restorations where id=old.historical_transfer_restoration_id;
    if found and not is_investment and j.existing_debit_snapshot is not null and j.reversed_at is not null
      and old.id=j.debit_principal_id and new.historical_transfer_restoration_id is null
      and (to_jsonb(new)-'updated_at')=(j.existing_debit_snapshot-'updated_at') then return new; end if;
    raise exception 'Reverse the complete historical transfer instead of editing a leg.';
  end if;
  if tg_op='DELETE' then
    if old.historical_transfer_restoration_id is null then return old; end if;
    select * into j from public.historical_transfer_restorations where id=old.historical_transfer_restoration_id;
    if not found or j.reversed_at is null then raise exception 'Reverse the complete historical transfer instead of deleting a leg.'; end if;
    if not is_investment and j.existing_debit_snapshot is not null and old.id=j.debit_principal_id
      then raise exception 'The original bank debit must be restored, never deleted.'; end if;
    return old;
  end if;
  if new.historical_transfer_restoration_id is null then return new; end if;
  select * into j from public.historical_transfer_restorations where id=new.historical_transfer_restoration_id;
  if not found or j.reversed_at is not null or new.user_id is distinct from j.user_id then raise exception 'Historical transfer audit is not valid.'; end if;
  if tg_op='UPDATE' and (is_investment or j.existing_debit_snapshot is null or old.id<>j.debit_principal_id
    or new.id<>old.id or to_jsonb(old)<>j.existing_debit_snapshot)
    then raise exception 'Cannot attach restoration to an unverified existing row.'; end if;
  if tg_op='INSERT' and j.existing_debit_snapshot is not null and new.id in(j.debit_principal_id,j.debit_basis_id)
    then raise exception 'A repaired bank debit cannot be inserted twice.'; end if;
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
create or replace function public.assert_historical_transfer_legs() returns trigger language plpgsql security invoker set search_path='' as $$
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
  if (j.reversed_at is null and n<>(case when j.existing_debit_snapshot is null then 4 else 3 end)) or (j.reversed_at is not null and n<>0) then raise exception 'Historical transfer group is incomplete.'; end if;
  return null;
end;
$$;
create or replace function public.reverse_historical_transfer(p_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();j public.historical_transfer_restorations%rowtype; n integer; m integer; prior public.transactions%rowtype;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.'; end if;
 select * into j from public.historical_transfer_restorations where id=p_id and user_id=uid;
 if not found then raise exception 'Historical transfer not found.'; end if;
 perform 1 from public.accounts where user_id=uid and id in(j.debit_account_id,j.credit_account_id) order by id for update;
 get diagnostics n=row_count; if n<>2 then raise exception 'Owner accounts not accessible.'; end if;
 select * into j from public.historical_transfer_restorations where id=p_id and user_id=uid;
 if j.reversed_at is not null then return jsonb_build_object('ok',true,'already_reversed',true,'cash_delta',0); end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month in(to_char(j.anchor_date,'YYYY-MM'),to_char(j.debit_date,'YYYY-MM'),to_char(j.credit_date,'YYYY-MM'))) then raise exception 'Historical transfer period locked.'; end if;
 if j.existing_debit_snapshot is not null then
   prior:=jsonb_populate_record(null::public.transactions,j.existing_debit_snapshot);
   if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(prior.date,'YYYY-MM'))
     then raise exception 'Original bank period is locked.'; end if;
   if exists(select 1 from public.budget_shared_transactions where source_transaction_id=prior.id and contributor_user_id=uid)
     or exists(select 1 from public.budget_shares where shared_with_user_id=uid and (category is null or lower(category) in ('all',lower(coalesce(prior."budgetCategory",prior.budget_category,'')))))
     then raise exception 'Shared budget history requires separate review.'; end if;
 end if;
 update public.historical_transfer_restorations set reversed_at=now() where id=p_id and user_id=uid;
 if j.existing_debit_snapshot is null then
   delete from public.transactions where user_id=uid and historical_transfer_restoration_id=p_id;
   get diagnostics n=row_count;
 else
   update public.transactions set date=prior.date,description=prior.description,category=prior.category,
     "budgetCategory"=prior."budgetCategory",budget_category=prior.budget_category,subcategory=prior.subcategory,
     "transactionNature"=prior."transactionNature",transaction_nature=prior.transaction_nature,
     "expenseType"=prior."expenseType",expense_type=prior.expense_type,category_id=prior.category_id,
     "transferGroupId"=prior."transferGroupId","transferRole"=prior."transferRole",transfer_group_id=prior.transfer_group_id,
     transfer_role=prior.transfer_role,note=prior.note,historical_transfer_restoration_id=null
     where user_id=uid and id=j.debit_principal_id and historical_transfer_restoration_id=p_id;
   get diagnostics n=row_count;
 end if;
 delete from public.investment_transactions where user_id=uid and historical_transfer_restoration_id=p_id;
 get diagnostics m=row_count;
 if n+m<>(case when j.existing_debit_snapshot is null then 4 else 3 end) then raise exception 'Incomplete historical transfer; reversal rolled back.'; end if;
 return jsonb_build_object('ok',true,'already_reversed',false,'cash_delta',0);
end;
$$;
-- Narrow repair: one existing, unlinked bank expense independently matched to a broker deposit.
-- The bank debit ID is preserved, its original fields are archived, and there is no new bank charge.
create function public.repair_historical_investment_debit(
 p_id uuid,p_debit_account uuid,p_credit_account uuid,p_debit_anchor uuid,p_credit_anchor uuid,
 p_debit_balance numeric,p_credit_balance numeric,p_debit_date date,p_credit_date date,
 p_debit_source_hash text,p_credit_source_hash text,p_currency text,p_amount numeric,
 p_investment_portfolio uuid,p_existing_debit_id uuid,p_existing_updated_at timestamptz
) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); d public.accounts%rowtype; c public.accounts%rowtype;
 ad public.reconciliation_adjustments%rowtype; ac public.reconciliation_adjustments%rowtype;
 existing public.transactions%rowtype; j public.historical_transfer_restorations%rowtype;
 today date:=(timezone('Asia/Riyadh',now()))::date; n integer;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
    then raise exception 'Approved Admin required.'; end if;
 if p_id is null or p_existing_debit_id is null or p_existing_updated_at is null or p_debit_account is null or p_credit_account is null
   or p_debit_account=p_credit_account or p_debit_anchor is null or p_credit_anchor is null
   or p_debit_balance is null or p_credit_balance is null or p_investment_portfolio is null
   or p_debit_source_hash is null or p_credit_source_hash is null or p_debit_source_hash=p_credit_source_hash
   or p_debit_source_hash !~ '^[0-9a-f]{64}$' or p_credit_source_hash !~ '^[0-9a-f]{64}$'
   or p_currency is null or p_currency not in ('SAR','USD') or p_amount is null
   or not(p_amount>0 and p_amount<=100000000 and p_amount=round(p_amount,2))
   or p_debit_date is null or p_credit_date is null or abs(p_debit_date-p_credit_date)>7
   then raise exception 'Invalid verified one-sided transfer evidence.'; end if;
 perform 1 from public.accounts where user_id=uid and id in(p_debit_account,p_credit_account) order by id for update;
 get diagnostics n=row_count; if n<>2 then raise exception 'Both owner accounts must be accessible.'; end if;
 select * into d from public.accounts where id=p_debit_account and user_id=uid;
 select * into c from public.accounts where id=p_credit_account and user_id=uid;
 if d.type not in ('Checking','Savings') or c.type<>'Investment'
   or lower(trim(coalesce(d.owner,''))) not in ('','null','undefined')
   or lower(trim(coalesce(c.owner,''))) not in ('','null','undefined')
   or coalesce(d.currency,'SAR')<>p_currency or coalesce(c.currency,'SAR')<>p_currency
   then raise exception 'Only personal, same-currency bank-to-investment repairs are supported.'; end if;
 if not exists(select 1 from public.investment_portfolios where id=p_investment_portfolio and user_id=uid
      and account_id=c.id and lower(trim(coalesce(owner,''))) in ('','null','undefined'))
   then raise exception 'Verified investment portfolio required.'; end if;
 select * into j from public.historical_transfer_restorations where id=p_id and user_id=uid;
 if found then
   if j.reversed_at is not null or j.existing_debit_snapshot is null or j.debit_principal_id<>p_existing_debit_id
     or (j.existing_debit_snapshot->>'updated_at')::timestamptz is distinct from p_existing_updated_at
     or j.debit_account_id<>d.id or j.credit_account_id<>c.id or j.debit_anchor_id<>p_debit_anchor or j.credit_anchor_id<>p_credit_anchor
     or j.debit_date<>p_debit_date or j.credit_date<>p_credit_date or j.debit_source_hash<>p_debit_source_hash
     or j.credit_source_hash<>p_credit_source_hash or j.currency<>p_currency or j.amount<>p_amount or j.investment_portfolio_id<>p_investment_portfolio
     then raise exception 'Conflicting one-sided transfer retry.'; end if;
   select (select count(*) from public.transactions where historical_transfer_restoration_id=j.id and user_id=uid)
    +(select count(*) from public.investment_transactions where historical_transfer_restoration_id=j.id and user_id=uid) into n;
   if n<>3 then raise exception 'One-sided transfer retry is incomplete.'; end if;
   return jsonb_build_object('ok',true,'already_applied',true,'cash_delta',0);
 end if;
 select * into ad from public.reconciliation_adjustments where id=p_debit_anchor and user_id=uid and entity_type='account' and entity_id=d.id and mechanism='reconcile_balance' and status in ('applied','noop') and reversed_by_adjustment_id is null;
 if not found or ad.effective_date<>today or ad.actual_value is distinct from d.balance or d.balance is distinct from p_debit_balance
   then raise exception 'Debit cash anchor is not current and matched.'; end if;
 select * into ac from public.reconciliation_adjustments where id=p_credit_anchor and user_id=uid and entity_type='account' and entity_id=c.id and mechanism='reconcile_balance' and status in ('applied','noop') and reversed_by_adjustment_id is null;
 if not found or ac.effective_date<>today or ac.actual_value is distinct from c.balance or c.balance is distinct from p_credit_balance
   then raise exception 'Credit cash anchor is not current and matched.'; end if;
 select * into existing from public.transactions where id=p_existing_debit_id and user_id=uid and "accountId"=d.id for update;
 if not found or existing.updated_at is distinct from p_existing_updated_at or existing.amount is distinct from -p_amount or existing.type is distinct from 'expense'
   or existing.status is distinct from 'Approved' or existing.category is distinct from 'Savings & Investments' or existing.date is null or abs(existing.date-p_debit_date)>7
   or existing."transferGroupId" is not null or existing.transfer_group_id is not null or existing."transferRole" is not null
   or existing.transfer_role is not null or existing."recurringId" is not null or existing.recurring_id is not null
   or existing."statementId" is not null or existing.reconciliation_adjustment_id is not null
   or existing.historical_transfer_restoration_id is not null or existing.note is not null
   or existing.category_id is not null then raise exception 'The verified original debit changed or is outside the supported unlinked-expense scope.'; end if;
 if p_debit_date>today or p_credit_date>today or existing.date>today or exists(select 1 from public.period_locks where user_id=uid
   and year_month in(to_char(today,'YYYY-MM'),to_char(p_debit_date,'YYYY-MM'),to_char(p_credit_date,'YYYY-MM'),to_char(existing.date,'YYYY-MM')))
   then raise exception 'Invalid or locked historical period.'; end if;
 if exists(select 1 from public.budget_shared_transactions where source_transaction_id=existing.id and contributor_user_id=uid)
   or exists(select 1 from public.budget_shares where shared_with_user_id=uid and (category is null or lower(category) in ('all',lower(coalesce(existing."budgetCategory",existing.budget_category,'')))))
   then raise exception 'Shared budget history requires separate review.'; end if;
 if exists(select 1 from public.historical_transfer_restorations h where h.user_id=uid and
    ((h.debit_account_id=d.id and h.debit_source_hash=p_debit_source_hash) or (h.credit_account_id=d.id and h.credit_source_hash=p_debit_source_hash)
    or (h.credit_account_id=c.id and h.credit_source_hash=p_credit_source_hash) or (h.debit_account_id=c.id and h.debit_source_hash=p_credit_source_hash)))
   then raise exception 'Statement reference already restored.'; end if;
 if exists(select 1 from public.transactions t where t.user_id=uid and t."accountId"=d.id and t.id<>existing.id
    and t.date between p_debit_date-7 and p_debit_date+7 and abs(t.amount+p_amount)<=0.01
    and coalesce(t.category,'') not in ('Reconciliation Adjustment','Opening Balance'))
    then raise exception 'Another possible existing bank debit.'; end if;
 if exists(select 1 from public.investment_transactions t where t.user_id=uid and t.account_id=c.id and t.type='deposit'
    and (case when t.date ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}' then left(t.date,10)::date else null end) between p_credit_date-7 and p_credit_date+7
    and coalesce(t.note,'') not like 'reconciliation:%' and (t.currency is distinct from p_currency or abs(t.total-p_amount)<=0.01))
    then raise exception 'Possible existing investment credit.'; end if;
 insert into public.historical_transfer_restorations(id,user_id,debit_account_id,credit_account_id,debit_anchor_id,credit_anchor_id,
    debit_date,credit_date,anchor_date,debit_source_hash,credit_source_hash,currency,amount,investment_portfolio_id,
    debit_is_investment,credit_is_investment,debit_principal_id,credit_principal_id,debit_basis_id,credit_basis_id,existing_debit_snapshot)
 values(p_id,uid,d.id,c.id,ad.id,ac.id,p_debit_date,p_credit_date,today,p_debit_source_hash,p_credit_source_hash,p_currency,p_amount,
    p_investment_portfolio,false,true,existing.id,gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),to_jsonb(existing)) returning * into j;
 update public.transactions set date=p_debit_date,category='Transfer',description='Historical statement transfer principal',
   "budgetCategory"=null,budget_category=null,subcategory=null,"transactionNature"=null,transaction_nature=null,
   "expenseType"=null,expense_type=null,category_id=null,"transferGroupId"=p_id,"transferRole"='principal_out',
   note='historical_statement: corroborated existing debit; no new charge',historical_transfer_restoration_id=p_id
   where id=existing.id and user_id=uid;
 get diagnostics n=row_count;if n<>1 then raise exception 'Original debit update failed.';end if;
 insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,linked_cash_account_id,note,idempotency_key,historical_transfer_restoration_id)
 values(j.credit_principal_id,uid,c.id,p_investment_portfolio,p_credit_date::text,'deposit','CASH',0,0,p_amount,p_currency,d.id,'historical_statement: corroborated transfer','hist-transfer:'||j.credit_principal_id,p_id),
 (j.credit_basis_id,uid,c.id,p_investment_portfolio,today::text,'withdrawal','CASH',0,0,p_amount,p_currency,null,'reconciliation:historical_transfer_basis: NOT a cash movement','hist-transfer-basis:'||j.credit_basis_id,p_id);
 return jsonb_build_object('ok',true,'already_applied',false,'cash_delta',0);
end;
$$;
revoke execute on function public.repair_historical_investment_debit(uuid,uuid,uuid,uuid,uuid,numeric,numeric,date,date,text,text,text,numeric,uuid,uuid,timestamptz) from public,anon;
grant execute on function public.repair_historical_investment_debit(uuid,uuid,uuid,uuid,uuid,numeric,numeric,date,date,text,text,text,numeric,uuid,uuid,timestamptz) to authenticated;
commit;
