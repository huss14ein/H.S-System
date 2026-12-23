begin;
-- TEST ONLY: owner-authenticated in-app review. No financial or evidence writes.
-- Returns exact CAS text only to the authenticated application, never a file.
create function public.prepare_exact_singleton_in_app(p_kind text,p_request uuid,p_anchor uuid,p_commit uuid default null,p_group uuid default null,p_correction uuid default null,p_reason text default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();c public.exact_equivalent_group_commits%rowtype;cid uuid;gid uuid;aid uuid;cash text;legacy uuid;lot jsonb;holding jsonb;plan jsonb;proof jsonb;n int;
begin
 if uid is null or not exists(select 1 from public.users where id=uid and lower(trim(role))='admin' and approved and not signup_rejected) then raise exception 'Approved Admin required.';end if;
 if p_request is null or p_anchor is null or p_kind is null or p_kind not in ('date_apply','money_apply','date_reverse','money_reverse') then raise exception 'Explicit reviewed scope required.';end if;
 if p_kind in ('date_apply','money_apply') and (p_correction is not null or p_reason is not null) or p_kind in ('date_reverse','money_reverse') and (p_commit is not null or p_group is not null) then raise exception 'Ambiguous review scope.';end if;
 cid:=p_commit;gid:=p_group;
 if p_kind='date_reverse' then
  select group_commit_id,group_id into cid,gid from public.exact_group_singleton_date_corrections where id=p_correction and user_id=uid;
  if not found then raise exception 'Owned correction required.';end if;
 elsif p_kind='money_reverse' then
  select commit_id,group_id into cid,gid from public.exact_open_group_singleton_monetary_corrections where id=p_correction and user_id=uid;
  if not found then raise exception 'Owned correction required.';end if;
 elsif p_correction is not null then raise exception 'Correction ID not allowed for new review.';
 end if;
 if cid is null or gid is null then raise exception 'Unique source claim and group required.';end if;
 select * into c from public.exact_equivalent_group_commits where id=cid and user_id=uid;
 if not found or exists(select 1 from public.exact_equivalent_group_revocations where commit_id=cid) then raise exception 'Active owned source claim required.';end if;
 select a.id,a.balance::text into aid,cash from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=c.account_id and p.id=c.portfolio_id and a.user_id=uid and p.user_id=uid and a.type='Investment' and a.currency='SAR' and p.currency='USD' and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null;
 if not found or cash !~ '^-?[0-9]+(\.[0-9]+)?$' then raise exception 'Exact owned broker balance required.';end if;
 if not exists(select 1 from public.reconciliation_adjustments r where r.id=p_anchor and r.user_id=uid and r.entity_type='account' and r.entity_id=aid and r.effective_date=(timezone('Asia/Riyadh',now()))::date and r.mechanism='reconcile_balance' and r.status in('applied','noop') and r.reversed_by_adjustment_id is null and r.actual_value=cash::numeric) then raise exception 'Current independent cash anchor required.';end if;
 if p_kind in ('date_apply','money_apply') then
  select count(*) into n from public.exact_equivalent_group_sources s where s.commit_id=cid and s.user_id=uid and s.group_id=gid;
  if n<>1 then raise exception 'Unique source singleton required.';end if;
  select count(*) into n from public.exact_equivalent_group_legacy e where e.commit_id=cid and e.user_id=uid and e.group_id=gid;
  if n<>1 then raise exception 'Unique legacy singleton required.';end if;
  select legacy_id into legacy from public.exact_equivalent_group_legacy where commit_id=cid and user_id=uid and group_id=gid;
  select count(*) into n from public.investment_cost_lots l where l.user_id=uid and l.portfolio_id=c.portfolio_id and l.symbol=c.symbol and l.source_transaction_id=legacy;
  if n<>1 then raise exception 'Unique open lot required.';end if;
  select to_jsonb(l) into lot from public.investment_cost_lots l where l.user_id=uid and l.portfolio_id=c.portfolio_id and l.symbol=c.symbol and l.source_transaction_id=legacy;
  plan:=jsonb_build_object('id',p_request,'commit_id',cid,'group_id',gid,'anchor_id',p_anchor,'expected_cash',cash,'expected_lot',lot);
  if p_kind='money_apply' then
   select count(*) into n from public.holdings h where h.user_id=uid and h.portfolio_id=c.portfolio_id and h.symbol=c.symbol;
   if n<>1 then raise exception 'Unique current holding required.';end if;
   select to_jsonb(h) into holding from public.holdings h where h.user_id=uid and h.portfolio_id=c.portfolio_id and h.symbol=c.symbol;
   plan:=plan||jsonb_build_object('expected_holding',holding);
   proof:=public.preview_exact_open_group_singleton_monetary(plan::text);
  else proof:=public.preview_exact_group_singleton_date_text(plan::text);
  end if;
 else
  if p_correction is null or p_reason is null or length(trim(p_reason)) not between 8 and 500 then raise exception 'Explicit owned reversal reason required.';end if;
  plan:=jsonb_build_object('id',p_request,'correction_id',p_correction,'anchor_id',p_anchor,'expected_cash',cash,'reason',trim(p_reason));
  if p_kind='date_reverse' then proof:=public.preview_exact_group_singleton_date_reversal(plan);
  else proof:=public.preview_reverse_exact_open_group_singleton_monetary(plan::text);end if;
 end if;
 if proof->'ok' is distinct from 'true'::jsonb or proof->>'cash_delta' is distinct from '0' or proof->>'symbol' is distinct from c.symbol then raise exception 'Exact reviewed preview unavailable.';end if;
 return jsonb_build_object('ok',true,'kind',p_kind,'requestId',p_request,'symbol',c.symbol,'reviewedCash',cash,'planText',plan::text,'proof',proof,'financialMutation',false);
end;$$;
revoke all on function public.prepare_exact_singleton_in_app(text,uuid,uuid,uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.prepare_exact_singleton_in_app(text,uuid,uuid,uuid,uuid,uuid,text) to authenticated;
commit;
