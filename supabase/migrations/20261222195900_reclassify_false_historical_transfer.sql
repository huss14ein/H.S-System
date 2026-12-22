-- Reclassify a false imported historical transfer after both independent books
-- establish that no external movement occurred. Preserve original rows for audit,
-- current account amounts, and economic capital; do not delete transaction history.
begin;
create table public.historical_false_transfer_reclassifications(
 id uuid primary key,user_id uuid not null references auth.users(id),
 investment_account_id uuid not null references public.accounts(id),bank_account_id uuid not null references public.accounts(id),
 investment_anchor_id uuid not null references public.reconciliation_adjustments(id),bank_anchor_id uuid not null references public.reconciliation_adjustments(id),
 portfolio_id uuid not null references public.investment_portfolios(id),
 investment_row_id uuid not null,bank_row_id uuid not null,
 original_date date not null,bank_basis_date date not null,currency text not null check(currency in('SAR','USD')),
 amount numeric not null check(amount>0 and amount=round(amount,2) and amount<=100000000),
 investment_snapshot jsonb not null,bank_snapshot jsonb not null,
 broker_source_hash text not null check(broker_source_hash ~ '^[0-9a-f]{64}$'),
 bank_source_hash text not null check(bank_source_hash ~ '^[0-9a-f]{64}$'),
 reason text not null check(length(trim(reason))>=12),
 created_at timestamptz not null default now(),reversed_at timestamptz,
 check(investment_account_id<>bank_account_id and broker_source_hash<>bank_source_hash),
 check(original_date<=bank_basis_date),
 check(investment_snapshot->>'id'=investment_row_id::text and bank_snapshot->>'id'=bank_row_id::text)
);
create unique index false_transfer_once_investment on public.historical_false_transfer_reclassifications(investment_row_id) where reversed_at is null;
create unique index false_transfer_once_bank on public.historical_false_transfer_reclassifications(bank_row_id) where reversed_at is null;
alter table public.historical_false_transfer_reclassifications enable row level security;
revoke all on public.historical_false_transfer_reclassifications from public,anon,authenticated;
grant select on public.historical_false_transfer_reclassifications to authenticated;
create policy false_transfer_own_read on public.historical_false_transfer_reclassifications for select to authenticated using(user_id=(select auth.uid()));
alter table public.transactions add column historical_false_transfer_reclassification_id uuid references public.historical_false_transfer_reclassifications(id) on delete restrict;
alter table public.investment_transactions add column historical_false_transfer_reclassification_id uuid references public.historical_false_transfer_reclassifications(id) on delete restrict;
create index false_transfer_bank_idx on public.transactions(historical_false_transfer_reclassification_id) where historical_false_transfer_reclassification_id is not null;
create index false_transfer_investment_idx on public.investment_transactions(historical_false_transfer_reclassification_id) where historical_false_transfer_reclassification_id is not null;

-- A reclassified entry is immutable outside audited whole-pair reversal.
create function public.guard_false_historical_transfer_leg() returns trigger language plpgsql security invoker set search_path='' as $$
declare a public.historical_false_transfer_reclassifications%rowtype; base jsonb; is_invest boolean:=tg_table_name='investment_transactions';
begin
 if tg_op='DELETE' then
   if old.historical_false_transfer_reclassification_id is not null then raise exception 'Reverse the audited false transfer, not its row.';end if;return old;
 end if;
 if tg_op='UPDATE' and old.historical_false_transfer_reclassification_id is not null then
   select * into a from public.historical_false_transfer_reclassifications where id=old.historical_false_transfer_reclassification_id;
   if not found or a.reversed_at is null or new.historical_false_transfer_reclassification_id is not null then raise exception 'Reverse the audited false transfer, not its row.';end if;
   base:=case when is_invest then a.investment_snapshot else a.bank_snapshot end;
   if (to_jsonb(new)-'updated_at')<>(base-'updated_at') then raise exception 'Original row restoration differs from audit.';end if;
   return new;
 end if;
 if new.historical_false_transfer_reclassification_id is null then return new;end if;
 if tg_op<>'UPDATE' then raise exception 'Reclassification must retain the original row.';end if;
 select * into a from public.historical_false_transfer_reclassifications where id=new.historical_false_transfer_reclassification_id;
 if not found or a.reversed_at is not null or new.user_id<>a.user_id or new.id<>old.id then raise exception 'Invalid reclassification audit.';end if;
 base:=case when is_invest then a.investment_snapshot else a.bank_snapshot end;
 if to_jsonb(old)<>base then raise exception 'Original row changed before reclassification.';end if;
 if is_invest then
   if new.id<>a.investment_row_id or new.type<>'withdrawal' or new.symbol<>'CASH' or new.total<>a.amount
     or new.account_id<>a.investment_account_id or new.portfolio_id<>a.portfolio_id or new.currency<>a.currency
     or new.date<>a.original_date::text or new.linked_cash_account_id is not null
     or new.note is distinct from 'reconciliation:historical_transfer_basis: verified historical cash correction, not a withdrawal'
     then raise exception 'Investment basis differs from audit.';end if;
 else
   if new.id<>a.bank_row_id or new.type<>'income' or new.status<>'Approved' or new.amount<>a.amount
     or new."accountId"<>a.bank_account_id or new.date<>a.bank_basis_date or new.category<>'Reconciliation Adjustment'
     or new."transferGroupId" is not null or new."transferRole" is not null or new.transfer_group_id is not null or new.transfer_role is not null
     or coalesce(new."budgetCategory",new.budget_category,'')<>''
     or new.note is distinct from 'reconciliation:historical_transfer_basis: no external receipt; balance basis only'
     then raise exception 'Bank basis differs from audit.';end if;
 end if;
 return new;
end;$$;
revoke execute on function public.guard_false_historical_transfer_leg() from public,anon;
create trigger false_transfer_cash_guard before update or delete or insert on public.transactions for each row execute function public.guard_false_historical_transfer_leg();
create trigger false_transfer_invest_guard before update or delete or insert on public.investment_transactions for each row execute function public.guard_false_historical_transfer_leg();
create function public.assert_false_transfer_pair() returns trigger language plpgsql security invoker set search_path='' as $$
declare a public.historical_false_transfer_reclassifications%rowtype; c integer; v integer;
begin
 select * into a from public.historical_false_transfer_reclassifications where id=new.id;
 if not found then raise exception 'Missing false-transfer audit.';end if;
 select count(*) into c from public.transactions where user_id=a.user_id and historical_false_transfer_reclassification_id=a.id;
 select count(*) into v from public.investment_transactions where user_id=a.user_id and historical_false_transfer_reclassification_id=a.id;
 if (a.reversed_at is null and (c<>1 or v<>1)) or (a.reversed_at is not null and (c<>0 or v<>0))
   then raise exception 'False-transfer reclassification pair incomplete.';end if;
 return null;
end;$$;
revoke execute on function public.assert_false_transfer_pair() from public,anon;
create constraint trigger false_transfer_audit_complete after insert or update on public.historical_false_transfer_reclassifications deferrable initially deferred for each row execute function public.assert_false_transfer_pair();

create function public.guard_false_transfer_anchor() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if old.status in('applied','noop') and (new.status is distinct from old.status or new.reversed_by_adjustment_id is distinct from old.reversed_by_adjustment_id)
 and exists(select 1 from public.historical_false_transfer_reclassifications a where (a.investment_anchor_id=old.id or a.bank_anchor_id=old.id) and a.reversed_at is null)
 then raise exception 'Reverse active false-transfer reclassification before reversing its anchor.';end if;return new;
end;$$;
revoke execute on function public.guard_false_transfer_anchor() from public,anon;
create trigger false_transfer_anchor_guard before update on public.reconciliation_adjustments for each row execute function public.guard_false_transfer_anchor();
-- Scope deliberately narrow: one owner-verified non-economic balancing withdrawal
-- with its false bank-side transfer credit. Both statement sources are required.
create function public.reclassify_false_historical_transfer(
 p_id uuid,p_investment_id uuid,p_bank_id uuid,p_portfolio_id uuid,p_investment_anchor uuid,p_bank_anchor uuid,
 p_investment_balance numeric,p_bank_balance numeric,p_investment_row uuid,p_bank_row uuid,
 p_investment_updated_at timestamptz,p_bank_updated_at timestamptz,p_original_date date,p_amount numeric,
 p_currency text,p_broker_hash text,p_bank_hash text,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); inv public.accounts%rowtype; bank public.accounts%rowtype; v public.investment_transactions%rowtype;
 t public.transactions%rowtype;a public.historical_false_transfer_reclassifications%rowtype;
 today date:=(timezone('Asia/Riyadh',now()))::date;n integer; g uuid;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
   then raise exception 'Approved Admin required.';end if;
 if p_id is null or p_investment_id is null or p_bank_id is null or p_investment_id=p_bank_id or p_portfolio_id is null
   or p_investment_anchor is null or p_bank_anchor is null or p_investment_balance is null or p_bank_balance is null
   or p_investment_row is null or p_bank_row is null or p_investment_updated_at is null or p_bank_updated_at is null
   or p_original_date is null or p_original_date>today or p_amount is null or p_amount<=0 or p_amount>100000000 or p_amount<>round(p_amount,2)
   or p_currency is null or p_currency not in('SAR','USD') or p_broker_hash is null or p_bank_hash is null or p_broker_hash=p_bank_hash
   or p_broker_hash !~ '^[0-9a-f]{64}$' or p_bank_hash !~ '^[0-9a-f]{64}$' or p_reason is null or length(trim(p_reason))<12
   then raise exception 'Verified independent evidence and current anchors required.';end if;
 perform 1 from public.accounts where user_id=uid and id in(p_investment_id,p_bank_id) order by id for update;
 get diagnostics n=row_count;if n<>2 then raise exception 'Both owner accounts required.';end if;
 select * into inv from public.accounts where id=p_investment_id and user_id=uid;
 select * into bank from public.accounts where id=p_bank_id and user_id=uid;
 if inv.type<>'Investment' or bank.type not in('Checking','Savings') or lower(trim(coalesce(inv.owner,''))) not in ('','null','undefined')
  or lower(trim(coalesce(bank.owner,''))) not in ('','null','undefined') or coalesce(inv.currency,'SAR')<>p_currency or coalesce(bank.currency,'SAR')<>p_currency
  or not exists(select 1 from public.investment_portfolios where user_id=uid and id=p_portfolio_id and account_id=inv.id and lower(trim(coalesce(owner,''))) in('','null','undefined'))
  then raise exception 'Personal same-currency account/portfolio required.';end if;
 select * into a from public.historical_false_transfer_reclassifications where user_id=uid and id=p_id;
 if found then
   if a.reversed_at is not null or a.investment_account_id<>inv.id or a.bank_account_id<>bank.id or a.portfolio_id<>p_portfolio_id
    or a.investment_anchor_id<>p_investment_anchor or a.bank_anchor_id<>p_bank_anchor or a.investment_row_id<>p_investment_row or a.bank_row_id<>p_bank_row
    or (a.investment_snapshot->>'updated_at')::timestamptz is distinct from p_investment_updated_at
    or (a.bank_snapshot->>'updated_at')::timestamptz is distinct from p_bank_updated_at or a.original_date<>p_original_date or a.amount<>p_amount or a.currency<>p_currency
    or a.broker_source_hash<>p_broker_hash or a.bank_source_hash<>p_bank_hash or a.reason<>trim(p_reason)
    then raise exception 'Conflicting false-transfer retry.';end if;
   if not exists(select 1 from public.transactions where user_id=uid and id=a.bank_row_id and historical_false_transfer_reclassification_id=a.id)
    or not exists(select 1 from public.investment_transactions where user_id=uid and id=a.investment_row_id and historical_false_transfer_reclassification_id=a.id)
    then raise exception 'Incomplete false-transfer retry.';end if;
   return jsonb_build_object('ok',true,'already_applied',true,'cash_delta',0);
 end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=p_investment_anchor and user_id=uid and entity_type='account' and entity_id=inv.id
    and mechanism='reconcile_balance' and status in ('applied','noop') and reversed_by_adjustment_id is null and effective_date=today and actual_value=inv.balance and inv.balance=p_investment_balance)
  or not exists(select 1 from public.reconciliation_adjustments where id=p_bank_anchor and user_id=uid and entity_type='account' and entity_id=bank.id
    and mechanism='reconcile_balance' and status in ('applied','noop') and reversed_by_adjustment_id is null and effective_date=today and actual_value=bank.balance and bank.balance=p_bank_balance)
  then raise exception 'Both verified current anchors must match.';end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month in(to_char(today,'YYYY-MM'),to_char(p_original_date,'YYYY-MM')))
   then raise exception 'Locked historical or anchor period.';end if;
 select * into v from public.investment_transactions where user_id=uid and id=p_investment_row and account_id=inv.id and portfolio_id=p_portfolio_id for update;
 if not found or v.updated_at is distinct from p_investment_updated_at or v.date is distinct from p_original_date::text or v.type is distinct from 'withdrawal'
  or v.symbol is distinct from 'CASH' or v.quantity is distinct from 0 or v.price is distinct from 0 or v.total is distinct from p_amount or v.currency is distinct from p_currency
  or v.note is not null or v.idempotency_key is not null or v.linked_cash_account_id is not null or v.reconciliation_adjustment_id is not null
  or v.historical_dividend_restoration_id is not null or v.historical_transfer_restoration_id is not null or v.historical_false_transfer_reclassification_id is not null
  then raise exception 'Investment withdrawal changed or outside supported scope.';end if;
 select * into t from public.transactions where user_id=uid and id=p_bank_row and "accountId"=bank.id for update;
 if not found or t.updated_at is distinct from p_bank_updated_at or t.date is distinct from p_original_date or t.type is distinct from 'income'
  or t.amount is distinct from p_amount or t.status is distinct from 'Approved' or t.category is distinct from 'Transfer'
  or coalesce(t."transferRole",t.transfer_role,'')<>'principal_in' or coalesce(t."budgetCategory",t.budget_category,'')<>''
  or t.note is not null or t."statementId" is not null or t."recurringId" is not null or t.recurring_id is not null
  or t.reconciliation_adjustment_id is not null or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null
  then raise exception 'Bank counterpart changed or outside supported scope.';end if;
 g:=coalesce(t."transferGroupId",t.transfer_group_id);
 if g is null or (select count(*) from public.transactions r where r.user_id=uid and (r."transferGroupId"=g or r.transfer_group_id=g))<>1
  or exists(select 1 from public.budget_shared_transactions where contributor_user_id=uid and source_transaction_id=t.id)
  then raise exception 'Additional linked or shared bank entries require review.';end if;
 -- No other identical candidate on either side.
 if exists(select 1 from public.investment_transactions r where r.user_id=uid and r.account_id=inv.id and r.id<>v.id and r.type='withdrawal'
  and (case when r.date ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}' then left(r.date,10)::date else null end) between p_original_date-7 and p_original_date+7
  and abs(r.total-p_amount)<=.01 and coalesce(r.note,'') not like 'reconciliation:%')
  or exists(select 1 from public.transactions r where r.user_id=uid and r."accountId"=bank.id and r.id<>t.id and r.date between p_original_date-7 and p_original_date+7 and abs(r.amount-p_amount)<=.01 and r.category not in('Reconciliation Adjustment','Opening Balance'))
  then raise exception 'Another possible transfer candidate requires review.';end if;
 insert into public.historical_false_transfer_reclassifications(id,user_id,investment_account_id,bank_account_id,investment_anchor_id,bank_anchor_id,portfolio_id,
  investment_row_id,bank_row_id,original_date,bank_basis_date,currency,amount,investment_snapshot,bank_snapshot,broker_source_hash,bank_source_hash,reason)
 values(p_id,uid,inv.id,bank.id,p_investment_anchor,p_bank_anchor,p_portfolio_id,v.id,t.id,p_original_date,today,p_currency,p_amount,to_jsonb(v),to_jsonb(t),p_broker_hash,p_bank_hash,trim(p_reason));
 update public.investment_transactions set note='reconciliation:historical_transfer_basis: verified historical cash correction, not a withdrawal',historical_false_transfer_reclassification_id=p_id where id=v.id and user_id=uid;
 update public.transactions set date=today,category='Reconciliation Adjustment',description='Historical transfer reclassification — balance basis, not a receipt',note='reconciliation:historical_transfer_basis: no external receipt; balance basis only',"transferGroupId"=null,"transferRole"=null,transfer_group_id=null,transfer_role=null,historical_false_transfer_reclassification_id=p_id where id=t.id and user_id=uid;
 return jsonb_build_object('ok',true,'already_applied',false,'cash_delta',0);
end;$$;
revoke execute on function public.reclassify_false_historical_transfer(uuid,uuid,uuid,uuid,uuid,uuid,numeric,numeric,uuid,uuid,timestamptz,timestamptz,date,numeric,text,text,text,text) from public,anon;
grant execute on function public.reclassify_false_historical_transfer(uuid,uuid,uuid,uuid,uuid,uuid,numeric,numeric,uuid,uuid,timestamptz,timestamptz,date,numeric,text,text,text,text) to authenticated;

create function public.reverse_false_historical_transfer(p_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();a public.historical_false_transfer_reclassifications%rowtype;v public.investment_transactions%rowtype;t public.transactions%rowtype;n integer;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
    then raise exception 'Approved Admin required.';end if;
 select * into a from public.historical_false_transfer_reclassifications where user_id=uid and id=p_id;
 if not found then raise exception 'Reclassification not found.';end if;
 perform 1 from public.accounts where user_id=uid and id in(a.investment_account_id,a.bank_account_id) order by id for update;
 get diagnostics n=row_count;if n<>2 then raise exception 'Both owner accounts required.';end if;
 select * into a from public.historical_false_transfer_reclassifications where user_id=uid and id=p_id for update;
 if a.reversed_at is not null then return jsonb_build_object('ok',true,'already_reversed',true,'cash_delta',0);end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month in(to_char(a.original_date,'YYYY-MM'),to_char(a.bank_basis_date,'YYYY-MM')))
  then raise exception 'Locked historical or anchor period.';end if;
 v:=jsonb_populate_record(null::public.investment_transactions,a.investment_snapshot);
 t:=jsonb_populate_record(null::public.transactions,a.bank_snapshot);
 update public.historical_false_transfer_reclassifications set reversed_at=now() where id=a.id and user_id=uid;
 update public.investment_transactions set note=v.note,historical_false_transfer_reclassification_id=null where id=v.id and user_id=uid and historical_false_transfer_reclassification_id=a.id;
 get diagnostics n=row_count;if n<>1 then raise exception 'Investment row reversal incomplete.';end if;
 update public.transactions set date=t.date,category=t.category,description=t.description,note=t.note,"transferGroupId"=t."transferGroupId","transferRole"=t."transferRole",transfer_group_id=t.transfer_group_id,transfer_role=t.transfer_role,historical_false_transfer_reclassification_id=null where id=t.id and user_id=uid and historical_false_transfer_reclassification_id=a.id;
 get diagnostics n=row_count;if n<>1 then raise exception 'Bank row reversal incomplete.';end if;
 return jsonb_build_object('ok',true,'already_reversed',false,'cash_delta',0);
end;$$;
revoke execute on function public.reverse_false_historical_transfer(uuid) from public,anon;
grant execute on function public.reverse_false_historical_transfer(uuid) to authenticated;
commit;
