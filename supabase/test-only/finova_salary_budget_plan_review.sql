-- TEST ONLY. Owner-reviewed prospective plan; read-only and separate from booked budgets,
-- balances, investment transfers, and legacy period enforcement.
begin;
create table public.finova_salary_budget_plan_review (
  user_id uuid not null references auth.users(id),
  fiscal_year integer not null check (fiscal_year between 1900 and 9998),
  plan jsonb not null check (jsonb_typeof(plan)='object'),
  reviewed_at timestamptz not null default now(),
  primary key (user_id,fiscal_year),
  check (plan->>'year'=fiscal_year::text)
);
alter table public.finova_salary_budget_plan_review enable row level security;
revoke all on public.finova_salary_budget_plan_review from public,anon,authenticated,service_role;
create function public.read_my_salary_budget_plan_review(p_year integer) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
 if auth.uid() is null or not public.finova_job_owner(auth.uid()) then raise exception 'Owner-only salary plan'; end if;
 select jsonb_build_object('plan',p.plan,'reviewed_at',p.reviewed_at,'status','reviewed_not_applied')
 into result from public.finova_salary_budget_plan_review p
 where p.user_id=auth.uid() and p.fiscal_year=p_year;
 return coalesce(result,jsonb_build_object('status','not_available'));
end $$;
revoke all on function public.read_my_salary_budget_plan_review(integer) from public,anon,service_role;
grant execute on function public.read_my_salary_budget_plan_review(integer) to authenticated;
commit;
