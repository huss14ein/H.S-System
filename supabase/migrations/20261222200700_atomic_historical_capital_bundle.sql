-- A compound capital reconciliation must be atomic: restore an existing debit,
-- a missing paired transfer, and reclassify a false transfer in one transaction.
-- No inferred amounts, currency conversion, or change to current account cash.
begin;
-- Verified contribution from outside the accounts tracked by the owner.
-- No fictional debit account, no guessed income, no change to reconciled cash.
create table public.historical_external_contributions(
 id uuid primary key,user_id uuid not null references auth.users(id),
 account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 anchor_id uuid not null references public.reconciliation_adjustments(id),anchor_date date not null,
 source_date date not null,credit_date date not null,currency text not null check(currency in('SAR','USD')),
 amount numeric not null check(amount>0 and amount<=100000000 and amount=round(amount,2)),
 source_hash text not null check(source_hash ~ '^[0-9a-f]{64}$'),credit_hash text not null check(credit_hash ~ '^[0-9a-f]{64}$'),
 source_kind text not null check(source_kind in('external_personal_funds','external_gift','external_owner_confirmed')),
 principal_id uuid not null unique,basis_id uuid not null unique,created_at timestamptz not null default now(),reversed_at timestamptz,
 unique(user_id,account_id,source_hash),unique(user_id,account_id,credit_hash),
 check(source_hash<>credit_hash and source_date<=anchor_date and credit_date<=anchor_date and abs(source_date-credit_date)<=7)
);
alter table public.historical_external_contributions enable row level security;
revoke all on public.historical_external_contributions from public,anon,authenticated;
grant select on public.historical_external_contributions to authenticated;
create policy owner_external_read on public.historical_external_contributions for select to authenticated using(user_id=(select auth.uid()));
alter table public.investment_transactions add column historical_external_contribution_id uuid references public.historical_external_contributions(id) on delete restrict;
create index historical_external_contribution_legs_idx on public.investment_transactions(historical_external_contribution_id) where historical_external_contribution_id is not null;

create function public.guard_external_contribution_legs() returns trigger language plpgsql security invoker set search_path='' as $$
declare j public.historical_external_contributions%rowtype; principal boolean;
begin
 if tg_op='UPDATE' and old.historical_external_contribution_id is not null then raise exception 'Reverse the complete external contribution instead of editing its leg.';end if;
 if tg_op='DELETE' then
  if old.historical_external_contribution_id is null then return old;end if;
  select * into j from public.historical_external_contributions where id=old.historical_external_contribution_id;
  if not found or j.reversed_at is null then raise exception 'Reverse the complete external contribution instead of deleting its leg.';end if;
  return old;
 end if;
 if new.historical_external_contribution_id is null then return new;end if;
 if tg_op<>'INSERT' then raise exception 'Cannot attach an external contribution to an existing row.';end if;
 select * into j from public.historical_external_contributions where id=new.historical_external_contribution_id;
 if not found or j.reversed_at is not null or new.user_id is distinct from j.user_id or new.id not in(j.principal_id,j.basis_id) then raise exception 'Invalid external contribution leg.';end if;
 principal:=new.id=j.principal_id;
 if new.account_id is distinct from j.account_id or new.portfolio_id is distinct from j.portfolio_id or new.currency is distinct from j.currency or new.symbol is distinct from 'CASH' or new.total is distinct from j.amount or new.quantity is distinct from 0 or new.price is distinct from 0 or new.linked_cash_account_id is not null
 or new.date::date is distinct from (case when principal then j.credit_date else j.anchor_date end)
 or new.type is distinct from (case when principal then 'deposit' else 'withdrawal' end)
 or new.note is distinct from (case when principal then 'historical_statement: corroborated transfer — external contribution: '||j.source_kind else 'reconciliation:historical_transfer_basis: NOT a cash movement' end)
 then raise exception 'External contribution leg differs from audit.';end if;
 return new;
end;$$;
revoke execute on function public.guard_external_contribution_legs() from public,anon;
create trigger external_contribution_legs_guard before insert or update or delete on public.investment_transactions for each row execute function public.guard_external_contribution_legs();

create function public.assert_external_contribution_legs() returns trigger language plpgsql security invoker set search_path='' as $$
declare k uuid;j public.historical_external_contributions%rowtype;n integer;
begin
 if tg_table_name='historical_external_contributions' then k:=new.id;
 elsif tg_op='DELETE' then k:=old.historical_external_contribution_id;else k:=new.historical_external_contribution_id;end if;
 if k is null then return null;end if;
 select * into j from public.historical_external_contributions where id=k;
 if not found then raise exception 'External contribution audit missing.';end if;
 select count(*) into n from public.investment_transactions where historical_external_contribution_id=k and user_id=j.user_id;
 if (j.reversed_at is null and n<>2) or (j.reversed_at is not null and n<>0) then raise exception 'External contribution group incomplete.';end if;
 return null;
end;$$;
revoke execute on function public.assert_external_contribution_legs() from public,anon;
create constraint trigger external_contribution_audit_integrity after insert or update on public.historical_external_contributions deferrable initially deferred for each row execute function public.assert_external_contribution_legs();
create constraint trigger external_contribution_ledger_integrity after insert or delete on public.investment_transactions deferrable initially deferred for each row execute function public.assert_external_contribution_legs();

create function public.guard_external_contribution_anchor() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if old.status in('applied','noop') and (new.status is distinct from old.status or new.reversed_by_adjustment_id is distinct from old.reversed_by_adjustment_id) and exists(select 1 from public.historical_external_contributions where anchor_id=old.id and reversed_at is null) then raise exception 'Reverse the external contribution before reversing its anchor.';end if;
 return new;
end;$$;
revoke execute on function public.guard_external_contribution_anchor() from public,anon;
create trigger external_contribution_anchor_guard before update on public.reconciliation_adjustments for each row execute function public.guard_external_contribution_anchor();

create function public.restore_external_contribution(p_id uuid,p_account uuid,p_portfolio uuid,p_anchor uuid,p_balance numeric,p_source_date date,p_credit_date date,p_source_hash text,p_credit_hash text,p_currency text,p_amount numeric,p_source_kind text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();a public.accounts%rowtype;j public.historical_external_contributions%rowtype;today date:=(timezone('Asia/Riyadh',now()))::date;n integer;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_id is null or p_account is null or p_portfolio is null or p_anchor is null or p_balance is null or p_currency is null or p_currency not in('SAR','USD') or p_amount is null or p_amount<=0 or p_amount>100000000 or p_amount<>round(p_amount,2)
 or p_source_date is null or p_credit_date is null or abs(p_source_date-p_credit_date)>7 or p_source_hash is null or p_credit_hash is null or p_source_hash !~ '^[0-9a-f]{64}$' or p_credit_hash !~ '^[0-9a-f]{64}$' or p_source_hash=p_credit_hash or p_source_kind is null or p_source_kind not in('external_personal_funds','external_gift','external_owner_confirmed')
 then raise exception 'Invalid independently verified external contribution evidence.';end if;
 select * into a from public.accounts where id=p_account and user_id=uid for update;
 if not found or a.type is distinct from 'Investment' or coalesce(a.currency,'SAR')<>p_currency or lower(trim(coalesce(a.owner,''))) not in('','null','undefined') or not exists(select 1 from public.investment_portfolios where id=p_portfolio and user_id=uid and account_id=a.id and lower(trim(coalesce(owner,''))) in('','null','undefined')) then raise exception 'Verified owner investment account and portfolio required.';end if;
 select * into j from public.historical_external_contributions where id=p_id and user_id=uid;
 if found then
  if j.reversed_at is not null or j.account_id<>p_account or j.portfolio_id<>p_portfolio or j.anchor_id<>p_anchor or j.source_date<>p_source_date or j.credit_date<>p_credit_date or j.source_hash<>p_source_hash or j.credit_hash<>p_credit_hash or j.currency<>p_currency or j.amount<>p_amount or j.source_kind<>p_source_kind then raise exception 'Conflicting external contribution retry.';end if;
  select count(*) into n from public.investment_transactions where user_id=uid and historical_external_contribution_id=p_id;
  if n<>2 then raise exception 'External contribution retry incomplete.';end if;
  return jsonb_build_object('ok',true,'already_applied',true,'cash_delta',0);
 end if;
 if a.balance is distinct from p_balance or not exists(select 1 from public.reconciliation_adjustments where id=p_anchor and user_id=uid and entity_type='account' and entity_id=a.id and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and effective_date=today and actual_value=a.balance) then raise exception 'Current matched investment cash anchor required.';end if;
 if p_source_date>today or p_credit_date>today or exists(select 1 from public.period_locks where user_id=uid and year_month in(to_char(today,'YYYY-MM'),to_char(p_source_date,'YYYY-MM'),to_char(p_credit_date,'YYYY-MM'))) then raise exception 'Invalid or locked external contribution period.';end if;
 if exists(select 1 from public.historical_external_contributions where user_id=uid and account_id=a.id and (source_hash in(p_source_hash,p_credit_hash) or credit_hash in(p_source_hash,p_credit_hash))) or exists(select 1 from public.historical_transfer_restorations where user_id=uid and ((debit_account_id=a.id and debit_source_hash in(p_source_hash,p_credit_hash)) or (credit_account_id=a.id and credit_source_hash in(p_source_hash,p_credit_hash)))) then raise exception 'Statement reference already restored.';end if;
 if exists(select 1 from public.investment_transactions where user_id=uid and account_id=a.id and type='deposit' and left(date,10)::date between p_credit_date-7 and p_credit_date+7 and coalesce(note,'') not like 'reconciliation:%' and (currency is distinct from p_currency or abs(total-p_amount)<=0.01)) then raise exception 'Possible existing investment deposit.';end if;
 insert into public.historical_external_contributions(id,user_id,account_id,portfolio_id,anchor_id,anchor_date,source_date,credit_date,currency,amount,source_hash,credit_hash,source_kind,principal_id,basis_id)
 values(p_id,uid,a.id,p_portfolio,p_anchor,today,p_source_date,p_credit_date,p_currency,p_amount,p_source_hash,p_credit_hash,p_source_kind,gen_random_uuid(),gen_random_uuid()) returning * into j;
 insert into public.investment_transactions(id,user_id,account_id,portfolio_id,date,type,symbol,quantity,price,total,currency,linked_cash_account_id,note,idempotency_key,historical_external_contribution_id)
 values(j.principal_id,uid,a.id,p_portfolio,p_credit_date::text,'deposit','CASH',0,0,p_amount,p_currency,null,'historical_statement: corroborated transfer — external contribution: '||p_source_kind,'hist-external:'||j.principal_id,p_id),
 (j.basis_id,uid,a.id,p_portfolio,today::text,'withdrawal','CASH',0,0,p_amount,p_currency,null,'reconciliation:historical_transfer_basis: NOT a cash movement','hist-external-basis:'||j.basis_id,p_id);
 return jsonb_build_object('ok',true,'already_applied',false,'cash_delta',0);
end;$$;
revoke execute on function public.restore_external_contribution(uuid,uuid,uuid,uuid,numeric,date,date,text,text,text,numeric,text) from public,anon,authenticated;
-- This helper is callable only within the verified capital bundle, never as standalone API.

create function public.reverse_external_contribution(p_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();j public.historical_external_contributions%rowtype;n integer;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 select * into j from public.historical_external_contributions where id=p_id and user_id=uid;
 if not found then raise exception 'External contribution not found.';end if;
 perform 1 from public.accounts where id=j.account_id and user_id=uid for update;
 if not found then raise exception 'Investment account unavailable.';end if;
 select * into j from public.historical_external_contributions where id=p_id and user_id=uid for update;
 if j.reversed_at is not null then return jsonb_build_object('ok',true,'already_reversed',true,'cash_delta',0);end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month in(to_char(j.anchor_date,'YYYY-MM'),to_char(j.source_date,'YYYY-MM'),to_char(j.credit_date,'YYYY-MM'))) then raise exception 'External contribution period locked.';end if;
 update public.historical_external_contributions set reversed_at=now() where id=p_id and user_id=uid;
 delete from public.investment_transactions where historical_external_contribution_id=p_id and user_id=uid;
 get diagnostics n=row_count;if n<>2 then raise exception 'Incomplete external contribution; reversal rolled back.';end if;
 return jsonb_build_object('ok',true,'already_reversed',false,'cash_delta',0);
end;$$;
revoke execute on function public.reverse_external_contribution(uuid) from public,anon,authenticated;

create table public.historical_capital_correction_bundles(
 id uuid primary key,user_id uuid not null references auth.users(id),
 investment_account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 currency text not null check(currency in('SAR','USD')),before_capital numeric not null,after_capital numeric not null,
 existing_debit_id uuid not null references public.historical_transfer_restorations(id),
 missing_transfer_id uuid references public.historical_transfer_restorations(id),
 external_contribution_id uuid references public.historical_external_contributions(id),
 false_transfer_id uuid not null references public.historical_false_transfer_reclassifications(id),
 created_at timestamptz not null default now(),reversed_at timestamptz,
 check(after_capital>before_capital),check(existing_debit_id<>missing_transfer_id),
 check((missing_transfer_id is null)<>(external_contribution_id is null))
);
alter table public.historical_capital_correction_bundles enable row level security;
revoke all on public.historical_capital_correction_bundles from public,anon,authenticated;
grant select on public.historical_capital_correction_bundles to authenticated;
create policy owner_capital_bundle_read on public.historical_capital_correction_bundles for select to authenticated using(user_id=(select auth.uid()));

-- Once a composite audit exists, reverse it as a complete bundle only.
create function public.guard_capital_bundle_constituent() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if old.reversed_at is null and new.reversed_at is not null and exists(
  select 1 from public.historical_capital_correction_bundles b where b.user_id=old.user_id and b.reversed_at is null
  and (case when tg_table_name='historical_false_transfer_reclassifications' then b.false_transfer_id=old.id else old.id in(b.existing_debit_id,b.missing_transfer_id) end)
 ) then raise exception 'Reverse the complete capital correction bundle, not its constituent.';end if;
 return new;
end;$$;
revoke execute on function public.guard_capital_bundle_constituent() from public,anon;
create trigger capital_bundle_transfer_guard before update on public.historical_transfer_restorations for each row execute function public.guard_capital_bundle_constituent();
create trigger capital_bundle_false_guard before update on public.historical_false_transfer_reclassifications for each row execute function public.guard_capital_bundle_constituent();

-- Owner-scoped economic capital, refusing ambiguous cross-currency rows.
create function public.verified_bundle_capital(p_account uuid,p_currency text) returns numeric
language plpgsql security invoker set search_path='' as $$
declare uid uuid:=auth.uid(); total numeric;n integer;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
    then raise exception 'Approved Admin required.';end if;
 if p_currency not in ('SAR','USD') or not exists(select 1 from public.accounts where user_id=uid and id=p_account and type='Investment' and coalesce(currency,'SAR')=p_currency)
    then raise exception 'Verified investment account and book currency required.';end if;
 select count(*) filter(where t.currency is distinct from p_currency),coalesce(sum(case when t.type='deposit' then t.total else -t.total end),0)
 into n,total from public.investment_transactions t where t.user_id=uid and t.account_id=p_account and t.type in ('deposit','withdrawal')
  and lower(trim(coalesce(t.note,''))) not like 'reconciliation:%'
  and lower(trim(coalesce(t.note,''))) not like 'reconciliation adjustment:%'
  and coalesce(t.idempotency_key,'') not like '%|reconcile_balance|%' and coalesce(t.idempotency_key,'') not like '%|opening_balance|%';
 if n<>0 then raise exception 'Mixed economic capital currencies require separate review.';end if;
 return total;
end;$$;
revoke execute on function public.verified_bundle_capital(uuid,text) from public,anon;
grant execute on function public.verified_bundle_capital(uuid,text) to authenticated;

create function public.apply_historical_capital_bundle(
 p_bundle_id uuid,p_expected_before numeric,p_expected_after numeric,
 p_existing_debit jsonb,p_missing_transfer jsonb,p_false_transfer jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); e record;m record;f record; prior public.historical_capital_correction_bundles%rowtype;
 external_source boolean;before_v numeric;after_v numeric;n integer;accounts_n integer;saved_balances jsonb;actual_balances jsonb; r jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
   then raise exception 'Approved Admin required.';end if;
 if p_bundle_id is null or p_expected_before is null or p_expected_after is null or p_expected_after<=p_expected_before or abs(p_expected_before)>1000000000 or abs(p_expected_after)>1000000000
  or jsonb_typeof(p_existing_debit) is distinct from 'object' or jsonb_typeof(p_missing_transfer) is distinct from 'object' or jsonb_typeof(p_false_transfer) is distinct from 'object'
  then raise exception 'Three verified correction plans and both expected capital figures required.';end if;
 select * into e from jsonb_to_record(p_existing_debit) as x(p_id uuid,p_debit_account uuid,p_credit_account uuid,p_debit_anchor uuid,p_credit_anchor uuid,p_debit_balance numeric,p_credit_balance numeric,p_debit_date date,p_credit_date date,p_debit_source_hash text,p_credit_source_hash text,p_currency text,p_amount numeric,p_investment_portfolio uuid,p_existing_debit_id uuid,p_existing_updated_at timestamptz);
 select * into m from jsonb_to_record(p_missing_transfer) as x(p_id uuid,p_debit_account uuid,p_credit_account uuid,p_debit_anchor uuid,p_credit_anchor uuid,p_debit_balance numeric,p_credit_balance numeric,p_debit_date date,p_credit_date date,p_debit_source_hash text,p_credit_source_hash text,p_currency text,p_amount numeric,p_investment_portfolio uuid,p_external_source_kind text);
 external_source:=m.p_external_source_kind is not null;
 select * into f from jsonb_to_record(p_false_transfer) as x(p_id uuid,p_investment_id uuid,p_bank_id uuid,p_portfolio_id uuid,p_investment_anchor uuid,p_bank_anchor uuid,p_investment_balance numeric,p_bank_balance numeric,p_investment_row uuid,p_bank_row uuid,p_investment_updated_at timestamptz,p_bank_updated_at timestamptz,p_original_date date,p_amount numeric,p_currency text,p_broker_hash text,p_bank_hash text,p_reason text);
 if e.p_id is null or m.p_id is null or f.p_id is null or e.p_id=m.p_id or e.p_id=f.p_id or m.p_id=f.p_id
   or e.p_credit_account is null or e.p_debit_account is null or (not external_source and m.p_debit_account is null) or (external_source and (m.p_debit_account is not null or m.p_debit_anchor is not null or m.p_debit_balance is not null)) or f.p_bank_id is null
   or e.p_credit_account is distinct from m.p_credit_account or e.p_credit_account is distinct from f.p_investment_id
   or e.p_investment_portfolio is null or e.p_investment_portfolio is distinct from m.p_investment_portfolio or e.p_investment_portfolio is distinct from f.p_portfolio_id
   or e.p_currency is null or e.p_currency is distinct from m.p_currency or e.p_currency is distinct from f.p_currency
   or e.p_credit_anchor is null or e.p_credit_anchor is distinct from m.p_credit_anchor or e.p_credit_anchor is distinct from f.p_investment_anchor
   or e.p_amount is null or m.p_amount is null or f.p_amount is null or e.p_amount<=0 or m.p_amount<=0 or f.p_amount<=0
   or p_expected_after-p_expected_before<>e.p_amount+m.p_amount+f.p_amount
   then raise exception 'Capital bundle scope or complete difference does not match.';end if;
 select count(distinct x) into accounts_n from unnest(array[e.p_credit_account,e.p_debit_account,m.p_debit_account,f.p_bank_id]) x;
 perform 1 from public.accounts where user_id=uid and id in(e.p_credit_account,e.p_debit_account,m.p_debit_account,f.p_bank_id) order by id for update;
 get diagnostics n=row_count;if n<>accounts_n then raise exception 'Owner account bundle mismatch.';end if;
 select jsonb_object_agg(id::text,balance) into saved_balances from public.accounts where user_id=uid and id in(e.p_credit_account,e.p_debit_account,m.p_debit_account,f.p_bank_id);
 before_v:=public.verified_bundle_capital(e.p_credit_account,e.p_currency);
 select * into prior from public.historical_capital_correction_bundles where user_id=uid and id=p_bundle_id for update;
 if found then
   if prior.reversed_at is not null or prior.investment_account_id<>e.p_credit_account or prior.portfolio_id<>e.p_investment_portfolio
    or prior.currency<>e.p_currency or prior.before_capital<>p_expected_before or prior.after_capital<>p_expected_after
    or prior.existing_debit_id<>e.p_id or (case when external_source then prior.external_contribution_id else prior.missing_transfer_id end) is distinct from m.p_id or prior.false_transfer_id<>f.p_id or before_v<>p_expected_after
    then raise exception 'Conflicting capital bundle retry.';end if;
 else
   if before_v<>p_expected_before then raise exception 'Economic capital changed; refresh and review complete evidence.';end if;
   if exists(select 1 from public.historical_transfer_restorations where user_id=uid and id in(e.p_id,m.p_id))
      or exists(select 1 from public.historical_external_contributions where user_id=uid and id=m.p_id)
      or exists(select 1 from public.historical_false_transfer_reclassifications where user_id=uid and id=f.p_id)
      then raise exception 'Partial or previously used correction bundle; review required.';end if;
 end if;
 r:=public.repair_historical_investment_debit(e.p_id,e.p_debit_account,e.p_credit_account,e.p_debit_anchor,e.p_credit_anchor,e.p_debit_balance,e.p_credit_balance,e.p_debit_date,e.p_credit_date,e.p_debit_source_hash,e.p_credit_source_hash,e.p_currency,e.p_amount,e.p_investment_portfolio,e.p_existing_debit_id,e.p_existing_updated_at);
 if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'Existing debit correction failed.';end if;
 if external_source then
 r:=public.restore_external_contribution(m.p_id,m.p_credit_account,m.p_investment_portfolio,m.p_credit_anchor,m.p_credit_balance,m.p_debit_date,m.p_credit_date,m.p_debit_source_hash,m.p_credit_source_hash,m.p_currency,m.p_amount,m.p_external_source_kind);
 else
 r:=public.restore_historical_transfer(m.p_id,m.p_debit_account,m.p_credit_account,m.p_debit_anchor,m.p_credit_anchor,m.p_debit_balance,m.p_credit_balance,m.p_debit_date,m.p_credit_date,m.p_debit_source_hash,m.p_credit_source_hash,m.p_currency,m.p_amount,m.p_investment_portfolio);
 end if;
 if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'Missing transfer correction failed.';end if;
 r:=public.reclassify_false_historical_transfer(f.p_id,f.p_investment_id,f.p_bank_id,f.p_portfolio_id,f.p_investment_anchor,f.p_bank_anchor,f.p_investment_balance,f.p_bank_balance,f.p_investment_row,f.p_bank_row,f.p_investment_updated_at,f.p_bank_updated_at,f.p_original_date,f.p_amount,f.p_currency,f.p_broker_hash,f.p_bank_hash,f.p_reason);
 if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'False transfer reclassification failed.';end if;
 after_v:=public.verified_bundle_capital(e.p_credit_account,e.p_currency);
 select jsonb_object_agg(id::text,balance) into actual_balances from public.accounts where user_id=uid and id in(e.p_credit_account,e.p_debit_account,m.p_debit_account,f.p_bank_id);
 if after_v<>p_expected_after or actual_balances is distinct from saved_balances then raise exception 'Full capital or balance integrity check failed; all corrections rolled back.';end if;
 if prior.id is null then
  insert into public.historical_capital_correction_bundles(id,user_id,investment_account_id,portfolio_id,currency,before_capital,after_capital,existing_debit_id,missing_transfer_id,external_contribution_id,false_transfer_id)
   values(p_bundle_id,uid,e.p_credit_account,e.p_investment_portfolio,e.p_currency,p_expected_before,p_expected_after,e.p_id,case when not external_source then m.p_id end,case when external_source then m.p_id end,f.p_id);
 end if;
 return jsonb_build_object('ok',true,'already_applied',prior.id is not null,'cash_delta',0,'before_capital',p_expected_before,'after_capital',after_v);
end;$$;
revoke execute on function public.apply_historical_capital_bundle(uuid,numeric,numeric,jsonb,jsonb,jsonb) from public,anon;
grant execute on function public.apply_historical_capital_bundle(uuid,numeric,numeric,jsonb,jsonb,jsonb) to authenticated;

create function public.reverse_historical_capital_bundle(p_bundle_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); b public.historical_capital_correction_bundles%rowtype;
 r jsonb; e public.historical_transfer_restorations%rowtype; m public.historical_transfer_restorations%rowtype; f public.historical_false_transfer_reclassifications%rowtype;
 saved_balances jsonb; actual_balances jsonb; n integer; accounts_n integer;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
   then raise exception 'Approved Admin required.';end if;
 select * into b from public.historical_capital_correction_bundles where user_id=uid and id=p_bundle_id;
 if not found then raise exception 'Capital bundle not found.';end if;
 if b.reversed_at is not null then return jsonb_build_object('ok',true,'already_reversed',true,'cash_delta',0);end if;
 select * into e from public.historical_transfer_restorations where user_id=uid and id=b.existing_debit_id and reversed_at is null;
 if not found then raise exception 'Existing debit audit is not active.';end if;
 if b.missing_transfer_id is not null then
 select * into m from public.historical_transfer_restorations where user_id=uid and id=b.missing_transfer_id and reversed_at is null;
 if not found then raise exception 'Missing transfer audit is not active.';end if;
 elsif not exists(select 1 from public.historical_external_contributions where user_id=uid and id=b.external_contribution_id and reversed_at is null) then raise exception 'External contribution audit not active.';end if;
 select * into f from public.historical_false_transfer_reclassifications where user_id=uid and id=b.false_transfer_id and reversed_at is null;
 if not found then raise exception 'False transfer audit is not active.';end if;
 select count(distinct x) into accounts_n from unnest(array[b.investment_account_id,e.debit_account_id,m.debit_account_id,f.bank_account_id]) x;
 perform 1 from public.accounts where user_id=uid and id in(b.investment_account_id,e.debit_account_id,m.debit_account_id,f.bank_account_id) order by id for update;
 get diagnostics n=row_count;if n<>accounts_n then raise exception 'Owner account bundle mismatch.';end if;
 select * into b from public.historical_capital_correction_bundles where user_id=uid and id=p_bundle_id for update;
 if b.reversed_at is not null then return jsonb_build_object('ok',true,'already_reversed',true,'cash_delta',0);end if;
 select jsonb_object_agg(id::text,balance) into saved_balances from public.accounts where user_id=uid and id in(b.investment_account_id,e.debit_account_id,m.debit_account_id,f.bank_account_id);
 if public.verified_bundle_capital(b.investment_account_id,b.currency)<>b.after_capital then raise exception 'Later economic capital changed; review before reversal.';end if;
 -- Allow the constituent guards only inside the audited whole-bundle reversal.
 -- Any later failure reverts this status update and every constituent operation.
 update public.historical_capital_correction_bundles set reversed_at=now() where user_id=uid and id=b.id;
 r:=public.reverse_false_historical_transfer(f.id);if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'False transfer reversal failed.';end if;
 if b.external_contribution_id is not null then r:=public.reverse_external_contribution(b.external_contribution_id);else r:=public.reverse_historical_transfer(m.id);end if;if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'Missing transfer reversal failed.';end if;
 r:=public.reverse_historical_transfer(e.id);if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'Existing debit reversal failed.';end if;
 select jsonb_object_agg(id::text,balance) into actual_balances from public.accounts where user_id=uid and id in(b.investment_account_id,e.debit_account_id,m.debit_account_id,f.bank_account_id);
 if public.verified_bundle_capital(b.investment_account_id,b.currency)<>b.before_capital or actual_balances is distinct from saved_balances then raise exception 'Reversal integrity failed; all reversals rolled back.';end if;
 return jsonb_build_object('ok',true,'already_reversed',false,'cash_delta',0,'after_capital',b.before_capital);
end;$$;
revoke execute on function public.reverse_historical_capital_bundle(uuid) from public,anon;
grant execute on function public.reverse_historical_capital_bundle(uuid) to authenticated;
commit;
