-- TEST ONLY until the whole workflow phase has been approved and deployed.
-- Stage an owner's explicitly reviewed private prospective fiscal plan through
-- the application. No ledger, account, budget-enforcement or cash update.
begin;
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
commit;
