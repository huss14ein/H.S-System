-- A compound capital reconciliation must be atomic: restore an existing debit,
-- a missing paired transfer, and reclassify a false transfer in one transaction.
-- No inferred amounts, currency conversion, or change to current account cash.
begin;
create table public.historical_capital_correction_bundles(
 id uuid primary key,user_id uuid not null references auth.users(id),
 investment_account_id uuid not null references public.accounts(id),portfolio_id uuid not null references public.investment_portfolios(id),
 currency text not null check(currency in('SAR','USD')),before_capital numeric not null,after_capital numeric not null,
 existing_debit_id uuid not null references public.historical_transfer_restorations(id),
 missing_transfer_id uuid not null references public.historical_transfer_restorations(id),
 false_transfer_id uuid not null references public.historical_false_transfer_reclassifications(id),
 created_at timestamptz not null default now(),reversed_at timestamptz,
 check(after_capital>before_capital),check(existing_debit_id<>missing_transfer_id)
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
 before_v numeric;after_v numeric;n integer;accounts_n integer;saved_balances jsonb;actual_balances jsonb; r jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected)
   then raise exception 'Approved Admin required.';end if;
 if p_bundle_id is null or p_expected_before is null or p_expected_after is null or p_expected_after<=p_expected_before or abs(p_expected_before)>1000000000 or abs(p_expected_after)>1000000000
  or jsonb_typeof(p_existing_debit) is distinct from 'object' or jsonb_typeof(p_missing_transfer) is distinct from 'object' or jsonb_typeof(p_false_transfer) is distinct from 'object'
  then raise exception 'Three verified correction plans and both expected capital figures required.';end if;
 select * into e from jsonb_to_record(p_existing_debit) as x(p_id uuid,p_debit_account uuid,p_credit_account uuid,p_debit_anchor uuid,p_credit_anchor uuid,p_debit_balance numeric,p_credit_balance numeric,p_debit_date date,p_credit_date date,p_debit_source_hash text,p_credit_source_hash text,p_currency text,p_amount numeric,p_investment_portfolio uuid,p_existing_debit_id uuid,p_existing_updated_at timestamptz);
 select * into m from jsonb_to_record(p_missing_transfer) as x(p_id uuid,p_debit_account uuid,p_credit_account uuid,p_debit_anchor uuid,p_credit_anchor uuid,p_debit_balance numeric,p_credit_balance numeric,p_debit_date date,p_credit_date date,p_debit_source_hash text,p_credit_source_hash text,p_currency text,p_amount numeric,p_investment_portfolio uuid);
 select * into f from jsonb_to_record(p_false_transfer) as x(p_id uuid,p_investment_id uuid,p_bank_id uuid,p_portfolio_id uuid,p_investment_anchor uuid,p_bank_anchor uuid,p_investment_balance numeric,p_bank_balance numeric,p_investment_row uuid,p_bank_row uuid,p_investment_updated_at timestamptz,p_bank_updated_at timestamptz,p_original_date date,p_amount numeric,p_currency text,p_broker_hash text,p_bank_hash text,p_reason text);
 if e.p_id is null or m.p_id is null or f.p_id is null or e.p_id=m.p_id or e.p_id=f.p_id or m.p_id=f.p_id
   or e.p_credit_account is null or e.p_debit_account is null or m.p_debit_account is null or f.p_bank_id is null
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
    or prior.existing_debit_id<>e.p_id or prior.missing_transfer_id<>m.p_id or prior.false_transfer_id<>f.p_id or before_v<>p_expected_after
    then raise exception 'Conflicting capital bundle retry.';end if;
 else
   if before_v<>p_expected_before then raise exception 'Economic capital changed; refresh and review complete evidence.';end if;
   if exists(select 1 from public.historical_transfer_restorations where user_id=uid and id in(e.p_id,m.p_id))
      or exists(select 1 from public.historical_false_transfer_reclassifications where user_id=uid and id=f.p_id)
      then raise exception 'Partial or previously used correction bundle; review required.';end if;
 end if;
 r:=public.repair_historical_investment_debit(e.p_id,e.p_debit_account,e.p_credit_account,e.p_debit_anchor,e.p_credit_anchor,e.p_debit_balance,e.p_credit_balance,e.p_debit_date,e.p_credit_date,e.p_debit_source_hash,e.p_credit_source_hash,e.p_currency,e.p_amount,e.p_investment_portfolio,e.p_existing_debit_id,e.p_existing_updated_at);
 if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'Existing debit correction failed.';end if;
 r:=public.restore_historical_transfer(m.p_id,m.p_debit_account,m.p_credit_account,m.p_debit_anchor,m.p_credit_anchor,m.p_debit_balance,m.p_credit_balance,m.p_debit_date,m.p_credit_date,m.p_debit_source_hash,m.p_credit_source_hash,m.p_currency,m.p_amount,m.p_investment_portfolio);
 if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'Missing transfer correction failed.';end if;
 r:=public.reclassify_false_historical_transfer(f.p_id,f.p_investment_id,f.p_bank_id,f.p_portfolio_id,f.p_investment_anchor,f.p_bank_anchor,f.p_investment_balance,f.p_bank_balance,f.p_investment_row,f.p_bank_row,f.p_investment_updated_at,f.p_bank_updated_at,f.p_original_date,f.p_amount,f.p_currency,f.p_broker_hash,f.p_bank_hash,f.p_reason);
 if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'False transfer reclassification failed.';end if;
 after_v:=public.verified_bundle_capital(e.p_credit_account,e.p_currency);
 select jsonb_object_agg(id::text,balance) into actual_balances from public.accounts where user_id=uid and id in(e.p_credit_account,e.p_debit_account,m.p_debit_account,f.p_bank_id);
 if after_v<>p_expected_after or actual_balances is distinct from saved_balances then raise exception 'Full capital or balance integrity check failed; all corrections rolled back.';end if;
 if prior.id is null then
  insert into public.historical_capital_correction_bundles(id,user_id,investment_account_id,portfolio_id,currency,before_capital,after_capital,existing_debit_id,missing_transfer_id,false_transfer_id)
   values(p_bundle_id,uid,e.p_credit_account,e.p_investment_portfolio,e.p_currency,p_expected_before,p_expected_after,e.p_id,m.p_id,f.p_id);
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
 select * into m from public.historical_transfer_restorations where user_id=uid and id=b.missing_transfer_id and reversed_at is null;
 if not found then raise exception 'Missing transfer audit is not active.';end if;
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
 r:=public.reverse_historical_transfer(m.id);if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'Missing transfer reversal failed.';end if;
 r:=public.reverse_historical_transfer(e.id);if r->>'ok' is distinct from 'true' or (r->>'cash_delta')::numeric is distinct from 0 then raise exception 'Existing debit reversal failed.';end if;
 select jsonb_object_agg(id::text,balance) into actual_balances from public.accounts where user_id=uid and id in(b.investment_account_id,e.debit_account_id,m.debit_account_id,f.bank_account_id);
 if public.verified_bundle_capital(b.investment_account_id,b.currency)<>b.before_capital or actual_balances is distinct from saved_balances then raise exception 'Reversal integrity failed; all reversals rolled back.';end if;
 return jsonb_build_object('ok',true,'already_reversed',false,'cash_delta',0,'after_capital',b.before_capital);
end;$$;
revoke execute on function public.reverse_historical_capital_bundle(uuid) from public,anon;
grant execute on function public.reverse_historical_capital_bundle(uuid) to authenticated;
commit;
