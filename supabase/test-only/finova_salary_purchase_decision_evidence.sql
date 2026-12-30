-- TEST ONLY: extend active source-qualified scope, do not mutate financial entries.
begin;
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
