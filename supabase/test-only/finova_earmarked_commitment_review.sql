-- TEST ONLY. Source-reviewed snapshot of asset designations for planned commitments.
-- It is not an account, holding, transaction, cash transfer, or posted expense.
begin;
create table public.finova_earmarked_commitment_reviews(
 user_id uuid not null references auth.users(id),
 fiscal_year integer not null check(fiscal_year between 1900 and 9998),
 as_of date not null,
 review jsonb not null check(jsonb_typeof(review)='object'),
 source_digest text not null check(source_digest~'^[a-f0-9]{64}$'),
 reviewed_at timestamptz not null default now(),
 primary key(user_id,fiscal_year,as_of),unique(user_id,source_digest),
 check((jsonb_typeof(review->'assets')='array' and jsonb_typeof(review->'allocations')='array' and jsonb_typeof(review->'needs')='array') is true)
);
alter table public.finova_earmarked_commitment_reviews enable row level security;
revoke all on public.finova_earmarked_commitment_reviews from public,anon,authenticated,service_role;
create function public.read_my_earmarked_commitment_review(p_year int) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare r jsonb;
begin
 if not public.finova_job_owner(auth.uid()) then raise exception 'Approved owner required';end if;
 select jsonb_build_object('status','reviewed_snapshot','as_of',x.as_of,'source_digest',x.source_digest,'review',x.review,'new_cash_posting',false,'new_asset',false)
 into r from public.finova_earmarked_commitment_reviews x where x.user_id=auth.uid() and x.fiscal_year=p_year
 and x.as_of<=timezone('Asia/Riyadh',now())::date order by x.as_of desc limit 1;
 return coalesce(r,jsonb_build_object('status','not_available','new_cash_posting',false,'new_asset',false));
end $$;
revoke all on function public.read_my_earmarked_commitment_review(integer) from public,anon,authenticated,service_role;
grant execute on function public.read_my_earmarked_commitment_review(integer) to authenticated;
commit;
