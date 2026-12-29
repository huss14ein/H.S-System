-- TEST ONLY. Owner-scoped discovery, not an economic posting or automatic repair.
-- Install after exact ordinary lot cache repair. Existing preview/CAS writer mandatory.
begin;
create function public.read_my_reviewed_investment_lot_candidates() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare u uuid:=auth.uid();outv jsonb;
begin
 if u is null or not exists(select 1 from public.users where id=u and role='Admin' and approved=true and coalesce(signup_rejected,false)=false) then raise exception 'Approved owner Admin required.';end if;
 with base as (
  select s.id source_id,s.symbol,s.account_id,s.portfolio_id,p.name portfolio_name,a.balance,s.source_events,s.original_rows
  from public.exact_execution_evidence_commits s
  join public.accounts a on a.id=s.account_id and a.user_id=u and a.type='Investment' and a.currency='SAR' and nullif(trim(coalesce(a.owner,'')),'') is null
  join public.investment_portfolios p on p.id=s.portfolio_id and p.account_id=a.id and p.user_id=u and p.currency='USD' and nullif(trim(coalesce(p.owner,'')),'') is null
  where s.user_id=u and s.prior_audit_id is null and s.ledger_field_difference_count=0
  and not exists(select 1 from public.exact_execution_evidence_revocations v where v.commit_id=s.id)
  and not exists(select 1 from public.period_locks l where l.user_id=u and (l.year_month=to_char(timezone('Asia/Riyadh',now()),'YYYY-MM') or l.year_month in(select left(value->>'trade_date',7) from jsonb_array_elements(s.source_events))))
 ), anchored as (
  select b.*,r.id anchor_id,r.effective_date anchor_date,public.split_ledger_state(u,b.account_id,b.portfolio_id,b.symbol) st
  from base b join public.reconciliation_adjustments r on r.user_id=u and r.entity_type='account' and r.entity_id=b.account_id and r.effective_date=timezone('Asia/Riyadh',now())::date and r.mechanism='reconcile_balance' and r.status in('applied','noop') and r.reversed_by_adjustment_id is null and r.actual_value=b.balance
 ), eligible as (
  select a.source_id source_ref,a.anchor_id,a.symbol,a.portfolio_name,a.anchor_date,'apply'::text mode
  from anchored a where a.st->'rows' is not distinct from a.original_rows and a.st->'actions' is not distinct from 'null'::jsonb and jsonb_typeof(a.st->'holding')='object'
    and not exists(select 1 from public.exact_ordinary_lot_cache_repairs j where j.source_commit_id=a.source_id)
  union all
  select j.id source_ref,a.anchor_id,a.symbol,a.portfolio_name,a.anchor_date,'reverse' mode
  from anchored a join public.exact_ordinary_lot_cache_repairs j on j.user_id=u and j.source_commit_id=a.source_id and j.after_state=a.st
  where not exists(select 1 from public.exact_ordinary_lot_cache_reversals v where v.repair_id=j.id)
 )
 select coalesce(jsonb_agg(jsonb_build_object('source_id',source_ref,'anchor_id',anchor_id,'mode',mode,'symbol',symbol,'portfolio_name',portfolio_name,'anchor_date',anchor_date,'state','reviewed_source_current_cash_anchor_preview_required') order by portfolio_name,symbol,mode,anchor_id),'[]'::jsonb) into outv from eligible;
 return jsonb_build_object('state','reviewed_investment_lot_candidates','financial_posting',false,'aggregate_roi_authority',false,'candidates',outv);
end$$;
revoke all on function public.read_my_reviewed_investment_lot_candidates() from public,anon,authenticated,service_role;
grant execute on function public.read_my_reviewed_investment_lot_candidates() to authenticated;
commit;
