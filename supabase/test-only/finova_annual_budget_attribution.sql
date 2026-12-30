-- TEST ONLY. Owner-approved prior-year budget allocation; original ledger date,
-- cash balance and source movement are immutable here. No new transaction.
begin;
create table public.finova_annual_budget_attributions(
 transaction_id uuid primary key references public.transactions(id),user_id uuid not null references auth.users(id),target_budget_id uuid not null references public.budgets(id),
 actual_date date not null,actual_fiscal_year int not null,target_fiscal_year int not null,
 source_category text not null,target_category text not null,amount_minor numeric not null check(amount_minor>0 and trunc(amount_minor)=amount_minor),
 row_proof text not null,target_proof text not null,state text not null check(state in ('active','reversed')),revision int not null,
 updated_at timestamptz not null default clock_timestamp(),reason text not null,
 check(target_fiscal_year=actual_fiscal_year-1)
);
create table public.finova_annual_budget_attribution_events(
 id uuid primary key default gen_random_uuid(),transaction_id uuid not null references public.transactions(id),user_id uuid not null references auth.users(id),
 revision int not null,action text not null check(action in ('allocate','reverse')),event_at timestamptz not null default clock_timestamp(),evidence jsonb not null,
 unique(transaction_id,revision)
);
alter table public.finova_annual_budget_attributions enable row level security;
alter table public.finova_annual_budget_attribution_events enable row level security;
revoke all on public.finova_annual_budget_attributions,public.finova_annual_budget_attribution_events from public,anon,authenticated,service_role;
create function public.read_my_annual_budget_attributions() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not public.finova_job_owner(u) then raise exception 'Approved owner only';end if;
 return jsonb_build_object('allocations',coalesce((select jsonb_agg(to_jsonb(a)-'user_id'-'row_proof'-'target_proof' order by a.actual_date desc) from public.finova_annual_budget_attributions a where a.user_id=u),'[]'::jsonb),'events',coalesce((select jsonb_agg(to_jsonb(e)-'user_id' order by e.event_at desc) from public.finova_annual_budget_attribution_events e where e.user_id=u),'[]'::jsonb));
end$$;
create function public.change_my_annual_budget_attribution(p_transaction uuid,p_budget uuid,p_date date,p_minor numeric,p_revision int,p_action text,p_reason text,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();d int;fy int;t public.transactions;b public.budgets;a public.finova_annual_budget_attributions;category_n text;event_n jsonb;next_rev int;target_bounds record;target_year int;state_n text;
begin
 if u is null or not public.finova_job_owner(u) or p_confirmed is distinct from true then raise exception 'Approved owner and explicit allocation review required';end if;
 if p_action not in('allocate','reverse') or p_revision is null or p_revision<0 or p_date is null or p_minor is null or p_minor<=0 or trunc(p_minor)<>p_minor or length(coalesce(trim(p_reason),''))<5 or length(p_reason)>500 then raise exception 'Exact amount, date, revision and reason required';end if;
 lock table public.transactions,public.investment_transactions,public.settings,public.budgets in share row exclusive mode;
 select month_start_day into d from public.settings where user_id=u;if d is null then raise exception 'Saved fiscal calendar required';end if;
 select * into t from public.transactions where id=p_transaction and user_id=u and date::date=p_date and lower(status::text)='approved' and lower(type)='expense' and amount*100=-p_minor;
 if not found or coalesce(to_jsonb(t)->>'currency','SAR')<>'SAR' or position('__FINOVA_SPLITS__' in coalesce(t.note,''))>0 or not exists(select 1 from public.accounts x where x.id=t."accountId" and x.user_id=u and x.currency='SAR' and coalesce(lower(trim(x.owner)),'') in ('','null','undefined')) then raise exception 'Exact personal approved unsplit native expense required';end if;
 if exists(select 1 from public.budget_shared_transactions x where x.source_transaction_id=t.id) then raise exception 'Shared budget allocation requires separate reviewed authority';end if;
 if nullif(trim(to_jsonb(t)->>'budget_category'),'') is not null and nullif(trim(to_jsonb(t)->>'budgetCategory'),'') is not null and lower(trim(to_jsonb(t)->>'budget_category'))<>lower(trim(to_jsonb(t)->>'budgetCategory')) then raise exception 'Conflicting source budget category';end if;
 category_n:=coalesce(nullif(trim(to_jsonb(t)->>'budget_category'),''),nullif(trim(to_jsonb(t)->>'budgetCategory'),''),nullif(trim(t.category),''));
 if category_n is null or lower(trim(t.category))~'transfer|refund|reimbursement|opening balance|reconciliation|third.party|reward|classification held|debt payment' then raise exception 'Ordinary categorized expense required';end if;
 fy:=extract(year from p_date)::int+case when d>1 and extract(month from p_date)=12 and extract(day from p_date)>=d then 1 else 0 end;
 target_year:=fy-1;
 select * into target_bounds from public.finova_close_bounds(target_year,'year',1,d);
 if exists(select 1 from public.finova_fiscal_closes c where c.user_id=u and c.state='closed' and (p_date between c.starts_on and c.ends_on or (c.period_kind='year' and c.fiscal_year=target_year))) then raise exception 'Reopen affected closed period before changing annual allocation';end if;
 select * into a from public.finova_annual_budget_attributions where transaction_id=p_transaction and user_id=u for update;
 if coalesce(a.revision,0)<>p_revision then raise exception 'Allocation changed; reload';end if;
 if p_action='allocate' then
  if a.state='active' then raise exception 'Expense already has a prior-year allocation';end if;
  select * into b from public.budgets where id=p_budget and user_id=u and year=target_year and lower(period::text)='yearly' and "limit">=0;
  if not found or exists(select 1 from public.budgets x where x.user_id=u and x.year=b.year and lower(period::text)='yearly' and lower(trim(x.category))=lower(trim(b.category)) and x."limit"<>b."limit") then raise exception 'Exact approved prior-year annual envelope required';end if;
  state_n:='active';
 else
  if a.state is distinct from 'active' or a.target_budget_id<>p_budget or a.row_proof<>md5(to_jsonb(t)::text) then raise exception 'Existing exact active allocation required';end if;
  select * into b from public.budgets where id=a.target_budget_id and user_id=u;if not found then raise exception 'Original annual budget unavailable';end if;
  state_n:='reversed';
 end if;
 next_rev:=coalesce(a.revision,0)+1;
 event_n:=jsonb_build_object('actual_date',p_date,'actual_fiscal_year',fy,'target_fiscal_year',target_year,'source_category',category_n,'target_category',b.category,'amount_minor',p_minor::text,'reason',trim(p_reason),'financial_posting',false);
 insert into public.finova_annual_budget_attributions values(p_transaction,u,b.id,p_date,fy,target_year,category_n,b.category,p_minor,md5(to_jsonb(t)::text),md5(to_jsonb(b)::text),state_n,next_rev,clock_timestamp(),trim(p_reason))
 on conflict(transaction_id) do update set target_budget_id=excluded.target_budget_id,actual_date=excluded.actual_date,actual_fiscal_year=excluded.actual_fiscal_year,target_fiscal_year=excluded.target_fiscal_year,source_category=excluded.source_category,target_category=excluded.target_category,amount_minor=excluded.amount_minor,row_proof=excluded.row_proof,target_proof=excluded.target_proof,state=excluded.state,revision=excluded.revision,updated_at=excluded.updated_at,reason=excluded.reason;
 insert into public.finova_annual_budget_attribution_events(transaction_id,user_id,revision,action,evidence) values(p_transaction,u,next_rev,p_action,event_n);
 return event_n||jsonb_build_object('state',state_n,'revision',next_rev,'transaction_id',p_transaction);
end$$;
-- A source correction must first reverse its budget allocation explicitly.
create function public.finova_guard_attributed_expense() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.finova_annual_budget_attributions a where a.transaction_id=old.id and a.state='active') then raise exception 'Reverse recorded annual budget allocation before correcting the source expense';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create trigger finova_annual_budget_attribution_guard before update or delete on public.transactions for each row execute function public.finova_guard_attributed_expense();
revoke all on function public.read_my_annual_budget_attributions(),public.change_my_annual_budget_attribution(uuid,uuid,date,numeric,int,text,text,boolean),public.finova_guard_attributed_expense() from public,anon,authenticated,service_role;
grant execute on function public.read_my_annual_budget_attributions(),public.change_my_annual_budget_attribution(uuid,uuid,date,numeric,int,text,text,boolean) to authenticated;
create or replace function public.finova_threshold_budget_window(u uuid,lo date,hi date,banks jsonb,cards jsonb) returns jsonb language plpgsql stable security definer set search_path='' as $$declare a record;m jsonb;ids uuid[]:='{}';t record;category text;cat text;s numeric;x jsonb;split jsonb;sumlines numeric;amount numeric;spent jsonb:='{}';raw jsonb;attribution public.finova_annual_budget_attributions;allocated_out jsonb:='{}';begin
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
  if position('__FINOVA_SPLITS__' in coalesce(t.note,''))>0 then
   begin split:=trim(split_part(t.note,'__FINOVA_SPLITS__',2))::jsonb->'lines';exception when others then return public.finova_threshold_domain_result('held','invalid_split');end;
   if jsonb_typeof(split) is distinct from 'array' or jsonb_array_length(split)=0 or length(t.note)-length(replace(t.note,'__FINOVA_SPLITS__',''))<>length('__FINOVA_SPLITS__') then return public.finova_threshold_domain_result('held','invalid_split');end if;sumlines:=0;
   for x in select value from jsonb_array_elements(split) loop cat:=lower(trim(coalesce(x->>'category','')));amount:=public.finova_threshold_amount(x->>'amount');if cat='' or amount is null or amount<0 or trunc(amount*100)<>amount*100 or coalesce(x->>'currency','SAR')<>'SAR' then return public.finova_threshold_domain_result('held','invalid_split');end if;sumlines:=sumlines+amount;spent:=spent||jsonb_build_object(cat,(coalesce((spent->>cat)::numeric,0)+amount*100)::text);end loop;if sumlines<>-t.amount then return public.finova_threshold_domain_result('held','unallocated_split');end if;
  else cat:=lower(trim(coalesce(nullif(trim(raw->>'budget_category'),''),nullif(trim(raw->>'budgetCategory'),''),nullif(category,''),'')));if cat='' then return public.finova_threshold_domain_result('held','unclassified_spend');end if;spent:=spent||jsonb_build_object(cat,(coalesce((spent->>cat)::numeric,0)-t.amount*100)::text);end if;
 end loop;return jsonb_build_object('status','verified','reason','native_sar_gross_approved_source','spend_minor',spent,'owner_allocated_to_prior_fiscal_year_minor',allocated_out);end$$;
commit;
