-- TEST ONLY: date-only restoration of already-existing, ordinary, same-currency
-- checking -> credit card principal pairs. No new movements, categories or balance changes.
-- Source bank/card execution/posting dates must agree; cross-day posting is out of scope.
create table public.verified_card_payment_date_batches (
 id uuid primary key, user_id uuid not null references auth.users(id),
 accounts_evidence jsonb not null, groups_evidence jsonb not null,
 created_at timestamptz not null default now()
);
create table public.verified_card_payment_date_groups (
 id uuid primary key default gen_random_uuid(), batch_id uuid not null references public.verified_card_payment_date_batches(id) on delete restrict,
 user_id uuid not null references auth.users(id),
 group_id uuid not null unique, debit_account uuid not null references public.accounts(id),credit_account uuid not null references public.accounts(id),
 debit_id uuid not null unique references public.transactions(id) on delete restrict,credit_id uuid not null unique references public.transactions(id) on delete restrict,
 bank_hash text not null check(bank_hash ~ '^[a-f0-9]{64}$'),card_hash text not null check(card_hash ~ '^[a-f0-9]{64}$'),
 posted_date date not null,amount numeric not null check(amount>0 and amount=round(amount,2)),
 before_debit jsonb not null,before_credit jsonb not null,after_debit jsonb not null,after_credit jsonb not null,
 unique(user_id,debit_account,bank_hash),unique(user_id,credit_account,card_hash),
 check(debit_account<>credit_account and debit_id<>credit_id)
);
create table public.verified_card_payment_date_reversals (
 id uuid primary key, original_batch uuid not null unique references public.verified_card_payment_date_batches(id) on delete restrict,
 user_id uuid not null references auth.users(id),accounts_evidence jsonb not null,expected_versions jsonb not null,
 created_at timestamptz not null default now()
);
alter table public.verified_card_payment_date_batches enable row level security;
alter table public.verified_card_payment_date_groups enable row level security;
alter table public.verified_card_payment_date_reversals enable row level security;
revoke all on public.verified_card_payment_date_batches,public.verified_card_payment_date_groups,public.verified_card_payment_date_reversals from public,anon,authenticated,service_role;
grant select on public.verified_card_payment_date_batches,public.verified_card_payment_date_groups,public.verified_card_payment_date_reversals to authenticated;
create policy verified_card_payment_date_owned_batch on public.verified_card_payment_date_batches for select to authenticated using(user_id=(select auth.uid()) and not exists(select 1 from jsonb_array_elements(accounts_evidence) e where not exists(select 1 from public.accounts a where a.id=(e->>'id')::uuid and a.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null)));
create policy verified_card_payment_date_owned_group on public.verified_card_payment_date_groups for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.accounts a where a.id=debit_account and a.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null) and exists(select 1 from public.accounts a where a.id=credit_account and a.user_id=(select auth.uid()) and nullif(trim(coalesce(a.owner,'')),'') is null));
create policy verified_card_payment_date_owned_reversal on public.verified_card_payment_date_reversals for select to authenticated using(user_id=(select auth.uid()) and exists(select 1 from public.verified_card_payment_date_batches b where b.id=original_batch and b.user_id=(select auth.uid())));

create function public.guard_verified_card_payment_dates() returns trigger language plpgsql security definer set search_path='' as $$
declare g public.verified_card_payment_date_groups%rowtype;rv public.verified_card_payment_date_reversals%rowtype;archived jsonb;corrected jsonb;
begin
 if tg_table_name<>'transactions' then raise exception 'Immutable verified card payment date evidence.';end if;
 if tg_op<>'INSERT' then
  select * into g from public.verified_card_payment_date_groups where debit_id=old.id or credit_id=old.id;
  if found then
   if tg_op='DELETE' then raise exception 'Verified linked payment locked; no destructive deletion.';end if;
   select * into rv from public.verified_card_payment_date_reversals where original_batch=g.batch_id and user_id=g.user_id;
   archived:=case when old.id=g.debit_id then g.before_debit else g.before_credit end;
   corrected:=case when old.id=g.debit_id then g.after_debit else g.after_credit end;
   if not found or to_jsonb(old) is distinct from corrected or (to_jsonb(new)-'updated_at') is distinct from (archived-'updated_at') or (rv.expected_versions->>old.id::text)::timestamptz is distinct from old.updated_at then
    raise exception 'Verified linked payment locked; exact audited reversal required.';
   end if;
  end if;
 end if;
 if tg_op<>'DELETE' and exists(select 1 from public.verified_card_payment_date_groups j where j.user_id=new.user_id and j.group_id=new."transferGroupId" and new.id not in(j.debit_id,j.credit_id)) then raise exception 'Verified linked payment group cannot receive extra legs.';end if;
 if tg_op='DELETE' then return old;end if;return new;
end;$$;
revoke execute on function public.guard_verified_card_payment_dates() from public,anon,authenticated,service_role;
create trigger verified_card_payment_date_batch_immutable before update or delete on public.verified_card_payment_date_batches for each row execute function public.guard_verified_card_payment_dates();
create trigger verified_card_payment_date_group_immutable before update or delete on public.verified_card_payment_date_groups for each row execute function public.guard_verified_card_payment_dates();
create trigger verified_card_payment_date_reversal_immutable before update or delete on public.verified_card_payment_date_reversals for each row execute function public.guard_verified_card_payment_dates();
create trigger verified_card_payment_date_ledger_guard before insert or update or delete on public.transactions for each row execute function public.guard_verified_card_payment_dates();

create function public.assert_verified_card_payment_reversal() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.verified_card_payment_date_groups g where g.batch_id=new.original_batch and (not exists(select 1 from public.transactions t where t.id=g.debit_id and (to_jsonb(t)-'updated_at')=(g.before_debit-'updated_at')) or not exists(select 1 from public.transactions t where t.id=g.credit_id and (to_jsonb(t)-'updated_at')=(g.before_credit-'updated_at')))) then raise exception 'Reversal journal does not match archived dates.';end if;
 return new;
end;$$;
revoke execute on function public.assert_verified_card_payment_reversal() from public,anon,authenticated,service_role;
create constraint trigger verified_card_payment_date_reversal_integrity after insert on public.verified_card_payment_date_reversals deferrable initially deferred for each row execute function public.assert_verified_card_payment_reversal();

-- Internal scope/anchor helper; only callable by the guarded SECURITY DEFINER functions.
create function public.lock_verified_card_payment_accounts(p_uid uuid,p_accounts jsonb,p_groups jsonb,p_require_today boolean) returns uuid[]
language plpgsql security definer set search_path='' as $$
declare a record;owned public.accounts%rowtype; ids uuid[];group_accounts uuid[];today date:=(timezone('Asia/Riyadh',now()))::date;
begin
 if p_uid is null or jsonb_typeof(p_accounts) is distinct from 'array' or jsonb_typeof(p_groups) is distinct from 'array' or jsonb_array_length(p_accounts)<2 or jsonb_array_length(p_accounts)>51 then raise exception 'Exact account scope required.';end if;
 select array_agg(distinct x.id order by x.id) into ids from jsonb_to_recordset(p_accounts) x(id uuid);
 select array_agg(distinct q.id order by q.id) into group_accounts from (select x.debit_account id from jsonb_to_recordset(p_groups) x(debit_account uuid) union select x.credit_account from jsonb_to_recordset(p_groups) x(credit_account uuid)) q;
 if ids is null or array_position(ids,null) is not null or cardinality(ids)<>jsonb_array_length(p_accounts) or ids is distinct from group_accounts then raise exception 'Account evidence scope differs from complete group scope.';end if;
 for a in select * from jsonb_to_recordset(p_accounts) x(id uuid,balance numeric,expected_updated_at timestamptz,anchor_id uuid) order by id loop
  if a.balance is null or a.balance::text in ('NaN','Infinity','-Infinity') or a.expected_updated_at is null or a.anchor_id is null then raise exception 'Exact balance and version evidence required.';end if;
  select * into owned from public.accounts where id=a.id and user_id=p_uid and type in('Checking','Credit') and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null for update;
  if not found or owned.balance is distinct from a.balance or owned.updated_at is distinct from a.expected_updated_at then raise exception 'Owned SAR current account balance/version differs.';end if;
  if p_require_today and not exists(select 1 from public.reconciliation_adjustments where id=a.anchor_id and user_id=p_uid and entity_type='account' and entity_id=a.id and effective_date=today and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=a.balance) then raise exception 'Same-day verified owner balance anchor required for every account.';end if;
 end loop;
 if p_require_today and exists(select 1 from public.period_locks where user_id=p_uid and year_month=to_char(today,'YYYY-MM')) then raise exception 'Anchor period locked.';end if;
 return ids;
end;$$;
revoke execute on function public.lock_verified_card_payment_accounts(uuid,jsonb,jsonb,boolean) from public,anon,authenticated,service_role;

create function public.apply_verified_card_payment_dates(p_batch uuid,p_accounts jsonb,p_groups jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();today date:=(timezone('Asia/Riyadh',now()))::date; ids uuid[];n integer;r record;
 b public.verified_card_payment_date_batches%rowtype;d public.transactions%rowtype;c public.transactions%rowtype;ad jsonb;ac jsonb;before_accounts jsonb;after_accounts jsonb;before_totals jsonb;after_totals jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(uid::text,0));
 if p_batch is null or jsonb_typeof(p_groups) is distinct from 'array' then raise exception 'Exact verified group batch required.';end if;
 n:=jsonb_array_length(p_groups);if n<1 or n>50 then raise exception 'Invalid group count.';end if;
 select * into b from public.verified_card_payment_date_batches where id=p_batch;
 if found then
  if b.user_id<>uid or b.accounts_evidence is distinct from p_accounts or b.groups_evidence is distinct from p_groups or exists(select 1 from public.verified_card_payment_date_reversals where original_batch=p_batch) then raise exception 'Conflicting or reversed retry.';end if;
  ids:=public.lock_verified_card_payment_accounts(uid,p_accounts,p_groups,false);
  if (select count(*) from public.verified_card_payment_date_groups where batch_id=p_batch and user_id=uid)<>n or exists(select 1 from public.verified_card_payment_date_groups j where j.batch_id=p_batch and (not exists(select 1 from public.transactions t where t.id=j.debit_id and to_jsonb(t)=j.after_debit) or not exists(select 1 from public.transactions t where t.id=j.credit_id and to_jsonb(t)=j.after_credit))) then raise exception 'Conflicting or stale retry.';end if;
  return jsonb_build_object('ok',true,'already_applied',true,'groups',n,'cash_delta',0);
 end if;
 ids:=public.lock_verified_card_payment_accounts(uid,p_accounts,p_groups,true);
 if (select count(distinct(value->>'group_id')) from jsonb_array_elements(p_groups))<>n or (select count(distinct(value->>'bank_hash')) from jsonb_array_elements(p_groups))<>n or (select count(distinct(value->>'card_hash')) from jsonb_array_elements(p_groups))<>n or (select count(distinct h) from (select value->>'bank_hash' h from jsonb_array_elements(p_groups) union all select value->>'card_hash' from jsonb_array_elements(p_groups))x)<>2*n or (select count(distinct id) from (select value->>'debit_id' id from jsonb_array_elements(p_groups) union all select value->>'credit_id' from jsonb_array_elements(p_groups))x)<>2*n then raise exception 'Duplicate group, source or principal leg.';end if;
 perform 1 from public.transactions where user_id=uid and "accountId"=any(ids) order by id for update;
 for r in select * from jsonb_to_recordset(p_groups) x(group_id uuid,debit_id uuid,credit_id uuid,debit_account uuid,credit_account uuid,amount numeric,bank_hash text,card_hash text,bank_amount numeric,card_amount numeric,bank_posted_date date,card_transaction_date date,card_posted_date date,debit_old_date date,credit_old_date date,debit_updated_at timestamptz,credit_updated_at timestamptz) loop
  if r.group_id is null or r.debit_id is null or r.credit_id is null or r.debit_account is null or r.credit_account is null or r.debit_account=r.credit_account or r.amount is null or r.amount::text in ('NaN','Infinity','-Infinity') or r.amount<=0 or r.amount>100000000 or r.amount<>round(r.amount,2) or r.bank_amount is distinct from -r.amount or r.card_amount is distinct from r.amount or r.bank_hash is null or r.bank_hash !~ '^[a-f0-9]{64}$' or r.card_hash is null or r.card_hash !~ '^[a-f0-9]{64}$' or r.bank_hash=r.card_hash or r.bank_posted_date is null or r.card_transaction_date is distinct from r.bank_posted_date or r.card_posted_date is distinct from r.bank_posted_date or r.debit_old_date is null or r.credit_old_date is null or r.debit_old_date=r.bank_posted_date and r.credit_old_date=r.bank_posted_date or r.bank_posted_date>today or r.debit_old_date>today or r.credit_old_date>today or abs(r.debit_old_date-r.bank_posted_date)>31 or abs(r.credit_old_date-r.bank_posted_date)>31 or r.debit_updated_at is null or r.credit_updated_at is null then raise exception 'Exact same-currency paired date-only source evidence required.';end if;
  if exists(select 1 from public.period_locks where user_id=uid and year_month in(to_char(r.debit_old_date,'YYYY-MM'),to_char(r.credit_old_date,'YYYY-MM'),to_char(r.bank_posted_date,'YYYY-MM'))) then raise exception 'Historical accounting period locked.';end if;
  if not exists(select 1 from public.accounts where id=r.debit_account and user_id=uid and type='Checking') or not exists(select 1 from public.accounts where id=r.credit_account and user_id=uid and type='Credit') then raise exception 'Only owned checking-to-card principal pairs allowed.';end if;
  if (select count(*) from public.transactions where user_id=uid and "transferGroupId"=r.group_id)<>2 then raise exception 'Whole ordinary two-leg group required; extra fees or legs are out of scope.';end if;
  select * into d from public.transactions where id=r.debit_id and user_id=uid for update;
  if not found or d."accountId" is distinct from r.debit_account or d."transferGroupId" is distinct from r.group_id or d."transferRole" is distinct from 'principal_out' or d.type is distinct from 'expense' or d.amount is distinct from -r.amount or d.status is distinct from 'Approved' or lower(trim(coalesce(d.category,''))) not in('transfer','transfers') or d.date::date is distinct from r.debit_old_date or d.updated_at is distinct from r.debit_updated_at or (to_jsonb(d)->>'historical_transfer_restoration_id') is not null or (to_jsonb(d)->>'historical_false_transfer_reclassification_id') is not null or (to_jsonb(d)->>'reconciliation_adjustment_id') is not null or coalesce(d.note,'') like 'reconciliation:%' then raise exception 'Debit principal identity, version or linkage differs.';end if;
  select * into c from public.transactions where id=r.credit_id and user_id=uid for update;
  if not found or c."accountId" is distinct from r.credit_account or c."transferGroupId" is distinct from r.group_id or c."transferRole" is distinct from 'principal_in' or c.type is distinct from 'income' or c.amount is distinct from r.amount or c.status is distinct from 'Approved' or lower(trim(coalesce(c.category,''))) not in('transfer','transfers') or c.date::date is distinct from r.credit_old_date or c.updated_at is distinct from r.credit_updated_at or (to_jsonb(c)->>'historical_transfer_restoration_id') is not null or (to_jsonb(c)->>'historical_false_transfer_reclassification_id') is not null or (to_jsonb(c)->>'reconciliation_adjustment_id') is not null or coalesce(c.note,'') like 'reconciliation:%' then raise exception 'Credit principal identity, version or linkage differs.';end if;
  if exists(select 1 from public.verified_card_payment_date_groups j where j.group_id=r.group_id or j.debit_id in(r.debit_id,r.credit_id) or j.credit_id in(r.debit_id,r.credit_id) or(j.user_id=uid and (j.bank_hash in(r.bank_hash,r.card_hash) or j.card_hash in(r.bank_hash,r.card_hash)))) then raise exception 'Group, principal or source already corrected.';end if;
  if exists(select 1 from public.historical_transfer_restorations j where j.user_id=uid and (j.debit_source_hash in(r.bank_hash,r.card_hash) or j.credit_source_hash in(r.bank_hash,r.card_hash))) then raise exception 'Source already covered by historical transfer audit.';end if;
 end loop;
 select jsonb_agg(to_jsonb(a) order by a.id) into before_accounts from public.accounts a where a.id=any(ids) and a.user_id=uid;
 select jsonb_agg(to_jsonb(x) order by account,type,status) into before_totals from (select "accountId" account,type,status,count(*) n,sum(amount) amount from public.transactions where user_id=uid and "accountId"=any(ids) group by 1,2,3)x;
 insert into public.verified_card_payment_date_batches(id,user_id,accounts_evidence,groups_evidence) values(p_batch,uid,p_accounts,p_groups);
 for r in select * from jsonb_to_recordset(p_groups) x(group_id uuid,debit_id uuid,credit_id uuid,debit_account uuid,credit_account uuid,amount numeric,bank_hash text,card_hash text,bank_posted_date date) order by group_id loop
  select * into d from public.transactions where id=r.debit_id and user_id=uid;
  select * into c from public.transactions where id=r.credit_id and user_id=uid;
  update public.transactions set date=r.bank_posted_date where id=r.debit_id and user_id=uid returning to_jsonb(transactions) into ad;
  update public.transactions set date=r.bank_posted_date where id=r.credit_id and user_id=uid returning to_jsonb(transactions) into ac;
  if (to_jsonb(d)-'date'-'updated_at') is distinct from (ad-'date'-'updated_at') or (to_jsonb(c)-'date'-'updated_at') is distinct from (ac-'date'-'updated_at') then raise exception 'Unexpected non-date mutation; rollback.';end if;
  insert into public.verified_card_payment_date_groups(batch_id,user_id,group_id,debit_account,credit_account,debit_id,credit_id,bank_hash,card_hash,posted_date,amount,before_debit,before_credit,after_debit,after_credit) values(p_batch,uid,r.group_id,r.debit_account,r.credit_account,r.debit_id,r.credit_id,r.bank_hash,r.card_hash,r.bank_posted_date,r.amount,to_jsonb(d),to_jsonb(c),ad,ac);
 end loop;
 select jsonb_agg(to_jsonb(a) order by a.id) into after_accounts from public.accounts a where a.id=any(ids) and a.user_id=uid;
 select jsonb_agg(to_jsonb(x) order by account,type,status) into after_totals from (select "accountId" account,type,status,count(*) n,sum(amount) amount from public.transactions where user_id=uid and "accountId"=any(ids) group by 1,2,3)x;
 if before_accounts is distinct from after_accounts or before_totals is distinct from after_totals then raise exception 'Account balance, account metadata or ledger totals changed; rollback.';end if;
 return jsonb_build_object('ok',true,'already_applied',false,'groups',n,'cash_delta',0);
end;$$;
revoke execute on function public.apply_verified_card_payment_dates(uuid,jsonb,jsonb) from public,anon,service_role;
grant execute on function public.apply_verified_card_payment_dates(uuid,jsonb,jsonb) to authenticated;

create function public.reverse_verified_card_payment_dates(p_reversal uuid,p_batch uuid,p_accounts jsonb,p_expected_versions jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();ids uuid[];b public.verified_card_payment_date_batches%rowtype;rv public.verified_card_payment_date_reversals%rowtype;g public.verified_card_payment_date_groups%rowtype;d public.transactions%rowtype;c public.transactions%rowtype;n integer;before_accounts jsonb;after_accounts jsonb;before_totals jsonb;after_totals jsonb;ad jsonb;ac jsonb;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(uid::text,0));
 if p_reversal is null or p_batch is null or jsonb_typeof(p_expected_versions) is distinct from 'object' then raise exception 'Exact whole reversal evidence required.';end if;
 select * into b from public.verified_card_payment_date_batches where id=p_batch and user_id=uid;
 if not found then raise exception 'Owned original correction batch required.';end if;
 select count(*) into n from public.verified_card_payment_date_groups where batch_id=p_batch and user_id=uid;
 if n<1 or n<>jsonb_array_length(b.groups_evidence) or (select count(*) from jsonb_object_keys(p_expected_versions))<>2*n then raise exception 'Complete original group and all corrected row versions required.';end if;
 select * into rv from public.verified_card_payment_date_reversals where original_batch=p_batch and user_id=uid;
 if found then
  if rv.id<>p_reversal or rv.accounts_evidence is distinct from p_accounts or rv.expected_versions is distinct from p_expected_versions or exists(select 1 from public.verified_card_payment_date_groups j where j.batch_id=p_batch and (not exists(select 1 from public.transactions t where t.id=j.debit_id and (to_jsonb(t)-'updated_at')=(j.before_debit-'updated_at')) or not exists(select 1 from public.transactions t where t.id=j.credit_id and (to_jsonb(t)-'updated_at')=(j.before_credit-'updated_at')))) then raise exception 'Conflicting reversal retry.';end if;
  return jsonb_build_object('ok',true,'already_reversed',true,'groups',n,'cash_delta',0);
 end if;
 ids:=public.lock_verified_card_payment_accounts(uid,p_accounts,b.groups_evidence,true);
 perform 1 from public.transactions where user_id=uid and "accountId"=any(ids) order by id for update;
 for g in select * from public.verified_card_payment_date_groups where batch_id=p_batch and user_id=uid order by group_id loop
  if exists(select 1 from public.period_locks where user_id=uid and year_month in(to_char((g.before_debit->>'date')::date,'YYYY-MM'),to_char((g.before_credit->>'date')::date,'YYYY-MM'),to_char(g.posted_date,'YYYY-MM'))) then raise exception 'Historical accounting period locked.';end if;
  select * into d from public.transactions where id=g.debit_id and user_id=uid for update;
  if not found or to_jsonb(d) is distinct from g.after_debit or d.updated_at is distinct from (p_expected_versions->>g.debit_id::text)::timestamptz then raise exception 'Corrected debit version differs.';end if;
  select * into c from public.transactions where id=g.credit_id and user_id=uid for update;
  if not found or to_jsonb(c) is distinct from g.after_credit or c.updated_at is distinct from (p_expected_versions->>g.credit_id::text)::timestamptz then raise exception 'Corrected credit version differs.';end if;
 end loop;
 select jsonb_agg(to_jsonb(a) order by a.id) into before_accounts from public.accounts a where a.id=any(ids) and a.user_id=uid;
 select jsonb_agg(to_jsonb(x) order by account,type,status) into before_totals from (select "accountId" account,type,status,count(*) n,sum(amount) amount from public.transactions where user_id=uid and "accountId"=any(ids) group by 1,2,3)x;
 insert into public.verified_card_payment_date_reversals(id,original_batch,user_id,accounts_evidence,expected_versions) values(p_reversal,p_batch,uid,p_accounts,p_expected_versions);
 for g in select * from public.verified_card_payment_date_groups where batch_id=p_batch and user_id=uid order by group_id loop
  update public.transactions set date=(g.before_debit->>'date')::date where id=g.debit_id and user_id=uid returning to_jsonb(transactions) into ad;
  update public.transactions set date=(g.before_credit->>'date')::date where id=g.credit_id and user_id=uid returning to_jsonb(transactions) into ac;
  if (ad-'updated_at') is distinct from (g.before_debit-'updated_at') or (ac-'updated_at') is distinct from (g.before_credit-'updated_at') then raise exception 'Unexpected reversal mutation; rollback.';end if;
 end loop;
 select jsonb_agg(to_jsonb(a) order by a.id) into after_accounts from public.accounts a where a.id=any(ids) and a.user_id=uid;
 select jsonb_agg(to_jsonb(x) order by account,type,status) into after_totals from (select "accountId" account,type,status,count(*) n,sum(amount) amount from public.transactions where user_id=uid and "accountId"=any(ids) group by 1,2,3)x;
 if before_accounts is distinct from after_accounts or before_totals is distinct from after_totals then raise exception 'Account balance or ledger totals changed; rollback.';end if;
 return jsonb_build_object('ok',true,'already_reversed',false,'groups',n,'cash_delta',0);
end;$$;
revoke execute on function public.reverse_verified_card_payment_dates(uuid,uuid,jsonb,jsonb) from public,anon,service_role;
grant execute on function public.reverse_verified_card_payment_dates(uuid,uuid,jsonb,jsonb) to authenticated;
