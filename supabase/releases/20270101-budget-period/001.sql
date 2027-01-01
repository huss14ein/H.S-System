-- Schema-only release candidate; no owner data, no seeded or changed cash transactions.
-- Requires checked production hashes, current-session approval boundary, and release authorization.
begin;
do $$begin
 if (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('public.finova_manual_lines(jsonb,numeric,uuid,text)')) is distinct from 'ef66ada02914320f3b9161c7e10c2ba0'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('public.finova_threshold_budget_window(uuid,date,date,jsonb,jsonb)')) is distinct from 'ff258875a860900fbbb580f6902f3a6d'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('public.finova_manual_lock(uuid)')) is distinct from 'fc356a979e26d6b2ef13470997ddc456'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('public.finova_manual_linked(uuid)')) is distinct from '811f1942615c2c72a0e74766f4dcb8a6'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('public.create_my_manual_ledger_event(uuid,jsonb)')) is distinct from '3cb123d4e50dcf491ff6cb8ad2c1f639'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('finova_security.create_my_manual_ledger_event(uuid,jsonb)')) is distinct from 'e1f6e5a863e055cfa5af3f9f881e827c'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('finova_security.assert_approved_rpc_caller()')) is distinct from '5e32f7c51575b665bb2500bfd95ab141'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('public.finova_job_owner(uuid)')) is distinct from '119e333625ba4e71180b6c1f3ea811c1'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('public.finova_approved_session()')) is distinct from '989b9b23a69c384ab0633607c0232641'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid=to_regprocedure('public.finova_salary_plan_for_date(uuid,date)')) is distinct from '720f06a15f05b29ffbacd69ab56f6146'
 then raise exception 'Budget-period base routine differs; abort schema migration without writes';end if;
 if to_regclass('public.finova_budget_period_attributions') is not null or to_regclass('public.finova_budget_period_attribution_events') is not null or to_regprocedure('public.read_my_budget_period_attributions()') is not null or to_regprocedure('public.change_my_budget_period_attribution(uuid,date,numeric,int,text,jsonb,text,boolean)') is not null or to_regprocedure('public.create_my_manual_ledger_event_with_budget_period(uuid,jsonb,jsonb,text)') is not null then raise exception 'Budget-period schema already exists; inspect before migration';end if;
end$$;

create table public.finova_budget_period_attributions(
 transaction_id uuid primary key references public.transactions(id), user_id uuid not null references auth.users(id),
 actual_date date not null, account_id uuid not null references public.accounts(id), source_category text not null,
 amount_minor numeric not null check(amount_minor>0 and trunc(amount_minor)=amount_minor), start_day int not null check(start_day between 1 and 31),
 allocations jsonb not null check(jsonb_typeof(allocations)='array'), row_proof text not null,
 state text not null check(state in ('active','reversed')), revision int not null check(revision>0), reason text not null,
 updated_at timestamptz not null default clock_timestamp()
);
create index finova_budget_period_attributions_owner on public.finova_budget_period_attributions(user_id,actual_date);
create table public.finova_budget_period_attribution_events(
 id uuid primary key default gen_random_uuid(), transaction_id uuid not null references public.transactions(id), user_id uuid not null references auth.users(id),
 revision int not null, action text not null check(action in ('allocate','reverse')), evidence jsonb not null, event_at timestamptz not null default clock_timestamp(), unique(transaction_id,revision)
);
alter table public.finova_budget_period_attributions enable row level security;
alter table public.finova_budget_period_attribution_events enable row level security;
revoke all on public.finova_budget_period_attributions,public.finova_budget_period_attribution_events from public,anon,authenticated,service_role;
create function public.finova_budget_cycle_start(p_day date,p_start int) returns date language sql immutable set search_path='' as $$
 select (date_trunc('month',p_day)::date + (least(p_start,extract(day from (date_trunc('month',p_day)+interval '1 month - 1 day'))::int)-1))::date
$$;
create function public.read_my_budget_period_attributions() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not public.finova_job_owner(u) then raise exception 'Approved owner only';end if;
 return jsonb_build_object('allocations',coalesce((select jsonb_agg((to_jsonb(a)-'user_id'-'row_proof')||jsonb_build_object('amount_minor',trim_scale(a.amount_minor)::text) order by a.actual_date desc) from public.finova_budget_period_attributions a where a.user_id=u),'[]'::jsonb),'events',coalesce((select jsonb_agg(to_jsonb(e)-'user_id' order by e.event_at desc) from public.finova_budget_period_attribution_events e where e.user_id=u),'[]'::jsonb));
end$$;
create function public.change_my_budget_period_attribution(p_transaction uuid,p_date date,p_minor numeric,p_revision int,p_action text,p_allocations jsonb,p_reason text,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); t public.transactions; a public.finova_budget_period_attributions; d int; actual_start date; target_start date; category_n text; line_n jsonb; canonical jsonb:='[]'; total numeric:=0; n numeric; seen date[]:='{}'; new_rev int; state_n text; evidence jsonb; raw jsonb;
begin
 if u is null or not public.finova_job_owner(u) or p_confirmed is distinct from true then raise exception 'Approved owner and explicit budget period confirmation required';end if;
 if p_action not in ('allocate','reverse') or p_revision is null or p_revision<0 or p_date is null or p_minor is null or p_minor<=0 or trunc(p_minor)<>p_minor or length(coalesce(trim(p_reason),''))<5 or length(p_reason)>500 then raise exception 'Exact amount, date, revision and reason required';end if;
 -- Use the same owner lock/order as manual ledger posting. A failed allocation in
 -- the atomic create wrapper rolls back the actual ledger insert as well.
 perform public.finova_manual_lock(u);
 select month_start_day into d from public.settings where user_id=u;if d is null or d not between 1 and 31 then raise exception 'Saved fiscal calendar required';end if;
 select * into t from public.transactions where id=p_transaction and user_id=u and date::date=p_date and lower(status::text)='approved' and lower(type)='expense' and amount*100=-p_minor;
 if not found then raise exception 'Exact approved native expense required';end if;
 raw:=to_jsonb(t);category_n:=coalesce(nullif(trim(raw->>'budget_category'),''),nullif(trim(raw->>'budgetCategory'),''),nullif(trim(t.category),''));
 if category_n is null or coalesce(raw->>'currency','SAR')<>'SAR' or not exists(select 1 from public.accounts x where x.id=t."accountId" and x.user_id=u and x.currency='SAR' and coalesce(lower(trim(x.owner)),'') in ('','null','undefined')) or position('__FINOVA_SPLITS__' in coalesce(t.note,''))>0 or lower(trim(t.category))~'transfer|refund|reimbursement|opening balance|reconciliation|third.party|reward|classification held|debt payment' then raise exception 'Only own ordinary native SAR unsplit source expenses are eligible';end if;
 if nullif(trim(raw->>'budget_category'),'') is not null and nullif(trim(raw->>'budgetCategory'),'') is not null and lower(trim(raw->>'budget_category'))<>lower(trim(raw->>'budgetCategory')) then raise exception 'Conflicting source budget category';end if;
 if exists(select 1 from public.budget_shared_transactions x where x.source_transaction_id=t.id) or public.finova_manual_linked(t.id) then raise exception 'Shared or separately linked source requires independent reviewed authority';end if;
 if exists(select 1 from public.finova_annual_budget_attributions x where x.transaction_id=t.id and x.state='active') then raise exception 'Reverse existing annual attribution first';end if;
 actual_start:=public.finova_budget_cycle_start(p_date,d);if p_date<actual_start then actual_start:=public.finova_budget_cycle_start((date_trunc('month',p_date)-interval '1 month')::date,d);end if;
 select * into a from public.finova_budget_period_attributions where transaction_id=p_transaction and user_id=u for update;
 if coalesce(a.revision,0)<>p_revision then raise exception 'Budget period allocation changed; reload';end if;
 if exists(select 1 from public.finova_fiscal_closes c where c.user_id=u and c.state='closed' and p_date between c.starts_on and c.ends_on) then raise exception 'Reopen affected closed period before allocation';end if;
 if p_action='allocate' then
  if a.state='active' then raise exception 'Expense already has an active budget-period allocation; reverse first';end if;
  if jsonb_typeof(p_allocations) is distinct from 'array' or jsonb_array_length(p_allocations) not between 1 and 24 then raise exception 'Between one and 24 explicit budget periods required';end if;
  for line_n in select value from jsonb_array_elements(p_allocations) loop
   if coalesce(line_n->>'cycle_start','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(line_n->>'amount_minor','')!~'^[0-9]{1,16}$' then raise exception 'Exact future cycle start and integer halalas required';end if;
   target_start:=(line_n->>'cycle_start')::date;n:=(line_n->>'amount_minor')::numeric;
   if target_start<>public.finova_budget_cycle_start(target_start,d) or target_start<=actual_start or date_trunc('month',target_start)>date_trunc('month',actual_start)+interval '24 months' or target_start=any(seen) or n<=0 then raise exception 'Target must be a distinct future financial cycle within 24 months';end if;
   if exists(select 1 from public.finova_fiscal_closes c where c.user_id=u and c.state='closed' and target_start between c.starts_on and c.ends_on) then raise exception 'Reopen affected target budget period first';end if;
   total:=total+n;if total>p_minor then raise exception 'Budget allocation exceeds actual expense';end if;seen:=array_append(seen,target_start);canonical:=canonical||jsonb_build_array(jsonb_build_object('cycle_start',target_start,'amount_minor',n::text));
  end loop;
  state_n:='active';
 else
  if a.state is distinct from 'active' or a.row_proof<>md5(to_jsonb(t)::text) then raise exception 'Existing exact active allocation required';end if;
  canonical:=a.allocations;
  if exists(select 1 from jsonb_array_elements(canonical) x join public.finova_fiscal_closes c on (x->>'cycle_start')::date between c.starts_on and c.ends_on where c.user_id=u and c.state='closed') then raise exception 'Reopen affected target period before reversal';end if;
  state_n:='reversed';
 end if;
 new_rev:=coalesce(a.revision,0)+1;
 evidence:=jsonb_build_object('transaction_id',p_transaction,'actual_date',p_date,'account_id',t."accountId",'source_category',category_n,'amount_minor',trim_scale(p_minor)::text,'start_day',d,'allocations',canonical,'reason',trim(p_reason),'financial_posting',false,'state',state_n,'revision',new_rev);
 insert into public.finova_budget_period_attributions(transaction_id,user_id,actual_date,account_id,source_category,amount_minor,start_day,allocations,row_proof,state,revision,reason)
 values(p_transaction,u,p_date,t."accountId",category_n,p_minor,d,canonical,md5(to_jsonb(t)::text),state_n,new_rev,trim(p_reason))
 on conflict(transaction_id) do update set allocations=excluded.allocations,row_proof=excluded.row_proof,amount_minor=excluded.amount_minor,source_category=excluded.source_category,actual_date=excluded.actual_date,account_id=excluded.account_id,start_day=excluded.start_day,state=excluded.state,revision=excluded.revision,reason=excluded.reason,updated_at=clock_timestamp();
 insert into public.finova_budget_period_attribution_events(transaction_id,user_id,revision,action,evidence) values(p_transaction,u,new_rev,p_action,evidence);
 return evidence;
end$$;
create function public.create_my_manual_ledger_event_with_budget_period(p_id uuid,p_req jsonb,p_allocation jsonb,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); result jsonb; a public.finova_budget_period_attributions; tx uuid; desired jsonb; actual_date date; amount_minor numeric; existing jsonb;
begin
 if u is null or not public.finova_job_owner(u) or p_req->>'operation' is distinct from 'expense' or p_req->'confirmed' is distinct from 'true'::jsonb then raise exception 'Approved owner expense only';end if;
 -- Persist intent in manual receipt key, so changed retry cannot silently reuse
 -- the source for a different budget attribution.
 result:=public.create_my_manual_ledger_event(p_id,p_req||jsonb_build_object('budget_period_intent',p_allocation,'budget_period_reason',p_reason));
 tx:=(result->>'transaction_id')::uuid;actual_date:=(p_req->>'date')::date;amount_minor:=public.finova_manual_exact(p_req->>'amount')*100;
 select * into a from public.finova_budget_period_attributions where transaction_id=tx and user_id=u;
 if found then
  if a.state<>'active' or a.amount_minor<>amount_minor or a.actual_date<>actual_date then raise exception 'Existing allocation no longer matches; review original expense';end if;
  return result||jsonb_build_object('budget_period_attribution',(to_jsonb(a)-'row_proof'-'user_id')||jsonb_build_object('financial_posting',false,'amount_minor',trim_scale(a.amount_minor)::text));
 end if;
 return result||jsonb_build_object('budget_period_attribution',public.change_my_budget_period_attribution(tx,actual_date,amount_minor,0,'allocate',p_allocation,p_reason,true));
end$$;
create function public.finova_guard_future_budget_expense() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.finova_budget_period_attributions a where a.transaction_id=old.id and a.state='active') then raise exception 'Reverse active budget-period allocation before changing source expense';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create trigger finova_future_budget_source_guard before update or delete on public.transactions for each row execute function public.finova_guard_future_budget_expense();
create function public.finova_guard_annual_against_future_budget_period() returns trigger language plpgsql security definer set search_path='' as $$begin
 if new.state='active' and exists(select 1 from public.finova_budget_period_attributions a where a.transaction_id=new.transaction_id and a.state='active') then raise exception 'Reverse active future budget period allocation first';end if;return new;
end$$;
create trigger finova_future_annual_exclusive before insert or update on public.finova_annual_budget_attributions for each row execute function public.finova_guard_annual_against_future_budget_period();
revoke all on function public.finova_guard_annual_against_future_budget_period() from public,anon,authenticated,service_role;
revoke all on function public.finova_budget_cycle_start(date,int),public.read_my_budget_period_attributions(),public.change_my_budget_period_attribution(uuid,date,numeric,int,text,jsonb,text,boolean),public.create_my_manual_ledger_event_with_budget_period(uuid,jsonb,jsonb,text),public.finova_guard_future_budget_expense() from public,anon,authenticated,service_role;
grant execute on function public.read_my_budget_period_attributions(),public.change_my_budget_period_attribution(uuid,date,numeric,int,text,jsonb,text,boolean),public.create_my_manual_ledger_event_with_budget_period(uuid,jsonb,jsonb,text) to authenticated;
create or replace function public.finova_threshold_budget_window(u uuid,lo date,hi date,banks jsonb,cards jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare a record;m jsonb;ids uuid[]:='{}';t record;category text;cat text;s numeric;x jsonb;split jsonb;sumlines numeric;amount numeric;spent jsonb:='{}';raw jsonb;attribution public.finova_annual_budget_attributions;allocated_out jsonb:='{}';future public.finova_budget_period_attributions;source_row public.transactions;future_total numeric;future_in jsonb:='{}';future_out jsonb:='{}';begin
 if jsonb_typeof(banks) is distinct from 'array' or jsonb_typeof(cards) is distinct from 'array' or lo>hi then return public.finova_threshold_domain_result('held','source_coverage');end if;
 if exists(select 1 from public.budget_shares x where x.owner_user_id=u) then return public.finova_threshold_domain_result('held','shared_budget_scope_unverified');end if;
 for a in select id,type,currency from public.accounts where user_id=u and lower(trim(coalesce(owner,''))) in('','null','undefined') and type in('Checking','Savings','Credit') loop
  if a.currency is distinct from 'SAR' then return public.finova_threshold_domain_result('held','native_currency_unverified');end if;
  select value into m from jsonb_array_elements(case when a.type='Credit' then cards else banks end) where value->>'account_id'=a.id::text;
  if not found or (m->>'status') is distinct from (case when a.type='Credit' then 'complete_source_card_economic_ledger' else 'complete_source_account_economic_ledger' end) or public.finova_threshold_date(m->>'issuer_start') is null or public.finova_threshold_date(m->>'issuer_start')>lo or public.finova_threshold_date(m->>'owner_cutoff') is null or public.finova_threshold_date(m->>'owner_cutoff')<>hi or (a.type='Credit' and (m->'budget_classification_complete') is distinct from 'true'::jsonb) or (a.type<>'Credit' and (m->'classification_open')='true'::jsonb) then return public.finova_threshold_domain_result('held','source_coverage_or_classification');end if;
  ids:=array_append(ids,a.id);
 end loop;if cardinality(ids)=0 then return public.finova_threshold_domain_result('held','no_verified_spending_accounts');end if;
 -- Explicitly held plan allocations are not folded into gross spend; exact
 -- BNPL due alerts have a separate verified schedule and no double posting.
 if exists(select 1 from public.installment_plans p where p.user_id=u and p.status::text='ACTIVE') then return public.finova_threshold_domain_result('held','installment_budget_allocation_unverified');end if;
 if exists(select 1 from public.transactions tx0 left join public.accounts ac on ac.id=tx0."accountId" and ac.user_id=u where tx0.user_id=u and tx0.status='Approved' and tx0.date between lo and hi and lower(tx0.type)='expense' and (ac.id is null or (lower(trim(coalesce(ac.owner,''))) in('','null','undefined') and not(ac.id=any(ids)))) and lower(trim(coalesce(tx0.category,''))) not in('transfer','transfers','reconciliation adjustment','opening balance','archived own-account transfer','third-party outlay','third-party reimbursement','rewards statement credit','rewards cash deposit')) then return public.finova_threshold_domain_result('held','uncovered_expense_account');end if;
 for t in select q.* from public.transactions q where q.user_id=u and q."accountId"=any(ids) and q.status='Approved' and q.date between lo and hi loop
  category:=lower(trim(coalesce(t.category,'')));raw:=to_jsonb(t);
  if category='source movement (classification held)' or category='reimbursement (original bill unmatched)' or (category~'refund|reimbursement' and category<>'third-party reimbursement') then return public.finova_threshold_domain_result('held','source_purpose_or_refund_unverified');end if;
  if category in('transfer','transfers','reconciliation adjustment','opening balance','archived own-account transfer','third-party outlay','third-party reimbursement','rewards statement credit','rewards cash deposit') or lower(t.type)='debt_payment' then continue;end if;
  if lower(t.type)='income' then if nullif(trim(coalesce(raw->>'budget_category',raw->>'budgetCategory','')),'') is not null then return public.finova_threshold_domain_result('held','income_budget_credit_unverified');end if;continue;end if;
  if lower(t.type)<>'expense' or t.amount>=0 or t.amount::text!~'^-?[0-9]{1,24}([.]\d{1,12})?$' or trunc(t.amount*100)<>t.amount*100 or coalesce(raw->>'currency','SAR')<>'SAR' then return public.finova_threshold_domain_result('held','native_amount_unverified');end if;
  if nullif(trim(raw->>'budget_category'),'') is not null and nullif(trim(raw->>'budgetCategory'),'') is not null and lower(trim(raw->>'budget_category'))<>lower(trim(raw->>'budgetCategory')) then return public.finova_threshold_domain_result('held','budget_category_conflict');end if;
  select * into attribution from public.finova_annual_budget_attributions att where att.transaction_id=t.id and att.user_id=u and att.state='active';
  if found then
   if attribution.row_proof<>md5(to_jsonb(t)::text) or attribution.amount_minor<>-t.amount*100 or attribution.actual_date<>t.date::date or not exists(select 1 from public.budgets b where b.id=attribution.target_budget_id and b.user_id=u and md5(to_jsonb(b)::text)=attribution.target_proof) then return public.finova_threshold_domain_result('held','annual_budget_allocation_source_changed');end if;
   cat:=lower(trim(attribution.source_category));allocated_out:=allocated_out||jsonb_build_object(cat,trim_scale(coalesce((allocated_out->>cat)::numeric,0)+attribution.amount_minor)::text);continue;
  end if;
  select * into future from public.finova_budget_period_attributions f where f.transaction_id=t.id and f.user_id=u and f.state='active';
  if found then
   if future.row_proof<>md5(to_jsonb(t)::text) or future.amount_minor<>-t.amount*100 or future.actual_date<>t.date::date then return public.finova_threshold_domain_result('held','future_budget_allocation_source_changed');end if;
   select sum((elem.val->>'amount_minor')::numeric) into future_total from jsonb_array_elements(future.allocations) elem(val);
   cat:=lower(trim(future.source_category));spent:=spent||jsonb_build_object(cat,coalesce((spent->>cat)::numeric,0)+future.amount_minor-future_total);
   future_out:=future_out||jsonb_build_object(cat,coalesce((future_out->>cat)::numeric,0)+future_total);continue;
  end if;
  if position('__FINOVA_SPLITS__' in coalesce(t.note,''))>0 then
   begin split:=trim(split_part(t.note,'__FINOVA_SPLITS__',2))::jsonb->'lines';exception when others then return public.finova_threshold_domain_result('held','invalid_split');end;
   if jsonb_typeof(split) is distinct from 'array' or jsonb_array_length(split)=0 or length(t.note)-length(replace(t.note,'__FINOVA_SPLITS__',''))<>length('__FINOVA_SPLITS__') then return public.finova_threshold_domain_result('held','invalid_split');end if;sumlines:=0;
   for x in select value from jsonb_array_elements(split) loop cat:=lower(trim(coalesce(x->>'category','')));amount:=public.finova_threshold_amount(x->>'amount');if cat='' or amount is null or amount<0 or trunc(amount*100)<>amount*100 or coalesce(x->>'currency','SAR')<>'SAR' then return public.finova_threshold_domain_result('held','invalid_split');end if;sumlines:=sumlines+amount;spent:=spent||jsonb_build_object(cat,(coalesce((spent->>cat)::numeric,0)+amount*100)::text);end loop;if sumlines<>-t.amount then return public.finova_threshold_domain_result('held','unallocated_split');end if;
  else cat:=lower(trim(coalesce(nullif(trim(raw->>'budget_category'),''),nullif(trim(raw->>'budgetCategory'),''),nullif(category,''),'')));if cat='' then return public.finova_threshold_domain_result('held','unclassified_spend');end if;spent:=spent||jsonb_build_object(cat,(coalesce((spent->>cat)::numeric,0)-t.amount*100)::text);end if;
 end loop;
 for future in select * from public.finova_budget_period_attributions f where f.user_id=u and f.state='active' and exists(select 1 from jsonb_array_elements(f.allocations) elem(val) where (elem.val->>'cycle_start')::date between lo and hi) loop
  select * into source_row from public.transactions where id=future.transaction_id and user_id=u and status='Approved';
  if not found or future.row_proof<>md5(to_jsonb(source_row)::text) or future.amount_minor<>-source_row.amount*100 or future.actual_date<>source_row.date::date or not(future.account_id=any(ids)) then return public.finova_threshold_domain_result('held','future_budget_allocation_source_changed');end if;
  -- A target in this window can be funded by a payment before lo, but the
  -- immutable receipt must itself be covered by the account's verified statement.
  select value into m from jsonb_array_elements(banks||cards) where value->>'account_id'=future.account_id::text;
  if not found or public.finova_threshold_date(m->>'issuer_start')>future.actual_date then return public.finova_threshold_domain_result('held','prior_payment_source_coverage');end if;
  cat:=lower(trim(future.source_category));
  for x in select value from jsonb_array_elements(future.allocations) where (value->>'cycle_start')::date between lo and hi loop
   amount:=(x->>'amount_minor')::numeric;spent:=spent||jsonb_build_object(cat,coalesce((spent->>cat)::numeric,0)+amount);
   future_in:=future_in||jsonb_build_object(cat,coalesce((future_in->>cat)::numeric,0)+amount);
  end loop;
 end loop;
 return jsonb_build_object('status','verified','reason','native_sar_gross_approved_source','spend_minor',spent,'owner_allocated_to_prior_fiscal_year_minor',allocated_out,'future_period_allocated_in_minor',future_in,'future_period_allocated_out_minor',future_out);end$$;

-- Preserve active dated salary policy; normalize only trailing numeric scale.
create or replace function public.finova_manual_lines(p_req jsonb,p_amount numeric,p_user uuid,p_role text) returns jsonb language plpgsql stable security definer set search_path='' as $$declare arr jsonb;linev jsonb;cat text;v numeric;sumv numeric:=0;outv jsonb:='[]';notev text:=coalesce(p_req->>'note','');policy jsonb;begin
 if p_role='admin' and nullif(p_req->>'date','') is not null then policy:=public.finova_salary_plan_for_date(p_user,(p_req->>'date')::date);end if;
 if policy is not null and policy->'valid' is distinct from 'true'::jsonb then raise exception 'Active salary budget category policy revision held';end if;
 if position('__FINOVA_SPLITS__' in notev)>0 then arr:=(trim(split_part(notev,'__FINOVA_SPLITS__',2))::jsonb)->'lines';if jsonb_typeof(arr)<>'array' or jsonb_array_length(arr)<2 or position('__FINOVA_INSTALLMENT' in notev)>0 then raise exception 'Exact split source required; use specialized installment lifecycle';end if;
 else arr:=jsonb_build_array(jsonb_build_object('category',p_req->>'budgetCategory','amount',trim_scale(p_amount)::text));end if;
 for linev in select value from jsonb_array_elements(arr) loop
  cat:=trim(coalesce(linev->>'category',''));v:=public.finova_manual_exact(linev->>'amount');
  if cat='' or length(cat)>140 or exists(select 1 from jsonb_array_elements(outv) z where lower(z->>'category')=lower(cat)) then raise exception 'Explicit distinct budget category required';end if;
  if policy is not null then
   if lower(cat) not in('education','unallocated review') and not exists(select 1 from jsonb_array_elements(policy->'plan'->'items') i where i->>'kind' in('monthly_living','annual_envelope') and lower(trim(i->>'label'))=lower(cat)) then raise exception 'Select an explicit active salary budget category or Unallocated Review';end if;
  else
  if not exists(select 1 from public.budgets where user_id=p_user and lower(trim(category))=lower(cat)) and not exists(select 1 from public.categories where lower(trim(name))=lower(cat)) and not exists(select 1 from public.budget_shares where shared_with_user_id=p_user and lower(trim(coalesce(category,''))) in('', 'all',lower(cat))) then raise exception 'Budget category is not registered';end if;
  end if;
  if p_role='restricted' and not exists(select 1 from public.permissions p join public.categories c on c.id=p.category_id where p.user_id=p_user and lower(trim(c.name))=lower(cat)) and not exists(select 1 from public.budget_shares where shared_with_user_id=p_user and lower(trim(coalesce(category,''))) in('', 'all',lower(cat))) then raise exception 'Restricted category denied';end if;
  sumv:=sumv+v;outv:=outv||jsonb_build_array(jsonb_build_object('category',cat,'amount',v::text));
 end loop;
 if sumv<>p_amount then raise exception 'Split allocation must exactly equal actual expense';end if;return outv;
end$$;
revoke all on function public.finova_manual_lines(jsonb,numeric,uuid,text) from public,anon,authenticated,service_role;

-- Preserve the existing approved-current-session RPC boundary. The implementations
-- remain private; the public wrappers retain the named arguments used by the FE.
do $$
declare r record;arg_list text;caller text;definition text;prefix text;volatility text;
begin
 for r in select p.oid,p.proname,p.pronargs,p.provolatile,
   pg_get_function_identity_arguments(p.oid) identity_args,
   pg_get_function_arguments(p.oid) args,pg_get_function_result(p.oid) result_type
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='public' and p.proname in('read_my_budget_period_attributions','change_my_budget_period_attribution','create_my_manual_ledger_event_with_budget_period')
 loop
   if not has_function_privilege('authenticated',r.oid,'execute') or has_function_privilege('anon',r.oid,'execute') or has_function_privilege('service_role',r.oid,'execute') then raise exception 'Unexpected new RPC privilege scope';end if;
   select coalesce(string_agg('$'||i,',' order by i),'') into arg_list from generate_series(1,r.pronargs) i;
   caller:='begin perform finova_security.assert_approved_rpc_caller(); return '||format('finova_security.%I(%s)',r.proname,arg_list)||'; end';
   definition:=pg_get_functiondef(r.oid);prefix:=format('CREATE OR REPLACE FUNCTION public.%I(',r.proname);
   if left(definition,length(prefix))<>prefix then raise exception 'Unexpected RPC definition';end if;
   execute format('CREATE FUNCTION finova_security.%I(',r.proname)||substring(definition from length(prefix)+1);
   execute format('revoke all on function finova_security.%I(%s) from public,anon,authenticated,service_role',r.proname,r.identity_args);
   volatility:=case when r.provolatile='s' then 'stable' else 'volatile' end;
   execute format('create or replace function public.%I(%s) returns %s language plpgsql %s security definer set search_path=%L as %L',r.proname,r.args,r.result_type,volatility,'',caller);
   execute format('revoke all on function public.%I(%s) from public,anon,authenticated,service_role',r.proname,r.identity_args);
   execute format('grant execute on function public.%I(%s) to authenticated',r.proname,r.identity_args);
   insert into finova_security.guarded_rpc_inventory(original_signature,original_schema,original_name,result_type,input_arguments,was_service_executable)
    values(format('public.%I(%s)',r.proname,r.identity_args),'public',r.proname,r.result_type,r.args,false);
 end loop;
 if (select count(*) from finova_security.guarded_rpc_inventory where original_name in ('read_my_budget_period_attributions','change_my_budget_period_attribution','create_my_manual_ledger_event_with_budget_period'))<>3 then raise exception 'Missing guarded budget-period RPC';end if;
end$$;
notify pgrst,'reload schema';

commit;
