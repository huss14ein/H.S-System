-- Schema-only Phase 3 coordinated release; no owner financial records or seeds.
begin;
do $$begin
 if (select md5(prosrc) from pg_catalog.pg_proc where oid='public.finova_salary_active_budget_scope(uuid,date)'::regprocedure) is distinct from '3fd3bb82bcec793305123c71dad9cdd9'
 or (select md5(prosrc) from pg_catalog.pg_proc where oid='public.finova_threshold_budget_window(uuid,date,date,jsonb,jsonb)'::regprocedure) is distinct from '03b0478074e45ea1a241e3693df16869' then raise exception 'Phase 3 base financial scope differs; abort migration';end if;
end$$;
-- finova_salary_budget_plan_stage
create function public.stage_my_salary_budget_plan_review(p_plan jsonb,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid(); yr int; day_n int; item jsonb; due jsonb; old_plan jsonb;
 keys text[]:='{}'; labels text[]:='{}'; k text; label_n text; kind_n text;
 amount_n numeric; due_total numeric; duedates text[]; dd date; bounds record; digest_n text;
begin
 if u is null or not public.finova_job_owner(u) or p_confirmed is distinct from true then raise exception 'Approved owner and explicit review required';end if;
 if jsonb_typeof(p_plan) is distinct from 'object' or octet_length(p_plan::text)>65536
 or coalesce(p_plan->>'year','')!~'^[0-9]{4}$' or coalesce(p_plan->>'monthStartDay','')!~'^(?:[1-9]|[12][0-9]|3[01])$'
 or jsonb_typeof(p_plan->'salaryMinor') is distinct from 'number' or coalesce(p_plan->>'salaryMinor','')!~'^[0-9]{1,15}$'
 or jsonb_typeof(p_plan->'salaryProvisional') is distinct from 'boolean'
 or jsonb_typeof(p_plan->'planningSarPerUsdHundredths') is distinct from 'number' or coalesce(p_plan->>'planningSarPerUsdHundredths','')!~'^[1-9][0-9]{0,14}$'
 or jsonb_typeof(p_plan->'items') is distinct from 'array' or jsonb_typeof(p_plan->'investments') is distinct from 'array'
 then raise exception 'Invalid exact plan input';end if;
 yr:=(p_plan->>'year')::int;day_n:=(p_plan->>'monthStartDay')::int;
 if yr not between 1900 and 9998 or jsonb_array_length(p_plan->'items') not between 1 and 100 or jsonb_array_length(p_plan->'investments')>50 then raise exception 'Invalid fiscal year or plan size';end if;
 if not exists(select 1 from public.settings s where s.user_id=u and s.month_start_day=day_n) then raise exception 'Plan day must match saved financial calendar';end if;
 select * into bounds from public.finova_salary_plan_bounds(yr,day_n);
 for item in select value from jsonb_array_elements(p_plan->'items') loop
  k:=lower(trim(coalesce(item->>'key','')));label_n:=lower(trim(coalesce(item->>'label','')));kind_n:=item->>'kind';
  if length(k) not between 1 and 140 or length(label_n) not between 1 and 140 or k=any(keys) or label_n=any(labels)
   or kind_n is null or kind_n not in('monthly_living','annual_envelope','protected_savings','retirement','emergency_reserve')
   or jsonb_typeof(item->'minor') is distinct from 'number' or coalesce(item->>'minor','')!~'^[0-9]{1,15}$'
   or (item?'provisional' and jsonb_typeof(item->'provisional') is distinct from 'boolean') then raise exception 'Invalid or duplicate plan envelope';end if;
  keys:=array_append(keys,k);labels:=array_append(labels,label_n);
  amount_n:=(item->>'minor')::numeric;due_total:=0;duedates:='{}';
  if item?'dues' then
   if kind_n<>'annual_envelope' or jsonb_typeof(item->'dues') is distinct from 'array' or jsonb_array_length(item->'dues')>36 then raise exception 'Invalid commitments';end if;
   for due in select value from jsonb_array_elements(item->'dues') loop
    if coalesce(due->>'date','')!~'^\d{4}-\d{2}-\d{2}$' or coalesce(due->>'basis','') not in('planning_checkpoint','owner_readiness','confirmed_due')
    or jsonb_typeof(due->'minor') is distinct from 'number' or coalesce(due->>'minor','')!~'^[0-9]{1,15}$' then raise exception 'Invalid commitment evidence';end if;
    dd:=(due->>'date')::date;
    if dd::text<>due->>'date' or dd<bounds.start_date or dd>bounds.end_date or dd::text=any(duedates) then raise exception 'Commitment outside fiscal year or duplicate';end if;
    duedates:=array_append(duedates,dd::text);due_total:=due_total+(due->>'minor')::numeric;
   end loop;
   if due_total>amount_n then raise exception 'Commitments exceed annual cap';end if;
  end if;
 end loop;
 for item in select value from jsonb_array_elements(p_plan->'investments') loop
  k:=lower(trim(coalesce(item->>'key','')));label_n:=trim(coalesce(item->>'label',''));
  if length(k) not between 1 and 140 or length(label_n) not between 1 and 140 or k=any(keys)
   or jsonb_typeof(item->'minorUsd') is distinct from 'number' or coalesce(item->>'minorUsd','')!~'^[0-9]{1,15}$' then raise exception 'Invalid investment planning input';end if;
  keys:=array_append(keys,k);
 end loop;
 if p_plan?'referenceCash' then
  item:=p_plan->'referenceCash';
  if jsonb_typeof(item) is distinct from 'object' or jsonb_typeof(item->'minor') is distinct from 'number'
   or coalesce(item->>'minor','')!~'^[0-9]{1,15}$' or coalesce(item->>'asOf','')!~'^\d{4}-\d{2}-\d{2}$'
   or item->>'basis' is distinct from 'owner_accepted_recorded_balance' or item->'unpostedMovements' is distinct from 'true'::jsonb then raise exception 'Invalid planning reference; not actual cash';end if;
  dd:=(item->>'asOf')::date;if dd::text<>item->>'asOf' then raise exception 'Invalid planning reference date';end if;
 end if;
 perform pg_advisory_xact_lock(hashtext(u::text));
 digest_n:=public.finova_salary_plan_digest(p_plan);
 select plan into old_plan from public.finova_salary_budget_plan_review where user_id=u and fiscal_year=yr for update;
 if found then
  if public.finova_salary_plan_digest(old_plan)<>digest_n then raise exception 'A different reviewed plan exists; controlled revision required';end if;
  return jsonb_build_object('ok',true,'already',true,'plan_digest',digest_n,'new_cash_posting',false,'effective_from',bounds.start_date,'effective_through',bounds.end_date);
 end if;
 insert into public.finova_salary_budget_plan_review(user_id,fiscal_year,plan) values(u,yr,p_plan);
 return jsonb_build_object('ok',true,'already',false,'plan_digest',digest_n,'new_cash_posting',false,'effective_from',bounds.start_date,'effective_through',bounds.end_date);
end $$;
revoke all on function public.stage_my_salary_budget_plan_review(jsonb,boolean) from public,anon,authenticated,service_role;
grant execute on function public.stage_my_salary_budget_plan_review(jsonb,boolean) to authenticated;

-- finova_fiscal_period_closing
create table public.finova_fiscal_closes (
 user_id uuid not null references auth.users(id), fiscal_year int not null, period_kind text not null check(period_kind in ('month','quarter','year')),
 period_no int not null, month_start_day int not null check(month_start_day between 1 and 31),
 starts_on date not null, ends_on date not null check(ends_on>=starts_on),
 state text not null check(state in ('closed','reopened')), revision int not null check(revision>0),
 updated_at timestamptz not null default clock_timestamp(), evidence jsonb not null,
 primary key(user_id,fiscal_year,period_kind,period_no)
);
create table public.finova_fiscal_close_events (
 id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id), fiscal_year int not null,
 period_kind text not null, period_no int not null, revision int not null, action text not null check(action in ('close','reopen')),
 event_at timestamptz not null default clock_timestamp(), evidence jsonb not null,
 unique(user_id,fiscal_year,period_kind,period_no,revision)
);
alter table public.finova_fiscal_closes enable row level security;
alter table public.finova_fiscal_close_events enable row level security;
revoke all on public.finova_fiscal_closes,public.finova_fiscal_close_events from public,anon,authenticated,service_role;
create function public.finova_close_bounds(y int,k text,n int,d int) returns table(starts_on date,ends_on date)
language plpgsql immutable set search_path='' as $$
declare base date;offset_n int;span_n int;m date;next_m date;
begin
 if y not between 1901 and 9998 or d not between 1 and 31 or not (
 (k='month' and n between 1 and 12) or (k='quarter' and n between 1 and 4) or (k='year' and n=1)) then raise exception 'Invalid fiscal period';end if;
 base:=case when d=1 then make_date(y,1,1) else make_date(y-1,12,1) end;
 offset_n:=case k when 'month' then n-1 when 'quarter' then (n-1)*3 else 0 end;
 span_n:=case k when 'month' then 1 when 'quarter' then 3 else 12 end;
 m:=(base+make_interval(months=>offset_n))::date;next_m:=(m+make_interval(months=>span_n))::date;
 starts_on:=m+least(d-1,extract(day from (m+interval '1 month' - interval '1 day'))::int-1);
 ends_on:=next_m+least(d-1,extract(day from (next_m+interval '1 month' - interval '1 day'))::int-1)-1;return next;
end$$;
create function public.read_my_fiscal_closes() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();
begin
 if u is null or not public.finova_job_owner(u) then raise exception 'Approved owner only';end if;
 return jsonb_build_object('periods',coalesce((select jsonb_agg(to_jsonb(p)-'user_id' order by p.starts_on,p.period_kind) from public.finova_fiscal_closes p where p.user_id=u),'[]'::jsonb),'events',coalesce((select jsonb_agg(to_jsonb(e)-'user_id' order by e.event_at desc) from public.finova_fiscal_close_events e where e.user_id=u),'[]'::jsonb));
end$$;
create function public.change_my_fiscal_close(y int,k text,n int,action_n text,expected_revision int,confirmed boolean,source_reference text,reason_n text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();d int;b record;p public.finova_fiscal_closes;ev jsonb;rev int;month_count int;pending_count int;next_status text;
begin
 if u is null or not public.finova_job_owner(u) or confirmed is distinct from true then raise exception 'Approved owner and explicit confirmation required';end if;
 if action_n not in ('close','reopen') or expected_revision is null or expected_revision<0 or coalesce(length(trim(reason_n)),0)<5 or length(reason_n)>500 or length(coalesce(source_reference,''))>500 then raise exception 'Action, revision and documented reason required';end if;
 -- Serialize against economic ledger writes (both including their existing table locks).
 lock table public.transactions,public.investment_transactions,public.settings in share row exclusive mode;
 perform pg_advisory_xact_lock(hashtextextended('fiscal-close:'||u::text,0));
 select month_start_day into d from public.settings where user_id=u;
 if d is null then raise exception 'Confirmed financial calendar required';end if;
 select * into b from public.finova_close_bounds(y,k,n,d);
 select * into p from public.finova_fiscal_closes where user_id=u and fiscal_year=y and period_kind=k and period_no=n for update;
 if coalesce(p.revision,0)<>expected_revision then raise exception 'Period state changed; reload before retry';end if;
 if p.revision is not null and (p.starts_on<>b.starts_on or p.ends_on<>b.ends_on or p.month_start_day<>d) then raise exception 'Historical calendar differs; preserve prior dates';end if;
 if action_n='close' then
  if p.state='closed' or b.ends_on>=timezone('Asia/Riyadh',clock_timestamp())::date or coalesce(length(trim(source_reference)),0)<5 then raise exception 'Completed open period and source review reference required';end if;
  -- Refuse to certify unresolved ledger approval states. Rejected rows are history, not actuals.
  select count(*) into pending_count from public.transactions t where t.user_id=u and t.date::date between b.starts_on and b.ends_on and lower(coalesce(t.status::text,'')) not in ('approved','rejected');
  if pending_count>0 then raise exception 'Pending ledger approvals must be resolved before close';end if;
  if k<>'month' then
   select count(*) into month_count from public.finova_fiscal_closes x where x.user_id=u and x.fiscal_year=y and x.period_kind='month' and x.state='closed' and x.month_start_day=d and x.starts_on>=b.starts_on and x.ends_on<=b.ends_on;
   if month_count<>(case when k='quarter' then 3 else 12 end) then raise exception 'All constituent months must be closed first';end if;
  end if;
  ev:=jsonb_build_object('source_reference',trim(source_reference),'reason',trim(reason_n),'basis','owner-attested reviewed period; no independent statement verification asserted','cash_rows',(select count(*) from public.transactions t where t.user_id=u and t.date::date between b.starts_on and b.ends_on and lower(t.status::text)='approved'),'investment_rows',(select count(*) from public.investment_transactions t where t.user_id=u and t.date::date between b.starts_on and b.ends_on),'starts_on',b.starts_on,'ends_on',b.ends_on);
  next_status:='closed';
 else
  if p.state is distinct from 'closed' then raise exception 'Only a closed period can be reopened';end if;
  if exists(select 1 from public.finova_fiscal_closes x where x.user_id=u and x.state='closed' and x.starts_on<=b.starts_on and x.ends_on>=b.ends_on and ((k='month' and x.period_kind in ('quarter','year')) or (k='quarter' and x.period_kind='year'))) then raise exception 'Reopen containing fiscal period first';end if;
  ev:=jsonb_build_object('reason',trim(reason_n),'prior_close',p.evidence,'starts_on',b.starts_on,'ends_on',b.ends_on);
  next_status:='reopened';
 end if;
 rev:=coalesce(p.revision,0)+1;
 insert into public.finova_fiscal_closes(user_id,fiscal_year,period_kind,period_no,month_start_day,starts_on,ends_on,state,revision,evidence)
 values(u,y,k,n,d,b.starts_on,b.ends_on,next_status,rev,ev)
 on conflict(user_id,fiscal_year,period_kind,period_no) do update set state=excluded.state,revision=excluded.revision,evidence=excluded.evidence,updated_at=clock_timestamp();
 insert into public.finova_fiscal_close_events(user_id,fiscal_year,period_kind,period_no,revision,action,evidence) values(u,y,k,n,rev,action_n,ev);
 return jsonb_build_object('status',next_status,'revision',rev,'starts_on',b.starts_on,'ends_on',b.ends_on,'financial_posting',false);
end$$;
-- Covers insert, edit (old AND new date/owner) and delete on both economic ledgers,
-- including existing RPCs, not only the UI. Legacy locks remain independent.
create function public.finova_guard_closed_ledger() returns trigger language plpgsql security definer set search_path='' as $$
declare r jsonb;u uuid;dt date;
begin
 for r in select value from jsonb_array_elements(case tg_op when 'INSERT' then jsonb_build_array(to_jsonb(new)) when 'DELETE' then jsonb_build_array(to_jsonb(old)) else jsonb_build_array(to_jsonb(old),to_jsonb(new)) end) loop
  u:=(r->>'user_id')::uuid;dt:=(r->>'date')::date;
  if u is not null and dt is not null and exists(select 1 from public.finova_fiscal_closes x where x.user_id=u and x.state='closed' and dt between x.starts_on and x.ends_on) then raise exception 'Fiscal period closed; formally reopen before correction';end if;
 end loop;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create trigger finova_fiscal_guard before insert or update or delete on public.transactions for each row execute function public.finova_guard_closed_ledger();
create trigger finova_fiscal_guard before insert or update or delete on public.investment_transactions for each row execute function public.finova_guard_closed_ledger();
-- Prevent calendar remapping of established fiscal periods (policy changes require reviewed migration).
create function public.finova_guard_fiscal_calendar() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if (tg_op='DELETE' or new.month_start_day is distinct from old.month_start_day or new.user_id is distinct from old.user_id) and exists(select 1 from public.finova_fiscal_closes p where p.user_id=old.user_id) then raise exception 'Fiscal history exists; reviewed calendar change required';end if;
 if tg_op='DELETE' then return old;end if;return new;
end$$;
create trigger finova_fiscal_calendar_guard before update or delete on public.settings for each row execute function public.finova_guard_fiscal_calendar();
revoke all on function public.finova_close_bounds(int,text,int,int),public.finova_guard_closed_ledger(),public.finova_guard_fiscal_calendar(),public.read_my_fiscal_closes(),public.change_my_fiscal_close(int,text,int,text,int,boolean,text,text) from public,anon,authenticated,service_role;
grant execute on function public.read_my_fiscal_closes(),public.change_my_fiscal_close(int,text,int,text,int,boolean,text,text) to authenticated;

-- finova_annual_budget_attribution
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

-- finova_salary_purchase_decision_evidence
create or replace function public.finova_salary_active_budget_scope(u uuid,d date) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare p jsonb;settings jsonb;n int;mo date;yr date;ye date;month_end date;item jsonb;rows_ jsonb:='[]';bk jsonb;cards jsonb;mw jsonb;yw jsonb;
 held text;actual numeric;cap bigint;per text;label text;cat text;lo date;th numeric;unknown_categories text[];
begin
 if u is distinct from auth.uid() or not public.finova_job_owner(u) then raise exception 'Owner-only active plan scope';end if;
 p:=public.finova_salary_plan_for_date(u,d);
 if p is null then return jsonb_build_object('status','no_active_plan','rows','[]'::jsonb);end if;
 if p->'valid' is distinct from 'true'::jsonb then return jsonb_build_object('status','held','reason','active_plan_source_changed','rows','[]'::jsonb);end if;
 n:=(p->'plan'->>'monthStartDay')::int;yr:=(p->>'start')::date;ye:=(p->>'end')::date;
 mo:=public.finova_threshold_month_start(d,n);if d<mo then mo:=public.finova_threshold_month_start((date_trunc('month',d)-interval '1 month')::date,n);end if;
 month_end:=public.finova_threshold_month_start((date_trunc('month',mo)+interval '1 month')::date,n)-1;
 select to_jsonb(x) into settings from public.settings x where x.user_id=u;
 if d>timezone('Asia/Riyadh',now())::date then held:='future_period';
 elsif coalesce(settings->>'month_start_day','')<>n::text then held:='financial_month_preference_conflict';
 elsif exists(select 1 from public.budget_shares x where x.owner_user_id=u or x.shared_with_user_id=u) or exists(select 1 from public.budget_shared_transactions x where x.owner_user_id=u or x.contributor_user_id=u) then held:='shared_budget_scope_unverified';
 else
  begin
   bk:=public.read_my_complete_bank_economic_reconciliations();cards:=public.read_my_recovered_card_issuer_ledgers();
   mw:=public.finova_threshold_budget_window(u,mo,d,bk,cards);yw:=case when yr=mo then mw else public.finova_threshold_budget_window(u,yr,d,bk,cards) end;
   if mw->>'status' is distinct from 'verified' or yw->>'status' is distinct from 'verified' then held:=coalesce(case when mw->>'status' is distinct from 'verified' then mw->>'reason' else yw->>'reason' end,'source_coverage_unverified');end if;
   if held is null then
    select array_agg(k order by k) into unknown_categories from jsonb_object_keys(yw->'spend_minor') k where k<>'education' and not exists(select 1 from jsonb_array_elements(p->'plan'->'items') i where i->>'kind' in('monthly_living','annual_envelope') and lower(trim(i->>'label'))=k);
    if cardinality(unknown_categories)>0 then held:='active_plan_unmapped_expense_categories';end if;
   end if;
  exception when others then held:='source_read_unavailable';end;
 end if;
 for item in select value from jsonb_array_elements(p->'plan'->'items') loop
  if item->>'kind' not in('monthly_living','annual_envelope') then continue;end if;
  label:=item->>'label';cat:=lower(trim(label));cap:=(item->>'minor')::bigint;
  per:=case when item->>'kind'='annual_envelope' then 'yearly' else 'monthly' end;
  lo:=case when per='yearly' then yr else mo end;
  actual:=null;if held is null then actual:=coalesce(((case when per='yearly' then yw else mw end)->'spend_minor'->>cat)::numeric,0);end if;
  rows_:=rows_||jsonb_build_array(jsonb_build_object('category',label,'period',per,'limit_minor',cap::text,'spent_minor',trim_scale(actual)::text,'year_spent_minor',case when held is null then trim_scale(coalesce((yw->'spend_minor'->>cat)::numeric,0))::text else null end,'remaining_minor',case when actual is null then null else trim_scale(cap-actual)::text end,'period_start',lo,'period_end',case when per='yearly' then ye else month_end end,'source_asof',d,'scope','salary-plan:'||(p->>'digest')||':'||cat||':'||lo::text));
 end loop;
 return jsonb_build_object('status',case when held is null then 'verified' else 'held' end,'reason',coalesce(held,'source_verified'),'financial_year',p->'plan'->'year','year_start',yr,'year_end',ye,'month_start',mo,'month_end',month_end,'source_asof',d,'rows',rows_,'available_cash_minor',null,'prior_year_budget_allocations_minor',case when held is null then coalesce(yw->'owner_allocated_to_prior_fiscal_year_minor','{}'::jsonb) else null end,'unmapped_expense_categories',coalesce(to_jsonb(unknown_categories),'[]'::jsonb),'education_gross_year_minor',case when held is null then trim_scale(coalesce((yw->'spend_minor'->>'education')::numeric,0))::text else null end,'education_gross_month_minor',case when held is null then trim_scale(coalesce((mw->'spend_minor'->>'education')::numeric,0))::text else null end);
end$$;
commit;
