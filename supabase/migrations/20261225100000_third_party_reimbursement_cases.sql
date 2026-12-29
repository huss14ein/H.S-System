-- TEST-ONLY candidate: explicit evidence-linked classification of already-booked cash legs.
-- Memo case progress is never a ledger receivable, income, or an additional financial event.
begin;
create table public.third_party_reimbursement_cases (
 id uuid primary key, user_id uuid not null references auth.users(id), label text not null check(length(trim(label)) between 1 and 140), memo_note text not null default '' check(length(memo_note)<=2000), created_at timestamptz not null default now(), unique(id,user_id)
);
create table public.third_party_reimbursement_claims (
 id uuid primary key, user_id uuid not null references auth.users(id), case_id uuid not null, transaction_id uuid references public.transactions(id), kind text not null check(kind in ('outlay','receipt','offset')), amount numeric not null check(amount>0 and scale(amount)<=2), posted_date date not null, source_hash text not null check(source_hash ~ '^[a-f0-9]{64}$'), obligation_hash text check(obligation_hash is null or obligation_hash ~ '^[a-f0-9]{64}$'), before_snapshot jsonb not null, created_at timestamptz not null default now(), reversed_at timestamptz,
 foreign key(case_id,user_id) references public.third_party_reimbursement_cases(id,user_id), unique(user_id,source_hash), check((kind='offset' and transaction_id is null and obligation_hash is not null) or (kind in ('outlay','receipt') and transaction_id is not null and obligation_hash is null))
);
create unique index third_party_one_active_claim on public.third_party_reimbursement_claims(transaction_id) where reversed_at is null;
alter table public.third_party_reimbursement_cases enable row level security;
alter table public.third_party_reimbursement_claims enable row level security;
create policy third_party_read_own_cases on public.third_party_reimbursement_cases for select to authenticated using(user_id=(select auth.uid()));
create policy third_party_read_own_claims on public.third_party_reimbursement_claims for select to authenticated using(user_id=(select auth.uid()));
revoke all on public.third_party_reimbursement_cases,public.third_party_reimbursement_claims from public,anon,authenticated;
-- Snapshot contains original note/category metadata; browser may read only narrow view via RPC.
grant select on public.third_party_reimbursement_cases to authenticated;
grant select(id,user_id,case_id,transaction_id,kind,amount,posted_date,source_hash,obligation_hash,created_at,reversed_at) on public.third_party_reimbursement_claims to authenticated;
create function public.third_party_confirmed_category(p_kind text) returns text language sql immutable set search_path='' as $$ select case p_kind when 'outlay' then 'Third-party outlay' when 'receipt' then 'Third-party reimbursement' end $$;
-- No direct client insertion of the reserved category: an active immutable linked claim is mandatory.
create function public.guard_third_party_reimbursement_transaction() returns trigger language plpgsql security definer set search_path='' as $$
declare j public.third_party_reimbursement_claims%rowtype; desired jsonb;
begin
 if tg_op='INSERT' then if lower(trim(coalesce(new.category,''))) in ('third-party outlay','third-party reimbursement') then raise exception 'Use verified reimbursement claim.';end if;return new;end if;
 select * into j from public.third_party_reimbursement_claims where transaction_id=old.id and reversed_at is null;
 if found then
   if tg_op='DELETE' then raise exception 'Reverse reimbursement claim first.';end if;
   desired:=j.before_snapshot || jsonb_build_object('category',public.third_party_confirmed_category(j.kind),'budgetCategory',null,'budget_category',null,'category_id',null,'subcategory',null);
   if (to_jsonb(old)-'updated_at')=(j.before_snapshot-'updated_at') and (to_jsonb(new)-'updated_at')=(desired-'updated_at') then return new;end if;
   raise exception 'Reverse reimbursement claim before editing its booked transaction.';
 end if;
 if lower(trim(coalesce(old.category,''))) in ('third-party outlay','third-party reimbursement') then
   if tg_op='DELETE' then raise exception 'Reverse reimbursement claim first.';end if;
   select * into j from public.third_party_reimbursement_claims where transaction_id=old.id and reversed_at is not null order by reversed_at desc limit 1;
   if found and (to_jsonb(new)-'updated_at')=(j.before_snapshot-'updated_at') then return new;end if;
   raise exception 'Invalid reimbursement reversal.';
 end if;
 if tg_op='DELETE' then return old;end if;
 if lower(trim(coalesce(new.category,''))) in ('third-party outlay','third-party reimbursement') then raise exception 'Use verified reimbursement claim.';end if;
 return new;
end $$;
create trigger third_party_reimbursement_transaction_guard before insert or update or delete on public.transactions for each row execute function public.guard_third_party_reimbursement_transaction();
create function public.third_party_create_case(p_id uuid,p_label text,p_memo text default '') returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.third_party_reimbursement_cases%rowtype;
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved owner required.';end if;
 if p_id is null or p_label is null or length(trim(p_label)) not between 1 and 140 or p_memo is null or length(p_memo)>2000 then raise exception 'Enter a case label.';end if;
 insert into public.third_party_reimbursement_cases(id,user_id,label,memo_note) values(p_id,u,trim(p_label),trim(p_memo)) on conflict(id) do nothing;
 select * into c from public.third_party_reimbursement_cases where id=p_id and user_id=u;
 if not found or (c.label<>trim(p_label) or c.memo_note<>trim(p_memo)) then raise exception 'Case identity conflict.';end if;
 return jsonb_build_object('ok',true,'case_id',c.id,'cash_delta','0.00');
end $$;
create function public.third_party_link_claim(p_id uuid,p_case uuid,p_transaction uuid,p_kind text,p_amount text,p_date date,p_category text,p_source_hash text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.third_party_reimbursement_cases%rowtype;t public.transactions%rowtype;a public.accounts%rowtype;j public.third_party_reimbursement_claims%rowtype;n numeric; owed numeric;received numeric;row_count_local integer;
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved owner required.';end if;
 if p_confirmed is distinct from true or p_id is null or p_transaction is null or p_kind is null or p_kind not in ('outlay','receipt') or p_amount is null or p_amount !~ '^\d{1,18}\.\d{2}$' or p_source_hash is null or p_source_hash !~ '^[a-f0-9]{64}$' or p_date is null or p_date>timezone('Asia/Riyadh',now())::date then raise exception 'Exact confirmed independent source required.';end if;
 n:=p_amount::numeric;if n<=0 then raise exception 'Positive exact source amount required.';end if;
 select * into c from public.third_party_reimbursement_cases where id=p_case and user_id=u for update;if not found then raise exception 'Owner case required.';end if;
 select * into j from public.third_party_reimbursement_claims where id=p_id and user_id=u;
 if found then
   if j.case_id=p_case and j.transaction_id=p_transaction and j.kind=p_kind and j.amount=n and j.posted_date=p_date and j.source_hash=p_source_hash and j.reversed_at is null and j.before_snapshot->>'category' is not distinct from p_category then return jsonb_build_object('ok',true,'already',true,'cash_delta','0.00');end if;
   raise exception 'Claim identity conflict.';
 end if;
 select * into t from public.transactions where id=p_transaction and user_id=u for update;if not found then raise exception 'Owner booked transaction not found.';end if;
 select * into a from public.accounts where id=t."accountId" and user_id=u for update;if not found or lower(trim(coalesce(a.type,''))) not in ('bank','cash','credit','checking','credit card','debit','savings') or a.currency is distinct from 'SAR' then raise exception 'Verified owner SAR bank/card account required.';end if;
 if t.status is distinct from 'Approved' or t.date::date is distinct from p_date or t.category is distinct from p_category or t.amount is distinct from (case p_kind when 'outlay' then -n else n end) or t.type is distinct from (case p_kind when 'outlay' then 'expense' else 'income' end) then raise exception 'Book changed or differs from source.';end if;
 if t."transferGroupId" is not null or t.transfer_group_id is not null or t."transferRole" is not null or t.transfer_role is not null or t.reconciliation_adjustment_id is not null or t.historical_transfer_restoration_id is not null or t.historical_false_transfer_reclassification_id is not null or coalesce(t.note,'') ilike '%__FINOVA_SPLITS__%' or coalesce(t.note,'') ilike '%installment%' or lower(trim(coalesce(t.category,''))) in ('transfer','transfers','source movement (classification held)','reconciliation adjustment','rewards statement credit','rewards cash deposit','third-party outlay','third-party reimbursement') then raise exception 'Existing linked, split or held financial event requires separate review.';end if;
 if exists(select 1 from public.account_shares where account_id=a.id) or exists(select 1 from public.budget_shared_transactions where source_transaction_id=t.id) or exists(select 1 from public.budget_shares where (owner_user_id=u or shared_with_user_id=u) and (category is null or lower(category) in ('all',lower(coalesce(t."budgetCategory",t.budget_category,''))))) then raise exception 'Shared account or budget requires separate review.';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(p_date,'YYYY-MM'),to_char(timezone('Asia/Riyadh',now())::date,'YYYY-MM'))) then raise exception 'Period locked.';end if;
 select coalesce(sum(amount) filter(where kind='outlay'),0),coalesce(sum(amount) filter(where kind='receipt'),0) into owed,received from public.third_party_reimbursement_claims where case_id=c.id and reversed_at is null;
 if p_kind='receipt' and owed=0 then raise exception 'Receipt requires confirmed original outlay.';end if;
 -- Overpayment remains a separately disclosed unresolved memo excess, never earned income.
 insert into public.third_party_reimbursement_claims(id,user_id,case_id,transaction_id,kind,amount,posted_date,source_hash,before_snapshot) values(p_id,u,c.id,t.id,p_kind,n,p_date,p_source_hash,to_jsonb(t));
 update public.transactions set category=public.third_party_confirmed_category(p_kind),"budgetCategory"=null,budget_category=null,category_id=null,subcategory=null where id=t.id and user_id=u;
 get diagnostics row_count_local=row_count;if row_count_local<>1 then raise exception 'Incomplete claim; rolled back.';end if;
 return jsonb_build_object('ok',true,'already',false,'cash_delta','0.00');
end $$;
create function public.third_party_reverse_claim(p_id uuid,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();j public.third_party_reimbursement_claims%rowtype;t public.transactions%rowtype;prior public.transactions%rowtype;n integer;remain_out numeric;receipts numeric;
begin
 if u is null or p_confirmed is distinct from true or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved owner confirmation required.';end if;
 select * into j from public.third_party_reimbursement_claims where id=p_id and user_id=u;if not found then raise exception 'Owner claim required.';end if;
 perform 1 from public.third_party_reimbursement_cases where id=j.case_id and user_id=u for update;
 select * into j from public.third_party_reimbursement_claims where id=p_id and user_id=u for update;
 if j.reversed_at is not null then return jsonb_build_object('ok',true,'already',true,'cash_delta','0.00');end if;
 if j.kind='offset' then
   if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(j.posted_date,'YYYY-MM'),to_char(timezone('Asia/Riyadh',now())::date,'YYYY-MM'))) then raise exception 'Period locked.';end if;
   update public.third_party_reimbursement_claims set reversed_at=now() where id=j.id and user_id=u;return jsonb_build_object('ok',true,'already',false,'cash_delta','0.00');
 end if;
 select * into t from public.transactions where id=j.transaction_id and user_id=u for update;if not found or t.category is distinct from public.third_party_confirmed_category(j.kind) then raise exception 'Claim ledger mismatch.';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(j.posted_date,'YYYY-MM'),to_char(timezone('Asia/Riyadh',now())::date,'YYYY-MM'))) then raise exception 'Period locked.';end if;
 select coalesce(sum(amount) filter(where kind='outlay' and id<>j.id),0),coalesce(sum(amount) filter(where kind in ('receipt','offset') and id<>j.id),0) into remain_out,receipts from public.third_party_reimbursement_claims where case_id=j.case_id and reversed_at is null;
 if j.kind='outlay' and remain_out=0 and receipts>0 then raise exception 'Reverse linked receipts before final outlay.';end if;
 prior:=jsonb_populate_record(null::public.transactions,j.before_snapshot);
 if exists(select 1 from public.account_shares where account_id=t."accountId") or exists(select 1 from public.budget_shared_transactions where source_transaction_id=t.id) or exists(select 1 from public.budget_shares where (owner_user_id=u or shared_with_user_id=u) and (category is null or lower(category) in ('all',lower(coalesce(prior."budgetCategory",prior.budget_category,''))))) then raise exception 'Shared account or budget requires separate review.';end if;
 update public.third_party_reimbursement_claims set reversed_at=now() where id=j.id and user_id=u;
 update public.transactions set category=prior.category,"budgetCategory"=prior."budgetCategory",budget_category=prior.budget_category,category_id=prior.category_id,subcategory=prior.subcategory where id=t.id and user_id=u;
 get diagnostics n=row_count;if n<>1 then raise exception 'Incomplete reversal; rolled back.';end if;return jsonb_build_object('ok',true,'already',false,'cash_delta','0.00');
end $$;
-- Noncash settlement reduces memo progress only. External payment and obligation proof are distinct.
create function public.third_party_link_offset(p_id uuid,p_case uuid,p_amount text,p_date date,p_source_hash text,p_obligation_hash text,p_confirmed boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();c public.third_party_reimbursement_cases%rowtype;j public.third_party_reimbursement_claims%rowtype;n numeric;
begin
 if u is null or not exists(select 1 from public.users where id=u and lower(trim(role))='admin' and approved is true and not signup_rejected) then raise exception 'Approved owner required.';end if;
 if p_confirmed is distinct from true or p_id is null or p_amount is null or p_amount !~ '^\d{1,18}\.\d{2}$' or p_source_hash is null or p_source_hash !~ '^[a-f0-9]{64}$' or p_obligation_hash is null or p_obligation_hash !~ '^[a-f0-9]{64}$' or p_source_hash=p_obligation_hash or p_date is null or p_date>timezone('Asia/Riyadh',now())::date then raise exception 'Exact external payment and separate obligation proof required.';end if;
 n:=p_amount::numeric;if n<=0 then raise exception 'Positive exact source amount required.';end if;
 select * into c from public.third_party_reimbursement_cases where id=p_case and user_id=u for update;if not found then raise exception 'Owner case required.';end if;
 select * into j from public.third_party_reimbursement_claims where id=p_id and user_id=u;
 if found then if j.case_id=p_case and j.kind='offset' and j.amount=n and j.posted_date=p_date and j.source_hash=p_source_hash and j.obligation_hash=p_obligation_hash and j.reversed_at is null then return jsonb_build_object('ok',true,'already',true,'cash_delta','0.00');end if;raise exception 'Claim identity conflict.';end if;
 if not exists(select 1 from public.third_party_reimbursement_claims where case_id=c.id and kind='outlay' and reversed_at is null) then raise exception 'Offset requires confirmed original outlay.';end if;
 if exists(select 1 from public.period_locks where user_id=u and year_month in(to_char(p_date,'YYYY-MM'),to_char(timezone('Asia/Riyadh',now())::date,'YYYY-MM'))) then raise exception 'Period locked.';end if;
 insert into public.third_party_reimbursement_claims(id,user_id,case_id,kind,amount,posted_date,source_hash,obligation_hash,before_snapshot) values(p_id,u,c.id,'offset',n,p_date,p_source_hash,p_obligation_hash,'{}'::jsonb);
 return jsonb_build_object('ok',true,'already',false,'cash_delta','0.00','memo_only',true);
end $$;
revoke all on function public.third_party_link_offset(uuid,uuid,text,date,text,text,boolean) from public,anon,authenticated;
grant execute on function public.third_party_link_offset(uuid,uuid,text,date,text,text,boolean) to authenticated;
create function public.third_party_list_cases() returns jsonb language sql security invoker set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'label',c.label,'memo_note',c.memo_note,'claims',coalesce((select jsonb_agg(jsonb_build_object('id',j.id,'kind',j.kind,'amount',j.amount::text,'transaction_id',j.transaction_id,'source_hash',j.source_hash,'obligation_hash',j.obligation_hash,'posted_date',j.posted_date,'reversed_at',j.reversed_at) order by j.created_at,j.id) from public.third_party_reimbursement_claims j where j.case_id=c.id and j.user_id=c.user_id),'[]'::jsonb)) order by c.created_at desc),'[]'::jsonb) from public.third_party_reimbursement_cases c where c.user_id=auth.uid()
$$;
revoke all on function public.third_party_list_cases() from public,anon,authenticated;
grant execute on function public.third_party_list_cases() to authenticated;
revoke all on function public.third_party_confirmed_category(text),public.guard_third_party_reimbursement_transaction(),public.third_party_create_case(uuid,text,text),public.third_party_link_claim(uuid,uuid,uuid,text,text,date,text,text,boolean),public.third_party_reverse_claim(uuid,boolean) from public,anon,authenticated;
grant execute on function public.third_party_create_case(uuid,text,text),public.third_party_link_claim(uuid,uuid,uuid,text,text,date,text,text,boolean),public.third_party_reverse_claim(uuid,boolean) to authenticated;
commit;
