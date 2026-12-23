-- TEST ONLY: append-only reversal for verified posting-date correction.
-- No destructive deletion; restore the archived original date, not user input.
create table public.verified_dividend_date_reversals (
 id uuid primary key default gen_random_uuid(),reversal_batch uuid not null,
 correction_id uuid not null unique references public.verified_dividend_date_corrections(id) on delete restrict,
 user_id uuid not null references auth.users(id),account_id uuid not null references public.accounts(id),
 portfolio_id uuid not null references public.investment_portfolios(id),
 anchor_id uuid not null references public.reconciliation_adjustments(id),expected_balance numeric not null,
 transaction_id uuid not null unique references public.investment_transactions(id) on delete restrict,
 expected_corrected_updated_at timestamptz not null,
 corrected_row jsonb not null,expected_restored_row jsonb not null,
 created_at timestamptz not null default now()
);
alter table public.verified_dividend_date_reversals enable row level security;
revoke all on public.verified_dividend_date_reversals from public,anon,authenticated,service_role;
grant select on public.verified_dividend_date_reversals to authenticated;
create policy owned_verified_dividend_reversal_read on public.verified_dividend_date_reversals for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.verified_dividend_date_corrections j where j.id=correction_id and j.user_id=(select auth.uid())));

create or replace function public.guard_verified_dividend_date_correction() returns trigger
language plpgsql security definer set search_path='' as $$
declare c public.verified_dividend_date_corrections%rowtype; r public.verified_dividend_date_reversals%rowtype;
begin
 if tg_table_name in('verified_dividend_date_corrections','verified_dividend_date_reversals') then raise exception 'Immutable verified dividend date evidence.';end if;
 if tg_op<>'INSERT' then
  select * into c from public.verified_dividend_date_corrections j where j.transaction_id=old.id;
  if found then
   if tg_op='DELETE' then raise exception 'Verified historical dividend date is locked; no destructive deletion.';end if;
   select * into r from public.verified_dividend_date_reversals v where v.correction_id=c.id and v.user_id=c.user_id and v.transaction_id=old.id;
   -- Only the single atomic reversal matching the just-inserted immutable
   -- journal and exact archived source can pass. After reversal OLD no
   -- longer equals corrected_row, so this cannot authorize another edit.
   if not found or to_jsonb(old) is distinct from c.after_row or r.corrected_row is distinct from c.after_row
    or (to_jsonb(new)-'updated_at') is distinct from r.expected_restored_row
    or new.date is distinct from c.old_date::text
    or r.expected_restored_row is distinct from jsonb_set((c.before_row-'updated_at'),'{note}',to_jsonb('historical_statement: verified dividend date; audited reversal restored original date'::text))
   then raise exception 'Verified dividend date is locked; exact audited reversal required.';end if;
  end if;
 end if;
 if tg_op<>'DELETE' and new.type='dividend' and exists(select 1 from public.verified_dividend_date_corrections j where j.user_id=new.user_id and j.account_id=new.account_id and j.transaction_id<>new.id and new.date in(j.posted_date::text,j.old_date::text) and new.symbol=j.after_row->>'symbol' and new.currency=j.after_row->>'currency' and new.total=(j.after_row->>'total')::numeric) then raise exception 'Possible duplicate verified dividend.';end if;
 if tg_op='DELETE' then return old;end if;return new;
end;$$;
revoke execute on function public.guard_verified_dividend_date_correction() from public,anon,authenticated,service_role;
create trigger verified_dividend_date_reversal_immutable before update or delete on public.verified_dividend_date_reversals for each row execute function public.guard_verified_dividend_date_correction();
create function public.assert_verified_dividend_reversal_integrity() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from public.investment_transactions t where t.id=new.transaction_id and t.user_id=new.user_id and t.account_id=new.account_id and t.portfolio_id=new.portfolio_id and (to_jsonb(t)-'updated_at')=new.expected_restored_row) then raise exception 'Reversal journal does not match restored ledger row.';end if;
 return new;
end;$$;
revoke execute on function public.assert_verified_dividend_reversal_integrity() from public,anon,authenticated,service_role;
create constraint trigger verified_dividend_reversal_integrity after insert on public.verified_dividend_date_reversals deferrable initially deferred for each row execute function public.assert_verified_dividend_reversal_integrity();

create function public.reverse_verified_dividend_posting_dates(p_reversal uuid,p_original_batch uuid,p_account uuid,p_portfolio uuid,p_anchor uuid,p_balance numeric,p_expected_versions jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();today date:=(timezone('Asia/Riyadh',now()))::date;
 c public.verified_dividend_date_corrections%rowtype;r public.verified_dividend_date_reversals%rowtype;
 t public.investment_transactions%rowtype;n integer;done integer;versions jsonb;before_totals jsonb;after_totals jsonb;
 before_holdings jsonb;after_holdings jsonb;before_capital numeric;restored jsonb;expected_restored jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_reversal is null or p_original_batch is null or p_account is null or p_portfolio is null or p_anchor is null or p_balance is null or p_balance::text in ('NaN','Infinity','-Infinity') or jsonb_typeof(p_expected_versions) is distinct from 'object' then raise exception 'Exact reversal scope, current anchor and corrected row versions required.';end if;
 perform 1 from public.accounts where id=p_account and user_id=uid and type='Investment' and nullif(trim(coalesce(owner,'')),'') is null and balance=p_balance for update;
 if not found then raise exception 'Owned current cash differs from anchor.';end if;
 perform 1 from public.investment_portfolios where id=p_portfolio and user_id=uid and account_id=p_account and nullif(trim(coalesce(owner,'')),'') is null for update;
 if not found then raise exception 'Owned portfolio required.';end if;
 select count(*) into n from public.verified_dividend_date_corrections where user_id=uid and batch_id=p_original_batch;
 if n<1 or n>100 or exists(select 1 from public.verified_dividend_date_corrections where user_id=uid and batch_id=p_original_batch and (account_id<>p_account or portfolio_id<>p_portfolio)) then raise exception 'Complete original correction batch required.';end if;
 select count(*) into done from public.verified_dividend_date_reversals where user_id=uid and reversal_batch=p_reversal;
 if done not in(0,n) then raise exception 'Conflicting or incomplete reversal retry.';end if;
 if done=n then
  for c in select * from public.verified_dividend_date_corrections where user_id=uid and batch_id=p_original_batch loop
   select * into r from public.verified_dividend_date_reversals where correction_id=c.id and user_id=uid and reversal_batch=p_reversal;
   if not found or r.anchor_id is distinct from p_anchor or r.expected_balance is distinct from p_balance
     or r.expected_corrected_updated_at is distinct from (p_expected_versions->>c.transaction_id::text)::timestamptz
     or not exists(select 1 from public.investment_transactions txr where txr.id=c.transaction_id and txr.user_id=uid and (to_jsonb(txr)-'updated_at')=r.expected_restored_row)
   then raise exception 'Conflicting or stale reversal retry.';end if;
  end loop;
  if (select count(*) from jsonb_object_keys(p_expected_versions))<>n then raise exception 'Conflicting retry row scope.';end if;
  return jsonb_build_object('ok',true,'already_reversed',true,'rows',n,'cash_delta',0);
 end if;
 if not exists(select 1 from public.reconciliation_adjustments where id=p_anchor and user_id=uid and entity_type='account' and entity_id=p_account and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=p_balance) then raise exception 'Same-day independent cash anchor required.';end if;
 if exists(select 1 from public.period_locks where user_id=uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Anchor period locked.';end if;
 for c in select * from public.verified_dividend_date_corrections where user_id=uid and batch_id=p_original_batch order by transaction_id loop
  if exists(select 1 from public.verified_dividend_date_reversals v where v.correction_id=c.id) then raise exception 'Correction already reversed in another batch.';end if;
  if exists(select 1 from public.period_locks where user_id=uid and year_month in(to_char(c.old_date,'YYYY-MM'),to_char(c.posted_date,'YYYY-MM'))) then raise exception 'Historical accounting period locked.';end if;
  select * into t from public.investment_transactions where id=c.transaction_id and user_id=uid and account_id=p_account and portfolio_id=p_portfolio for update;
  if not found or to_jsonb(t) is distinct from c.after_row or t.date is distinct from c.posted_date::text
   or (p_expected_versions->>t.id::text)::timestamptz is distinct from t.updated_at then raise exception 'Corrected row changed; stale reversal requires review.';end if;
  if exists(select 1 from public.investment_transactions d where d.user_id=uid and d.account_id=p_account and d.id<>t.id and d.type='dividend' and upper(trim(d.symbol))=upper(trim(t.symbol)) and d.date between (c.old_date-1)::text and (c.old_date+1)::text and (d.currency is distinct from t.currency or d.total=t.total)) then raise exception 'Original date now conflicts with another dividend.';end if;
 end loop;
 if (select count(*) from jsonb_object_keys(p_expected_versions))<>n then raise exception 'Complete exact corrected row version map required.';end if;
 select jsonb_agg(to_jsonb(x) order by type,currency) into before_totals from (select type,currency,count(*) n,sum(total) total from public.investment_transactions where user_id=uid and account_id=p_account group by type,currency)x;
 select jsonb_agg(to_jsonb(h) order by id) into before_holdings from public.holdings h where user_id=uid and portfolio_id=p_portfolio;
 before_capital:=public.verified_bundle_capital(p_account,'SAR');
 for c in select * from public.verified_dividend_date_corrections where user_id=uid and batch_id=p_original_batch order by transaction_id loop
  expected_restored:=jsonb_set((c.before_row-'updated_at'),'{note}',to_jsonb('historical_statement: verified dividend date; audited reversal restored original date'::text));
  insert into public.verified_dividend_date_reversals(reversal_batch,correction_id,user_id,account_id,portfolio_id,anchor_id,expected_balance,transaction_id,expected_corrected_updated_at,corrected_row,expected_restored_row)
  values(p_reversal,c.id,uid,p_account,p_portfolio,p_anchor,p_balance,c.transaction_id,(p_expected_versions->>c.transaction_id::text)::timestamptz,c.after_row,expected_restored);
  update public.investment_transactions set date=c.old_date::text,note='historical_statement: verified dividend date; audited reversal restored original date' where id=c.transaction_id and user_id=uid returning to_jsonb(investment_transactions) into restored;
  if (restored-'updated_at') is distinct from expected_restored then raise exception 'Unexpected change outside exact archived date and audit marker.';end if;
 end loop;
 select jsonb_agg(to_jsonb(x) order by type,currency) into after_totals from (select type,currency,count(*) n,sum(total) total from public.investment_transactions where user_id=uid and account_id=p_account group by type,currency)x;
 select jsonb_agg(to_jsonb(h) order by id) into after_holdings from public.holdings h where user_id=uid and portfolio_id=p_portfolio;
 if before_totals is distinct from after_totals or before_holdings is distinct from after_holdings or public.verified_bundle_capital(p_account,'SAR') is distinct from before_capital or (select balance from public.accounts where id=p_account and user_id=uid) is distinct from p_balance then raise exception 'Cash, capital, ledger amount or holding changed; rollback reversal.';end if;
 return jsonb_build_object('ok',true,'already_reversed',false,'rows',n,'cash_delta',0);
end;$$;
revoke execute on function public.reverse_verified_dividend_posting_dates(uuid,uuid,uuid,uuid,uuid,numeric,jsonb) from public,anon,service_role;
grant execute on function public.reverse_verified_dividend_posting_dates(uuid,uuid,uuid,uuid,uuid,numeric,jsonb) to authenticated;
