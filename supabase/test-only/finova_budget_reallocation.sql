-- TEST ONLY. Confirmed reallocation of existing discretionary monthly limits.
-- No bank, expense/category, savings/goal, future budget, or other user's change.
begin;
create table public.finova_budget_reallocation_audit(id uuid primary key,user_id uuid not null references auth.users(id),digest text not null,from_id uuid not null,to_id uuid not null,amount_minor bigint not null check(amount_minor>0),review jsonb not null,after_rows jsonb not null,created_at timestamptz not null default now());
alter table public.finova_budget_reallocation_audit enable row level security;
revoke all on public.finova_budget_reallocation_audit from public,anon,authenticated,service_role;
create function public.finova_budget_reallocation_immutable() returns trigger language plpgsql set search_path='' as $$begin raise exception 'Budget reallocation audit is immutable';end$$;
create trigger immutable_reallocation before update or delete on public.finova_budget_reallocation_audit for each row execute function public.finova_budget_reallocation_immutable();
create function public.finova_reallocation_protected(b jsonb) returns boolean language sql immutable set search_path='' as $$
 select coalesce(b->>'goal_id',b->>'goalId','')<>'' or coalesce(b->>'destination_account_id',b->>'destinationAccountId','')<>''
 or lower(trim(coalesce(b->>'category',''))) ~ '(saving|savings|house|housing|home|rent|mortgage|emergency|retirement|pension|investment|tuition|education|ادخار|توفير|سكن|بيت|منزل|تقاعد|استثمار|إيجار|تعليم)'
 $$;
create function public.finova_budget_reallocation_scope(u uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare d date:=timezone('Asia/Riyadh',now())::date;cfg jsonb;n int;mo date;yr date;y int;m int;end_month date;bk jsonb;cards jsonb;mw jsonb;yw jsonb;r jsonb;held text;rows_ jsonb:='[]';cat text;cap numeric;annual numeric;mc numeric;yc numeric;donor numeric;target numeric;valid_plan boolean;protected boolean;digest text;commitments boolean:=false;v jsonb;
begin
 if u is distinct from auth.uid() or not public.finova_job_owner(u) then raise exception 'Owner-only budget reallocation';end if;
 select to_jsonb(x) into cfg from public.settings x where x.user_id=u;
 if not found or coalesce(cfg->>'month_start_day','')!~'^(?:[1-9]|[12][0-9]|3[01])$' then return jsonb_build_object('status','held','reason','budget_period_unverified','rows','[]'::jsonb);end if;
 n:=(cfg->>'month_start_day')::int;mo:=public.finova_threshold_month_start(d,n);if d<mo then mo:=public.finova_threshold_month_start((date_trunc('month',d)-interval '1 month')::date,n);end if;
 y:=extract(year from mo)::int;m:=extract(month from mo)::int;yr:=public.finova_threshold_month_start(make_date(y,1,1),n);end_month:=public.finova_threshold_month_start((date_trunc('month',mo)+interval '1 month')::date,n)-1;
 if exists(select 1 from public.budget_shares x where x.owner_user_id=u or x.shared_with_user_id=u) or exists(select 1 from public.budget_shared_transactions x where x.owner_user_id=u or x.contributor_user_id=u) then held:='shared_budget_scope_unverified';
 elsif exists(select 1 from public.accounts a where a.user_id=u and lower(trim(coalesce(a.owner,''))) in('','null','undefined') and a.type='Cash') then held:='cash_source_coverage_unverified';
 elsif exists(select 1 from public.period_locks x where x.user_id=u and x.year_month in(to_char(mo,'YYYY-MM'),to_char(d,'YYYY-MM'),to_char(end_month,'YYYY-MM'))) then held:='period_locked';
 end if;
 if held is null then
  begin bk:=public.read_my_complete_bank_economic_reconciliations();cards:=public.read_my_recovered_card_issuer_ledgers();
   mw:=public.finova_threshold_budget_window(u,mo,d,bk,cards);yw:=case when yr=mo then mw else public.finova_threshold_budget_window(u,yr,d,bk,cards) end;
   if mw->>'status' is distinct from 'verified' or yw->>'status' is distinct from 'verified' then held:=coalesce(case when mw->>'status' is distinct from 'verified' then mw->>'reason' else yw->>'reason' end,'source_coverage_unverified');end if;
  exception when others then held:='source_read_unavailable';end;
 end if;
 -- Every unassigned future recurring obligation is a hold, not spare capacity.
 if held is null then
  begin
   commitments:=exists(select 1 from public.recurring_transactions t where t.user_id=u and t.type='expense') or exists(select 1 from public.subscriptions s where s.user_id=u and lower(coalesce(to_jsonb(s)->>'status','active')) not in('cancelled','canceled','inactive','paused'));
   for v in select value from jsonb_array_elements(public.read_my_recurring_bill_month(date_trunc('month',mo)::date)) union all select value from jsonb_array_elements(public.read_my_recurring_bill_month(date_trunc('month',end_month)::date)) loop
    if v->>'state'='active' and v->>'status' is distinct from 'paid' then commitments:=true;end if;
   end loop;
  exception when others then commitments:=true;end;
 end if;
 for r in select to_jsonb(x) from public.budgets x where x.user_id=u and x.year=y and x.month=m and lower(coalesce(x.period,'monthly'))='monthly' order by lower(trim(x.category)),x.id loop
  cat:=lower(trim(r->>'category'));cap:=public.finova_threshold_amount(r->>'limit')*100;
  select count(*)=12 and count(distinct x.month)=12 and bool_and(x.month between 1 and 12 and lower(coalesce(x.period,'monthly'))='monthly' and x."limit" is not null and x."limit">=0 and x."limit"*100=trunc(x."limit"*100)),coalesce(sum(x."limit"*100),0),coalesce(bool_or(public.finova_reallocation_protected(to_jsonb(x))),false)
  into valid_plan,annual,protected from public.budgets x where x.user_id=u and x.year=y and lower(trim(x.category))=cat;
  valid_plan:=coalesce(valid_plan,false) and cap is not null and cap>=0 and cap=trunc(cap) and cat<>'';
  mc:=null;yc:=null;donor:=null;target:=null;
  if held is null then mc:=coalesce((mw->'spend_minor'->>cat)::numeric,0);yc:=coalesce((yw->'spend_minor'->>cat)::numeric,0);
   if valid_plan and not protected and lower(coalesce(r->>'tier',''))='optional' and not commitments then donor:=greatest(0,least(cap-mc,annual-yc));end if;
   if valid_plan and not protected and not commitments then target:=greatest(0,mc-cap);end if;
  end if;
  rows_:=rows_||jsonb_build_array(jsonb_build_object('id',r->>'id','category',r->>'category','tier',r->>'tier','monthly_cap_minor',case when cap is not null and cap=trunc(cap) and cap>=0 then trim_scale(cap)::text else null end,'annual_cap_minor',case when valid_plan then trim_scale(annual)::text else null end,'month_actual_minor',trim_scale(mc)::text,'annual_actual_minor',trim_scale(yc)::text,'month_delta_minor',case when mc is not null and cap is not null and cap>=0 and cap=trunc(cap) then trim_scale(cap-mc)::text else null end,'annual_delta_minor',case when yc is not null and valid_plan then trim_scale(annual-yc)::text else null end,'donor_capacity_minor',trim_scale(donor)::text,'destination_deficit_minor',trim_scale(target)::text,'annual_plan_complete',valid_plan,'protected',protected,'cause',case when held is not null then held when not valid_plan then 'approved_annual_plan_missing_or_conflicting' when protected then 'goal_or_essential_protected' when mc>cap and yc>annual then 'monthly_and_annual_actual_exceeded' when mc>cap then 'monthly_actual_exceeded' when yc>annual then 'annual_actual_exceeded' when commitments then 'unassigned_recurring_commitments_held' else 'within_recorded_caps' end));
 end loop;
 digest:=encode(sha256(convert_to(jsonb_build_array(cfg,mo,d,held,commitments,rows_,mw,yw,bk,cards,(select jsonb_agg(to_jsonb(x) order by x.id) from public.budgets x where x.user_id=u and x.year=y))::text,'UTF8')),'hex');
 return jsonb_build_object('status',case when held is not null then 'held' when commitments then 'actual_verified_commitments_held' else 'verified' end,'reason',coalesce(held,case when commitments then 'unassigned_recurring_commitments_held' else 'verified_native_source_budget_scope' end),'year',y,'month',m,'period_start',mo,'period_end',end_month,'through',d,'rows',rows_,'digest',digest,'cash_available',false);
end$$;
create function public.read_my_budget_reallocation_scope() returns jsonb language sql stable security definer set search_path='' as $$select public.finova_budget_reallocation_scope(auth.uid())$$;
create function public.preview_my_budget_reallocation(p_from uuid,p_to uuid,p_minor text) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare s jsonb:=public.finova_budget_reallocation_scope(auth.uid());a jsonb;b jsonb;n numeric;am numeric;bm numeric;ay numeric;by_ numeric;review jsonb;
begin
 if p_from=p_to or p_minor is null or p_minor!~'^[1-9][0-9]{0,15}$' then raise exception 'Exact positive amount and distinct existing categories required';end if;n:=p_minor::numeric;
 if s->>'status'<>'verified' then raise exception 'Budget source or commitments are held';end if;
 select value into a from jsonb_array_elements(s->'rows') where value->>'id'=p_from::text;select value into b from jsonb_array_elements(s->'rows') where value->>'id'=p_to::text;
 if a is null or b is null or a->>'category'=b->>'category' or (a->>'donor_capacity_minor') is null or (b->>'destination_deficit_minor') is null or n>(a->>'donor_capacity_minor')::numeric or n>(b->>'destination_deficit_minor')::numeric then raise exception 'Insufficient verified donor headroom or destination deficit';end if;
 am:=(a->>'monthly_cap_minor')::numeric-n;bm:=(b->>'monthly_cap_minor')::numeric+n;ay:=(a->>'annual_cap_minor')::numeric-n;by_:=(b->>'annual_cap_minor')::numeric+n;
 review:=jsonb_build_object('scope_digest',s->>'digest','period_start',s->>'period_start','through',s->>'through','from',a,'to',b,'amount_minor',p_minor,'from_after_month_minor',trim_scale(am)::text,'to_after_month_minor',trim_scale(bm)::text,'from_after_annual_minor',trim_scale(ay)::text,'to_after_annual_minor',trim_scale(by_)::text,'from_actual_month_unchanged',a->>'month_actual_minor','to_actual_month_unchanged',b->>'month_actual_minor','from_after_month_delta_minor',trim_scale(am-(a->>'month_actual_minor')::numeric)::text,'to_after_month_delta_minor',trim_scale(bm-(b->>'month_actual_minor')::numeric)::text,'from_after_annual_delta_minor',trim_scale(ay-(a->>'annual_actual_minor')::numeric)::text,'to_after_annual_delta_minor',trim_scale(by_-(b->>'annual_actual_minor')::numeric)::text,'combined_annual_plan_unchanged',true,'combined_month_plan_unchanged',true,'financial_posting',false);
 return review||jsonb_build_object('digest',encode(sha256(convert_to(review::text,'UTF8')),'hex'));
end$$;
create function public.apply_my_budget_reallocation(p_id uuid,p_from uuid,p_to uuid,p_minor text,p_digest text,p_confirm boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare u uuid:=public.finova_threshold_owner();prior public.finova_budget_reallocation_audit%rowtype;r jsonb;a public.budgets%rowtype;b public.budgets%rowtype;n bigint;after_ jsonb;total_before numeric;total_after numeric;source_table text;
begin
 if p_id is null or p_confirm is distinct from true or p_digest is null or p_digest!~'^[0-9a-f]{64}$' then raise exception 'Explicit confirmation of exact preview required';end if;
 perform pg_advisory_xact_lock(hashtextextended('finova:budget-reallocation:'||u::text,0));
 select * into prior from public.finova_budget_reallocation_audit where id=p_id and user_id=u;
 if found then if prior.digest is distinct from p_digest or prior.from_id is distinct from p_from or prior.to_id is distinct from p_to or prior.amount_minor::text is distinct from p_minor then raise exception 'Reallocation retry mismatch';end if;return jsonb_build_object('status','already_applied','review',prior.review,'after',prior.after_rows);end if;
 lock table public.accounts,public.transactions,public.budgets,public.settings,public.budget_shares,public.budget_shared_transactions,public.period_locks,public.installment_plans,public.recurring_transactions,public.subscriptions,public.recovered_recurring_bill_versions,public.recovered_recurring_bill_receipts in share row exclusive mode;
 -- Native source proof is also serialized against review/commit supersession.
 for source_table in select c.relname from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind in('r','p') and c.relname ~ '^(recovered_(complete_bank|native_bank|native_canonical|bank_scope|archived_own_account|existing_account_owner|nonzero_card|card_issuer|card_export|card_merchant|rajhi_card_peer|own_bank_peer|joint_card|source_wallet))' order by c.relname loop execute format('lock table public.%I in share mode',source_table);end loop;
 r:=public.preview_my_budget_reallocation(p_from,p_to,p_minor);if r->>'digest' is distinct from p_digest then raise exception 'Budget or source changed; review new preview';end if;n:=p_minor::bigint;
 select * into a from public.budgets where user_id=u and id=p_from;select * into b from public.budgets where user_id=u and id=p_to;
 select sum(x."limit"*100) into total_before from public.budgets x where x.user_id=u and x.year=a.year;
 update public.budgets set "limit"=((r->>'from_after_month_minor')::numeric/100)::numeric(30,2) where id=p_from and user_id=u returning * into a;
 update public.budgets set "limit"=((r->>'to_after_month_minor')::numeric/100)::numeric(30,2) where id=p_to and user_id=u returning * into b;
 select sum(x."limit"*100) into total_after from public.budgets x where x.user_id=u and x.year=a.year;
 if total_before is distinct from total_after or a."limit"*100 is distinct from (r->>'from_after_month_minor')::numeric or b."limit"*100 is distinct from (r->>'to_after_month_minor')::numeric then raise exception 'Reallocation conservation failed';end if;
 after_:=jsonb_build_array(to_jsonb(a),to_jsonb(b));insert into public.finova_budget_reallocation_audit values(p_id,u,p_digest,p_from,p_to,n,r,after_,now());
 return jsonb_build_object('status','applied','review',r,'after',after_);
end$$;
create function public.read_my_budget_reallocation_audit() returns jsonb language plpgsql stable security definer set search_path='' as $$declare u uuid:=public.finova_threshold_owner();begin return coalesce((select jsonb_agg(jsonb_build_object('id',id,'review',review,'created_at',created_at) order by created_at desc) from public.finova_budget_reallocation_audit where user_id=u),'[]');end$$;
-- Legacy cross-period advance did not validate actual source, annual limits, plan
-- commitments or owner scope. Preserve existing requests; deny new finalization.
create or replace function public.finalize_advance_budget_request(p_request_id uuid,p_category text,p_amount numeric,p_from_year integer,p_from_month integer,p_to_year integer,p_to_month integer) returns table(source_budget_id uuid,source_new_limit numeric,destination_budget_id uuid,destination_new_limit numeric) language plpgsql security definer set search_path='' as $$begin raise exception 'Future-period advance held until independently verified budget plan and commitments; use confirmed current-cycle reallocation';end$$;
revoke all on function public.finova_budget_reallocation_immutable(),public.finova_reallocation_protected(jsonb),public.finova_budget_reallocation_scope(uuid),public.read_my_budget_reallocation_scope(),public.preview_my_budget_reallocation(uuid,uuid,text),public.apply_my_budget_reallocation(uuid,uuid,uuid,text,text,boolean),public.read_my_budget_reallocation_audit(),public.finalize_advance_budget_request(uuid,text,numeric,integer,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.read_my_budget_reallocation_scope(),public.preview_my_budget_reallocation(uuid,uuid,text),public.apply_my_budget_reallocation(uuid,uuid,uuid,text,text,boolean),public.read_my_budget_reallocation_audit(),public.finalize_advance_budget_request(uuid,text,numeric,integer,integer,integer,integer) to authenticated;
commit;
