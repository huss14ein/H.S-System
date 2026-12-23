-- TEST ONLY: owner-scoped exact ordinary FIFO cache repair; never writes trades.
create table public.exact_ordinary_lot_cache_repairs(
 id uuid primary key,user_id uuid not null references auth.users(id),
 source_commit_id uuid not null unique references public.exact_execution_evidence_commits(id),
 account_id uuid not null,portfolio_id uuid not null,symbol text not null,
 anchor_id uuid not null references public.reconciliation_adjustments(id),
 reviewed_hash text not null,before_state jsonb not null,after_state jsonb not null,
 created_at timestamptz not null default now());
create table public.exact_ordinary_lot_cache_reversals(
 id uuid primary key,repair_id uuid not null unique references public.exact_ordinary_lot_cache_repairs(id),
 user_id uuid not null references auth.users(id),anchor_id uuid not null references public.reconciliation_adjustments(id),
 reviewed_hash text not null,reason text not null,restored_state jsonb not null,created_at timestamptz not null default now());
alter table public.exact_ordinary_lot_cache_repairs enable row level security;
alter table public.exact_ordinary_lot_cache_reversals enable row level security;
revoke all on public.exact_ordinary_lot_cache_repairs,public.exact_ordinary_lot_cache_reversals from public,anon,authenticated,service_role;
grant select on public.exact_ordinary_lot_cache_repairs,public.exact_ordinary_lot_cache_reversals to authenticated;
create policy ordinary_lot_repair_owner on public.exact_ordinary_lot_cache_repairs for select to authenticated using(user_id=(select auth.uid()));
create policy ordinary_lot_reversal_owner on public.exact_ordinary_lot_cache_reversals for select to authenticated using(user_id=(select auth.uid()));
create trigger ordinary_lot_repair_immutable before update or delete on public.exact_ordinary_lot_cache_repairs for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger ordinary_lot_reversal_immutable before update or delete on public.exact_ordinary_lot_cache_reversals for each row execute function public.deny_exact_execution_evidence_mutation();

create function public.ordinary_lot_cache_kernel(p_source uuid,p_anchor uuid,p_request uuid,p_hash text,p_write boolean,p_reverse boolean,p_reason text default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid();s public.exact_execution_evidence_commits%rowtype;j public.exact_ordinary_lot_cache_repairs%rowtype;oldrev public.exact_ordinary_lot_cache_reversals%rowtype;
 st jsonb;after_st jsonb;other_st jsonb;summ jsonb;l jsonb;f jsonb;expected jsonb;target jsonb;plan jsonb:='[]';qty numeric;avgcost numeric;cash numeric;fifo numeric;
 lot_id uuid;trade_id uuid;newqty numeric;newcost numeric;newdate date;newrank integer;h text;changes integer:=0;consumed integer:=0;lot_units numeric:=0;
begin
 if uid is null or not exists(select 1 from public.users u where u.id=uid and u.role='Admin' and u.approved=true and coalesce(u.signup_rejected,false)=false) then raise exception 'Approved owner Admin required.';end if;
 if p_source is null or p_anchor is null or p_request is null then raise exception 'Explicit source, anchor and request required.';end if;
 if p_reverse then
  if length(trim(coalesce(p_reason,''))) not between 8 and 500 then raise exception 'Explicit reversal reason required.';end if;
  select * into j from public.exact_ordinary_lot_cache_repairs where id=p_source and user_id=uid;
  if not found then raise exception 'Owned correction required.';end if;
  select * into s from public.exact_execution_evidence_commits where id=j.source_commit_id and user_id=uid for update;
 else select * into s from public.exact_execution_evidence_commits where id=p_source and user_id=uid for update;
 end if;
 if not found or exists(select 1 from public.exact_execution_evidence_revocations r where r.commit_id=s.id) then raise exception 'Active ordinary source evidence required.';end if;
 select a.balance into cash from public.accounts a join public.investment_portfolios p on p.account_id=a.id where a.id=s.account_id and p.id=s.portfolio_id and a.user_id=uid and p.user_id=uid and a.type='Investment' and a.currency='SAR' and p.currency='USD' and nullif(trim(coalesce(a.owner,'')),'') is null and nullif(trim(coalesce(p.owner,'')),'') is null for update of a,p;
 if not found or not exists(select 1 from public.reconciliation_adjustments a where a.id=p_anchor and a.user_id=uid and a.entity_type='account' and a.entity_id=s.account_id and a.effective_date=timezone('Asia/Riyadh',now())::date and a.mechanism='reconcile_balance' and a.status in('applied','noop') and a.reversed_by_adjustment_id is null and a.actual_value=cash) then raise exception 'Current independently reconciled cash anchor required.';end if;
 if exists(select 1 from public.period_locks where user_id=uid and (year_month=to_char(timezone('Asia/Riyadh',now()),'YYYY-MM') or year_month in(select left(value->>'trade_date',7) from jsonb_array_elements(s.source_events)))) then raise exception 'Locked current or historical period.';end if;
 perform 1 from public.investment_transactions where user_id=uid and account_id=s.account_id and portfolio_id=s.portfolio_id and symbol=s.symbol and type in('buy','sell') order by id for update;
 perform 1 from public.investment_cost_lots where user_id=uid and portfolio_id=s.portfolio_id and symbol=s.symbol order by id for update;
 perform 1 from public.holdings where user_id=uid and portfolio_id=s.portfolio_id and symbol=s.symbol for update;
 st:=public.split_ledger_state(uid,s.account_id,s.portfolio_id,s.symbol);
 if st->'rows' is distinct from s.original_rows or st->'actions' is distinct from 'null'::jsonb or s.prior_audit_id is not null or s.ledger_field_difference_count<>0 then raise exception 'Ordinary exact source CAS failed or requires separate repair.';end if;
 if st->'holding' is null or st->'holding'='null'::jsonb or st->'holding'->>'unrealized_pnl' is not null then raise exception 'Single holding with no authoritative unrealized cache required.';end if;
 summ:=public.preview_exact_execution_evidence(s.source_events,'3.75');
 if summ is distinct from s.exact_summary then raise exception 'Immutable exact source replay mismatch.';end if;
 qty:=(summ->>'quantity')::numeric;fifo:=(summ->>'fifo_realized_exact_usd')::numeric;avgcost:=(st->'holding'->>'avg_cost')::numeric;
 if qty<=0 or (st->'holding'->>'quantity')::numeric is distinct from qty or avgcost*(summ->'wac_average'->>'denominator')::numeric is distinct from (summ->'wac_average'->>'numerator')::numeric or fifo<>round(fifo,2) then raise exception 'Exact current quantity/weighted basis or representable realized cache required.';end if;
 if p_reverse then
  select * into oldrev from public.exact_ordinary_lot_cache_reversals where repair_id=j.id;
  if found then raise exception 'Already reversed.';end if;
  if st is distinct from j.after_state then raise exception 'Current successor stale.';end if;
  target:=j.before_state;
 else
  if exists(select 1 from public.exact_ordinary_lot_cache_repairs where source_commit_id=s.id) then raise exception 'Source already corrected or reversed.';end if;
  for f in select value from jsonb_array_elements(summ->'lots') loop
   if (select count(*) from jsonb_array_elements(st->'lots') x where x->>'source_transaction_id'=f->>'execution_id')<>1 then raise exception 'Missing or ambiguous expected lot identity.';end if;
  end loop;
  for l in select value from jsonb_array_elements(st->'lots') loop
   lot_id:=(l->>'id')::uuid;trade_id:=(l->>'source_transaction_id')::uuid;
   if trade_id is null or l->>'book_currency'<>'USD' or (select count(*) from jsonb_array_elements(st->'lots') x where x->>'source_transaction_id'=trade_id::text)<>1 then raise exception 'Unproven legacy lot identity.';end if;
   select value into f from jsonb_array_elements(summ->'facts') where value->>'id'=trade_id::text and value->>'type'='buy';
   if not found then raise exception 'Lot lacks proved source buy.';end if;
   select value into expected from jsonb_array_elements(summ->'lots') where value->>'execution_id'=trade_id::text;
   newqty:=case when found then (expected->>'quantity')::numeric else 0 end;newcost:=(f->>'displayed_price_usd')::numeric;newdate:=(f->>'trade_date')::date;newrank:=(f->>'rank')::integer;
   if newqty<>round(newqty,6) or newcost<>round(newcost,4) then raise exception 'Exact lot value is not representable.';end if;
   if newqty=0 and (l->>'quantity_remaining')::numeric<>0 then consumed:=consumed+1;end if;
   if (l->>'quantity_remaining')::numeric is distinct from newqty or (l->>'cost_per_share')::numeric is distinct from newcost or (l->>'acquisition_date')::date is distinct from newdate or (l->>'verified_acquisition_rank')::integer is distinct from newrank then changes:=changes+1;end if;
   lot_units:=lot_units+newqty;plan:=plan||jsonb_build_array(jsonb_build_object('id',lot_id,'quantity_remaining',newqty,'cost_per_share',newcost,'acquisition_date',newdate,'verified_acquisition_rank',newrank));
  end loop;
  if lot_units<>qty or (changes=0 and (st->'holding'->>'realized_pnl')::numeric is not distinct from fifo) then raise exception 'No verified correction or incomplete lot proof.';end if;
 end if;
 h:=encode(sha256(convert_to(jsonb_build_object('source',p_source,'anchor',p_anchor,'request',p_request,'reverse',p_reverse,'reason',p_reason,'state',st,'proof',summ,'cash',cash::text)::text,'UTF8')),'hex');
 if not p_write then return jsonb_build_object('ok',true,'id',p_request,'symbol',s.symbol,'review_hash',h,'cash_delta','0','quantity',qty::text,'wac_average',summ->'wac_average','fifo_realized_exact_usd',fifo::text,'lot_changes',changes,'consumed_lots',consumed,'reverse',p_reverse,'applied',false);end if;
 if p_hash is distinct from h then raise exception 'Review fingerprint stale.';end if;
 other_st:=public.split_ledger_other_state(uid,s.account_id,s.portfolio_id,s.symbol);
 for l in select value from jsonb_array_elements(case when p_reverse then target->'lots' else plan end) loop
  update public.investment_cost_lots set quantity_remaining=(l->>'quantity_remaining')::numeric,cost_per_share=(l->>'cost_per_share')::numeric,acquisition_date=(l->>'acquisition_date')::date,verified_acquisition_rank=(l->>'verified_acquisition_rank')::integer where id=(l->>'id')::uuid and user_id=uid and portfolio_id=s.portfolio_id and symbol=s.symbol;
  if not found then raise exception 'Lot identity changed.';end if;
 end loop;
 update public.holdings set realized_pnl=case when p_reverse then (target->'holding'->>'realized_pnl')::numeric else fifo end where id=(st->'holding'->>'id')::uuid and user_id=uid;
 after_st:=public.split_ledger_state(uid,s.account_id,s.portfolio_id,s.symbol);
 if public.split_ledger_other_state(uid,s.account_id,s.portfolio_id,s.symbol) is distinct from other_st or after_st->'rows' is distinct from st->'rows' or after_st->'actions' is distinct from st->'actions' or jsonb_array_length(after_st->'lots')<>jsonb_array_length(st->'lots') or ((after_st->'holding')-'updated_at'-'realized_pnl') is distinct from ((st->'holding')-'updated_at'-'realized_pnl') then raise exception 'Financial invariant failed.';end if;
 if p_reverse then
  if after_st->'lots' is distinct from target->'lots' or ((after_st->'holding')-'updated_at') is distinct from ((target->'holding')-'updated_at') then raise exception 'Reversal did not exactly restore lot/holding state.';end if;
  insert into public.exact_ordinary_lot_cache_reversals(id,repair_id,user_id,anchor_id,reviewed_hash,reason,restored_state) values(p_request,j.id,uid,p_anchor,h,trim(p_reason),after_st);
 else
  if exists(select 1 from jsonb_array_elements(plan) x where not exists(select 1 from jsonb_array_elements(after_st->'lots') y where y->>'id'=x->>'id' and (y->>'quantity_remaining')::numeric=(x->>'quantity_remaining')::numeric and (y->>'cost_per_share')::numeric=(x->>'cost_per_share')::numeric and y->>'acquisition_date'=x->>'acquisition_date' and (y->>'verified_acquisition_rank')::integer=(x->>'verified_acquisition_rank')::integer)) or (select coalesce(sum((x->>'quantity_remaining')::numeric),0) from jsonb_array_elements(after_st->'lots') x)<>qty or (after_st->'holding'->>'realized_pnl')::numeric is distinct from fifo then raise exception 'Exact successor not represented.';end if;
  insert into public.exact_ordinary_lot_cache_repairs(id,user_id,source_commit_id,account_id,portfolio_id,symbol,anchor_id,reviewed_hash,before_state,after_state) values(p_request,uid,s.id,s.account_id,s.portfolio_id,s.symbol,p_anchor,h,st,after_st);
 end if;
 return jsonb_build_object('ok',true,'id',p_request,'symbol',s.symbol,'cash_delta','0','quantity',qty::text,'applied',true,'reverse',p_reverse);
end;$$;
revoke all on function public.ordinary_lot_cache_kernel(uuid,uuid,uuid,text,boolean,boolean,text) from public,anon,authenticated,service_role;
create function public.preview_exact_ordinary_lot_cache_repair(p_source uuid,p_anchor uuid,p_request uuid) returns jsonb language sql security definer set search_path='' as $$select public.ordinary_lot_cache_kernel(p_source,p_anchor,p_request,null,false,false)$$;
create function public.commit_exact_ordinary_lot_cache_repair(p_source uuid,p_anchor uuid,p_request uuid,p_review_hash text) returns jsonb language sql security definer set search_path='' as $$select public.ordinary_lot_cache_kernel(p_source,p_anchor,p_request,p_review_hash,true,false)$$;
create function public.preview_exact_ordinary_lot_cache_reversal(p_correction uuid,p_anchor uuid,p_request uuid,p_reason text) returns jsonb language sql security definer set search_path='' as $$select public.ordinary_lot_cache_kernel(p_correction,p_anchor,p_request,null,false,true,p_reason)$$;
create function public.reverse_exact_ordinary_lot_cache_repair(p_correction uuid,p_anchor uuid,p_request uuid,p_reason text,p_review_hash text) returns jsonb language sql security definer set search_path='' as $$select public.ordinary_lot_cache_kernel(p_correction,p_anchor,p_request,p_review_hash,true,true,p_reason)$$;
revoke all on function public.preview_exact_ordinary_lot_cache_repair(uuid,uuid,uuid),public.commit_exact_ordinary_lot_cache_repair(uuid,uuid,uuid,text),public.preview_exact_ordinary_lot_cache_reversal(uuid,uuid,uuid,text),public.reverse_exact_ordinary_lot_cache_repair(uuid,uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.preview_exact_ordinary_lot_cache_repair(uuid,uuid,uuid),public.commit_exact_ordinary_lot_cache_repair(uuid,uuid,uuid,text),public.preview_exact_ordinary_lot_cache_reversal(uuid,uuid,uuid,text),public.reverse_exact_ordinary_lot_cache_repair(uuid,uuid,uuid,text,text) to authenticated;
create function public.block_active_ordinary_lot_source_revocation() returns trigger language plpgsql security definer set search_path='' as $$begin
 perform 1 from public.exact_execution_evidence_commits where id=new.commit_id for update;
 if exists(select 1 from public.exact_ordinary_lot_cache_repairs j where j.source_commit_id=new.commit_id and not exists(select 1 from public.exact_ordinary_lot_cache_reversals r where r.repair_id=j.id)) then raise exception 'Reverse exact lot repair before revoking source.';end if;return new;end;$$;
revoke all on function public.block_active_ordinary_lot_source_revocation() from public,anon,authenticated,service_role;
create trigger block_active_ordinary_lot_source_revocation before insert on public.exact_execution_evidence_revocations for each row execute function public.block_active_ordinary_lot_source_revocation();
