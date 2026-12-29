-- TEST ONLY. Explicit prospective plan activation in isolated UAT.
-- Does not modify booked budget rows, transactions, balances, or investment transfers.
begin;
create table public.finova_salary_budget_plan_activation(
 user_id uuid not null references auth.users(id), fiscal_year int not null,
 plan_digest text not null check(plan_digest~'^[a-f0-9]{64}$'),
 effective_from date not null,effective_through date not null,
 activated_at timestamptz not null default now(),primary key(user_id,fiscal_year),
 foreign key(user_id,fiscal_year) references public.finova_salary_budget_plan_review(user_id,fiscal_year),
 check(effective_from<=effective_through)
);
alter table public.finova_salary_budget_plan_activation enable row level security;
revoke all on public.finova_salary_budget_plan_activation from public,anon,authenticated,service_role;
create function public.finova_salary_plan_bounds(p_year int,p_day int) returns table(start_date date,end_date date)
language sql immutable set search_path='' as $$
 select public.finova_threshold_month_start(case when p_day=1 then make_date(p_year,1,1) else make_date(p_year-1,12,1) end,p_day),
 public.finova_threshold_month_start(case when p_day=1 then make_date(p_year+1,1,1) else make_date(p_year,12,1) end,p_day)-1
$$;
create function public.finova_salary_plan_digest(p_plan jsonb) returns text
language sql immutable set search_path='' as $$select encode(sha256(convert_to(p_plan::text,'UTF8')),'hex')$$;
create function public.finova_salary_plan_for_date(u uuid,d date) returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('plan',r.plan,'digest',a.plan_digest,'start',a.effective_from,'end',a.effective_through,'valid',a.plan_digest=public.finova_salary_plan_digest(r.plan))
 from public.finova_salary_budget_plan_activation a join public.finova_salary_budget_plan_review r using(user_id,fiscal_year)
 where a.user_id=u and d between a.effective_from and a.effective_through

$$;
-- The dated plan's labels are authoritative for new owner expense mapping. The
-- original source category remains separate; do not relabel historical rows.
create function public.read_my_salary_budget_category_policy(p_date date) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;labels jsonb;
begin
 if not public.finova_job_owner(u) or p_date is null then raise exception 'Approved owner and exact date required';end if;
 p:=public.finova_salary_plan_for_date(u,p_date);
 if p is null then return jsonb_build_object('status','no_active_plan','categories','[]'::jsonb);end if;
 if p->'valid' is distinct from 'true'::jsonb then return jsonb_build_object('status','held','reason','active_plan_source_changed','categories','[]'::jsonb);end if;
 select coalesce(jsonb_agg(i->>'label' order by i->>'label'),'[]'::jsonb) into labels from jsonb_array_elements(p->'plan'->'items') i where i->>'kind' in('monthly_living','annual_envelope');
 -- Explicit uncapped education reimbursement and an unresolved factual expense
 -- remain visible; the latter holds budget totals instead of becoming zero.
 return jsonb_build_object('status','active_policy','categories',labels||jsonb_build_array('Education','Unallocated Review'),'financial_year',p->'plan'->'year');
end$$;
revoke all on function public.read_my_salary_budget_category_policy(date) from public,anon,authenticated,service_role;
grant execute on function public.read_my_salary_budget_category_policy(date) to authenticated;
-- Existing manual and source intake paths share dated category validation.
create or replace function public.finova_manual_lines(p_req jsonb,p_amount numeric,p_user uuid,p_role text) returns jsonb language plpgsql stable security definer set search_path='' as $$declare arr jsonb;linev jsonb;cat text;v numeric;sumv numeric:=0;outv jsonb:='[]';notev text:=coalesce(p_req->>'note','');policy jsonb;begin
 if p_role='admin' and nullif(p_req->>'date','') is not null then policy:=public.finova_salary_plan_for_date(p_user,(p_req->>'date')::date);end if;
 if policy is not null and policy->'valid' is distinct from 'true'::jsonb then raise exception 'Active salary budget category policy revision held';end if;
 if position('__FINOVA_SPLITS__' in notev)>0 then arr:=(trim(split_part(notev,'__FINOVA_SPLITS__',2))::jsonb)->'lines';if jsonb_typeof(arr)<>'array' or jsonb_array_length(arr)<2 or position('__FINOVA_INSTALLMENT' in notev)>0 then raise exception 'Exact split source required; use specialized installment lifecycle';end if;
 else arr:=jsonb_build_array(jsonb_build_object('category',p_req->>'budgetCategory','amount',p_amount::text));end if;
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
create function public.activate_my_salary_budget_plan_review(p_year int,p_digest text,p_confirmed boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;bounds record;old public.finova_salary_budget_plan_activation%rowtype;
 n int;item jsonb;people jsonb;keys text[]:='{}';k text;typ text;v text;
begin
 if not public.finova_job_owner(u) or p_confirmed is distinct from true or p_year not between 1900 and 9998 or p_digest is null or p_digest!~'^[a-f0-9]{64}$' then raise exception 'Exact owner-reviewed plan and confirmation required';end if;
 perform pg_advisory_xact_lock(hashtext(u::text));
 select plan into p from public.finova_salary_budget_plan_review where user_id=u and fiscal_year=p_year for update;
 if not found or public.finova_salary_plan_digest(p)<>p_digest then raise exception 'Plan digest expired or unavailable';end if;
 if p->>'monthStartDay'!~'^(?:[1-9]|[12][0-9]|3[01])$' or p->>'salaryMinor'!~'^[0-9]{1,15}$'
 or jsonb_typeof(p->'items') is distinct from 'array' or jsonb_typeof(p->'investments') is distinct from 'array'
 or jsonb_array_length(p->'items')=0 or jsonb_array_length(p->'items')>100 then raise exception 'Invalid plan schema';end if;
 n:=(p->>'monthStartDay')::int;
 for item in select value from jsonb_array_elements(p->'items') loop
  k:=lower(trim(coalesce(item->>'label','')));typ:=item->>'kind';v:=item->>'minor';
  if k='' or k=any(keys) or typ not in('monthly_living','annual_envelope','protected_savings','retirement','emergency_reserve') or v is null or v!~'^[0-9]{1,15}$' then raise exception 'Invalid or duplicate plan envelope';end if;
  keys:=array_append(keys,k);
 end loop;
 select * into bounds from public.finova_salary_plan_bounds(p_year,n);
 select * into old from public.finova_salary_budget_plan_activation where user_id=u and fiscal_year=p_year;
 if found then if old.plan_digest=p_digest then return jsonb_build_object('ok',true,'already',true,'new_cash_posting',false);end if;raise exception 'Active plan revision requires new review';end if;
 if exists(select 1 from public.finova_salary_budget_plan_activation x where x.user_id=u and x.effective_from<=bounds.end_date and x.effective_through>=bounds.start_date) then raise exception 'Overlapping active fiscal plan';end if;
 insert into public.finova_salary_budget_plan_activation values(u,p_year,p_digest,bounds.start_date,bounds.end_date,now());
 return jsonb_build_object('ok',true,'already',false,'new_cash_posting',false,'effective_from',bounds.start_date,'effective_through',bounds.end_date);
end $$;
create or replace function public.read_my_salary_budget_plan_review(p_year integer) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();result jsonb;
begin
 if not public.finova_job_owner(u) then raise exception 'Owner-only salary plan';end if;
 select jsonb_build_object('plan',p.plan,'reviewed_at',p.reviewed_at,
 'plan_digest',public.finova_salary_plan_digest(p.plan),
 'status',case when a.plan_digest=public.finova_salary_plan_digest(p.plan) then 'active_policy' when a.plan_digest is not null then 'held_revision_conflict' else 'reviewed_not_applied' end)
 into result from public.finova_salary_budget_plan_review p left join public.finova_salary_budget_plan_activation a using(user_id,fiscal_year)
 where p.user_id=u and p.fiscal_year=p_year;
 return coalesce(result,jsonb_build_object('status','not_available'));
end$$;
create function public.finova_salary_active_budget_scope(u uuid,d date) returns jsonb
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
  rows_:=rows_||jsonb_build_array(jsonb_build_object('category',label,'period',per,'limit_minor',cap::text,'spent_minor',trim_scale(actual)::text,'remaining_minor',case when actual is null then null else trim_scale(cap-actual)::text end,'period_start',lo,'period_end',case when per='yearly' then ye else month_end end,'source_asof',d,'scope','salary-plan:'||(p->>'digest')||':'||cat||':'||lo::text));
 end loop;
 return jsonb_build_object('status',case when held is null then 'verified' else 'held' end,'reason',coalesce(held,'source_verified'),'financial_year',p->'plan'->'year','year_start',yr,'year_end',ye,'month_start',mo,'month_end',month_end,'source_asof',d,'rows',rows_,'available_cash_minor',null,'unmapped_expense_categories',coalesce(to_jsonb(unknown_categories),'[]'::jsonb),'education_gross_year_minor',case when held is null then trim_scale(coalesce((yw->'spend_minor'->>'education')::numeric,0))::text else null end,'education_gross_month_minor',case when held is null then trim_scale(coalesce((mw->'spend_minor'->>'education')::numeric,0))::text else null end);
end$$;
create function public.read_my_active_salary_budget_scope(p_date date) returns jsonb
language sql stable security definer set search_path='' as $$select public.finova_salary_active_budget_scope(auth.uid(),p_date)$$;
create function public.read_my_active_salary_policy_status() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();p jsonb;d date:=timezone('Asia/Riyadh',now())::date;
begin
 if not public.finova_job_owner(u) then raise exception 'Approved owner required';end if;
 p:=public.finova_salary_plan_for_date(u,d);
 if p is null then return jsonb_build_object('status','no_active_plan');end if;
 return jsonb_build_object('status',case when p->'valid'='true'::jsonb then 'active_policy' else 'held' end,'financial_year',p->'plan'->'year');
end $$;
revoke all on function public.read_my_active_salary_policy_status() from public,anon,authenticated,service_role;
grant execute on function public.read_my_active_salary_policy_status() to authenticated;
-- Prevent legacy edits from creating a second set of caps within an active plan.
create function public.finova_salary_plan_guard_legacy_budget() returns trigger
language plpgsql security definer set search_path='' as $$
declare row_ jsonb;u uuid;y int;m int;per text;n int;lo date;hi date;a record; list_ jsonb[]:='{}';
begin
 if tg_op<>'INSERT' then list_:=array_append(list_,to_jsonb(old));end if;
 if tg_op<>'DELETE' then list_:=array_append(list_,to_jsonb(new));end if;
 foreach row_ in array list_ loop
  u:=(row_->>'user_id')::uuid;y:=(row_->>'year')::int;m:=(row_->>'month')::int;per:=lower(coalesce(row_->>'period','monthly'));
  for a in select p.plan,x.effective_from,x.effective_through from public.finova_salary_budget_plan_activation x join public.finova_salary_budget_plan_review p using(user_id,fiscal_year) where x.user_id=u loop
   n:=(a.plan->>'monthStartDay')::int;
   if per='yearly' then lo:=public.finova_threshold_month_start(make_date(y,1,1),n);hi:=public.finova_threshold_month_start(make_date(y+1,1,1),n)-1;
   else lo:=public.finova_threshold_month_start(make_date(y,m,1),n);hi:=public.finova_threshold_month_start((make_date(y,m,1)+interval '1 month')::date,n)-1;end if;
   if lo<=a.effective_through and hi>=a.effective_from then raise exception 'Active salary-cycle policy controls this legacy budget window';end if;
  end loop;
 end loop;
 if tg_op='DELETE' then return old;else return new;end if;
end $$;
create trigger finova_salary_plan_legacy_budget_guard before insert or update or delete on public.budgets for each row execute function public.finova_salary_plan_guard_legacy_budget();
revoke all on function public.finova_salary_plan_guard_legacy_budget() from public,anon,authenticated,service_role;
-- Route source threshold checks through the exact active salary-plan window, never old calendar-key caps.
alter function public.finova_threshold_budget_candidates(uuid,date) rename to finova_threshold_budget_candidates_legacy;
create function public.finova_threshold_budget_candidates(u uuid,d date) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare q jsonb;row_ jsonb;outv jsonb:='[]';th numeric;cap numeric;spent numeric;band int;
begin
 if public.finova_salary_plan_for_date(u,d) is null then return public.finova_threshold_budget_candidates_legacy(u,d);end if;
 q:=public.finova_salary_active_budget_scope(u,d);
 if q->>'status'<>'verified' then return public.finova_threshold_domain_result('held',coalesce(q->>'reason','salary_budget_scope_held'));end if;
 select budget_threshold into th from public.settings where user_id=u;
 if th is null or th<0 or th>100 then return public.finova_threshold_domain_result('held','threshold_not_verified');end if;
 for row_ in select value from jsonb_array_elements(q->'rows') loop
  cap:=(row_->>'limit_minor')::numeric;spent:=(row_->>'spent_minor')::numeric;
  if cap<=0 or spent is null then return public.finova_threshold_domain_result('held','salary_budget_cap_or_actual_held');end if;
  band:=case when spent>=cap then 2 when th>0 and spent*100>=cap*th then 1 else 0 end;
  outv:=outv||jsonb_build_array(row_||jsonb_build_object('scope',(row_->>'scope')||':'||trim_scale(th),'band',band,'kind','budget_gross','label',row_->>'category','threshold_pct',trim_scale(th)::text,'currency','SAR','source','native_sar_gross_approved_source'));
 end loop;
 return public.finova_threshold_domain_result('verified','salary_fiscal_plan_source_verified',outv);
end$$;
-- Legacy reallocation cannot edit legacy rows while an active salary plan controls the dates.
alter function public.finova_budget_reallocation_scope(uuid) rename to finova_budget_reallocation_scope_legacy;
create function public.finova_budget_reallocation_scope(u uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if u is distinct from auth.uid() or not public.finova_job_owner(u) then raise exception 'Owner-only budget reallocation';end if;
 if public.finova_salary_plan_for_date(u,timezone('Asia/Riyadh',now())::date) is not null then return jsonb_build_object('status','held','reason','active_salary_plan_legacy_reallocation_disabled','rows','[]'::jsonb);end if;
 return public.finova_budget_reallocation_scope_legacy(u);
end$$;
revoke all on function public.finova_salary_plan_bounds(int,int),public.finova_salary_plan_digest(jsonb),public.finova_salary_plan_for_date(uuid,date),public.finova_salary_active_budget_scope(uuid,date),public.finova_threshold_budget_candidates(uuid,date),public.finova_budget_reallocation_scope(uuid),public.finova_threshold_budget_candidates_legacy(uuid,date),public.finova_budget_reallocation_scope_legacy(uuid),public.activate_my_salary_budget_plan_review(int,text,boolean),public.read_my_active_salary_budget_scope(date) from public,anon,authenticated,service_role;
grant execute on function public.activate_my_salary_budget_plan_review(int,text,boolean),public.read_my_active_salary_budget_scope(date) to authenticated;
commit;
