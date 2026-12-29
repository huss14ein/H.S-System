-- Read-only proof of unchanged historical canonical split/ordinary lot corrections
-- against complete recovered source gross and owner-verified corporate disposition.
-- No correction, action application, cash post or lot update is introduced.
begin;
create function public.recovered_exact_wac(p_executions jsonb)
returns jsonb language plpgsql immutable security invoker set search_path='' as $$
declare e jsonb;z jsonb:='{"n":"0","d":"1"}';qty jsonb:=z;basis jsonb:=z;q jsonb;p jsonb;prev_seq int:=0;
begin
 for e in select value from jsonb_array_elements(p_executions) loop
  if (e->>'sequence')::int<=prev_seq or e->>'type' not in('buy','sell') then raise exception 'Complete exact source order required';end if;
  prev_seq:=(e->>'sequence')::int;q:=e->'quantity';p:=e->'price';
  if public.rbr_cmp(q,z)<=0 or public.rbr_cmp(p,z)<=0 then raise exception 'Positive exact source trade required';end if;
  if e->>'type'='buy' then qty:=public.rbr_op(qty,q,'+');basis:=public.rbr_op(basis,public.rbr_op(q,p,'*'),'+');
  else if public.rbr_cmp(q,qty)>0 then raise exception 'Source sale exceeds quantity';end if;
   basis:=public.rbr_op(basis,public.rbr_op(q,public.rbr_op(basis,qty,'/'),'*'),'-');qty:=public.rbr_op(qty,q,'-');
  end if;
 end loop;
 return jsonb_build_object('quantity',qty,'wac_basis',basis,'wac_average',case when public.rbr_cmp(qty,z)=0 then z else public.rbr_op(basis,qty,'/') end);
end;$$;
revoke all on function public.recovered_exact_wac(jsonb) from public,anon,authenticated,service_role;

create function public.read_recovered_corporate_snapshot_proof(p_portfolio uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare uid uuid:=auth.uid();g jsonb;s public.recovered_broker_source_reviews%rowtype;split_item jsonb;src public.exact_split_source_evidence%rowtype;c public.exact_split_ledger_corrections%rowtype;o public.exact_ordinary_lot_cache_repairs%rowtype;
 st jsonb;gr jsonb;w jsonb;corporate jsonb;r jsonb;rows jsonb:='[]';fifo_qty numeric;fifo_basis numeric;action_count int;split_count int:=0;ordinary_count int:=0;disp_count int:=0;avg_authoritative boolean;prior_wac jsonb;prior_basis jsonb;prior_average jsonb;
begin
 if uid is null then return jsonb_build_object('status','not_reviewed');end if;
 g:=public.read_recovered_source_gross(p_portfolio);
 if g->>'status' is distinct from 'verified_recovered_source_gross_only' then return jsonb_build_object('status','not_reviewed');end if;
 select * into s from public.recovered_broker_source_reviews where id=(g->>'source_review_id')::uuid and user_id=uid and portfolio_id=p_portfolio;
 if not found then return jsonb_build_object('status','not_reviewed');end if;
 for split_item in select value from jsonb_array_elements(s.manifest->'split_commits') loop
  select * into src from public.exact_split_source_evidence where id=(split_item->>'id')::uuid and user_id=uid and portfolio_id=p_portfolio and action=split_item->'action' and not exists(select 1 from public.exact_split_source_revocations v where v.commit_id=exact_split_source_evidence.id);
  if not found then raise exception 'Current exact source split authority required';end if;
  select * into c from public.exact_split_ledger_corrections where user_id=uid and portfolio_id=p_portfolio and source_commit_id=src.id and not exists(select 1 from public.exact_split_ledger_reversals v where v.correction_id=exact_split_ledger_corrections.id);
  if not found or c.symbol is distinct from src.symbol or c.account_id is distinct from s.account_id or c.exact_basis->>'corporate_action_reapplied' is distinct from 'false' then raise exception 'Active prior canonical split correction not established';end if;
  st:=public.split_ledger_state(uid,c.account_id,p_portfolio,c.symbol);
  if st->'rows' is distinct from c.after_state->'rows' or st->'lots' is distinct from c.after_state->'lots' or st->'actions' is distinct from c.after_state->'actions' or ((st->'holding'->>'quantity')::numeric,(st->'holding'->>'avg_cost')::numeric,(st->'holding'->>'realized_pnl')::numeric) is distinct from ((c.after_state->'holding'->>'quantity')::numeric,(c.after_state->'holding'->>'avg_cost')::numeric,(c.after_state->'holding'->>'realized_pnl')::numeric) then raise exception 'Canonical split correction snapshot stale';end if;
  select value into gr from jsonb_array_elements(g->'rows') where value->>'symbol'=src.symbol;
  if not found or gr->>'currency'<>'USD' then raise exception 'Complete independently reviewed gross source split row missing';end if;
  w:=public.recovered_exact_wac(gr->'executions');prior_average:=c.exact_basis->'wac_average';prior_basis:=c.exact_basis->'wac_basis';
  if public.rbr_cmp(w->'wac_average',public.rbr_rat((prior_average->>'numerator')::numeric,(prior_average->>'denominator')::numeric))<>0 or public.rbr_cmp(w->'wac_basis',public.rbr_rat((prior_basis->>'numerator')::numeric,(prior_basis->>'denominator')::numeric))<>0 or public.rbr_cmp(w->'quantity',gr->'quantity')<>0 then raise exception 'Exact split source WAC differs from canonical rational';end if;
  select coalesce(sum(quantity_remaining),0),coalesce(sum(quantity_remaining*cost_per_share),0) into fifo_qty,fifo_basis from public.investment_cost_lots where user_id=uid and portfolio_id=p_portfolio and symbol=c.symbol and book_currency='USD';
  if exists(select 1 from public.investment_cost_lots where user_id=uid and portfolio_id=p_portfolio and symbol=c.symbol and book_currency is distinct from 'USD') or public.rbr_cmp(gr->'quantity',public.rbr_decimal(fifo_qty::text))<>0 or public.rbr_cmp(gr->'basis',public.rbr_decimal(fifo_basis::text))<>0 or public.rbr_cmp(gr->'quantity',public.rbr_decimal(st->'holding'->>'quantity'))<>0 or public.rbr_cmp(gr->'gross',public.rbr_decimal(c.exact_basis->>'fifo_realized_exact_usd'))<>0 then raise exception 'Actual split lots/basis/quantity differs from independent source';end if;
  avg_authoritative:=(c.exact_basis->>'numeric_avg_cache_authoritative')::boolean;
  if avg_authoritative and public.rbr_cmp(w->'wac_average',public.rbr_decimal(st->'holding'->>'avg_cost'))<>0 then raise exception 'Authoritative exact finite WAC differs';end if;
  action_count:=coalesce(jsonb_array_length(nullif(st->'actions','null'::jsonb)),0);
  rows:=rows||jsonb_build_array(jsonb_build_object('symbol',c.symbol,'kind','prior_split_ledger_correction','source_commit_id',src.id,'correction_id',c.id,'action',src.action,'quantity',gr->'quantity','fifo_basis',gr->'basis','gross_fifo',gr->'gross','wac_basis',w->'wac_basis','wac_average',w->'wac_average','legacy_average_display',st->'holding'->>'avg_cost','numeric_average_authoritative',avg_authoritative,'source_trade_count',jsonb_array_length(gr->'executions'),'canonical_lot_count',jsonb_array_length(st->'lots'),'canonical_action_count',action_count,'canonical_snapshot_exact',true,'action_reapplied',false));split_count:=split_count+1;
 end loop;
 for o in select * from public.exact_ordinary_lot_cache_repairs k where user_id=uid and portfolio_id=p_portfolio and account_id=s.account_id and not exists(select 1 from public.exact_ordinary_lot_cache_reversals v where v.repair_id=k.id) order by symbol loop
  if not exists(select 1 from public.exact_execution_evidence_commits ec where ec.id=o.source_commit_id and ec.user_id=uid and ec.portfolio_id=p_portfolio and ec.symbol=o.symbol and not exists(select 1 from public.exact_execution_evidence_revocations v where v.commit_id=ec.id)) then raise exception 'Original ordinary source authority unavailable';end if;
  st:=public.split_ledger_state(uid,o.account_id,p_portfolio,o.symbol);
  if st->'rows' is distinct from o.after_state->'rows' or st->'lots' is distinct from o.after_state->'lots' or st->'actions' is distinct from o.after_state->'actions' or ((st->'holding'->>'quantity')::numeric,(st->'holding'->>'avg_cost')::numeric,(st->'holding'->>'realized_pnl')::numeric) is distinct from ((o.after_state->'holding'->>'quantity')::numeric,(o.after_state->'holding'->>'avg_cost')::numeric,(o.after_state->'holding'->>'realized_pnl')::numeric) then raise exception 'Ordinary lot correction snapshot stale';end if;
  select value into gr from jsonb_array_elements(g->'rows') where value->>'symbol'=o.symbol;
  if not found or gr->>'currency'<>'USD' then raise exception 'Ordinary source gross unavailable';end if;
  w:=public.recovered_exact_wac(gr->'executions');
  select coalesce(sum(quantity_remaining),0),coalesce(sum(quantity_remaining*cost_per_share),0) into fifo_qty,fifo_basis from public.investment_cost_lots where user_id=uid and portfolio_id=p_portfolio and symbol=o.symbol and book_currency='USD';
  if exists(select 1 from public.investment_cost_lots where user_id=uid and portfolio_id=p_portfolio and symbol=o.symbol and book_currency is distinct from 'USD') or public.rbr_cmp(gr->'basis',public.rbr_decimal(fifo_basis::text))<>0 or public.rbr_cmp(gr->'quantity',public.rbr_decimal(fifo_qty::text))<>0 or public.rbr_cmp(gr->'quantity',public.rbr_decimal(st->'holding'->>'quantity'))<>0 or public.rbr_cmp(gr->'gross',public.rbr_decimal(st->'holding'->>'realized_pnl'))<>0 or public.rbr_cmp(w->'wac_average',public.rbr_decimal(st->'holding'->>'avg_cost'))<>0 then raise exception 'Ordinary canonical lots, holding or WAC differ from independent source';end if;
  rows:=rows||jsonb_build_array(jsonb_build_object('symbol',o.symbol,'kind','prior_ordinary_lot_correction','source_commit_id',o.source_commit_id,'correction_id',o.id,'quantity',gr->'quantity','fifo_basis',gr->'basis','gross_fifo',gr->'gross','wac_basis',w->'wac_basis','wac_average',w->'wac_average','legacy_average_display',st->'holding'->>'avg_cost','numeric_average_authoritative',true,'source_trade_count',jsonb_array_length(gr->'executions'),'canonical_lot_count',jsonb_array_length(st->'lots'),'canonical_action_count',coalesce(jsonb_array_length(nullif(st->'actions','null'::jsonb)),0),'canonical_snapshot_exact',true,'action_reapplied',false));ordinary_count:=ordinary_count+1;
 end loop;
 corporate:=public.read_exact_corporate_reversal_dispositions();
 for r in select value from jsonb_array_elements(corporate) where value->>'portfolio_id'=p_portfolio::text loop
  if r->>'status'<>'verified_canonical_economic_disposition' or r->>'final_quantity'<>'0' or r->>'cash_posted'<>'false' or r->>'raw_reversal_quantity'<>'not_quoted' then raise exception 'Exact corporate source disposition stale';end if;
  select value into gr from jsonb_array_elements(g->'rows') where value->>'symbol'=r->>'symbol';
  if not found or public.rbr_cmp(gr->'quantity',public.rbr_rat(0))<>0 or public.rbr_cmp(gr->'basis',public.rbr_rat(0))<>0 or public.rbr_cmp(gr->'gross',public.rbr_decimal(r->>'gross_realized_usd'))<>0 then raise exception 'Independent corporate gross result differs';end if;
  rows:=rows||jsonb_build_array(jsonb_build_object('symbol',r->>'symbol','kind','verified_source_only_corporate_disposition','action',r->'action','quantity',gr->'quantity','fifo_basis',gr->'basis','gross_fifo',gr->'gross','derived_disposition_quantity',r->>'derived_post_split_quantity','raw_reversal_quantity','not_quoted','source_trade_count',r->'raw_trade_count','canonical_snapshot_exact',false,'action_reapplied',false));disp_count:=disp_count+1;
 end loop;
 if split_count<>jsonb_array_length(s.manifest->'split_commits') or disp_count<>1 or ordinary_count=0 then raise exception 'Complete independently recovered corporate and prior lot proof scope not established';end if;
 return jsonb_build_object('status','verified_current_corporate_source_and_prior_lot_proof','portfolio_id',p_portfolio,'rows',rows,'split_count',split_count,'ordinary_count',ordinary_count,'source_disposition_count',disp_count,'ledger_mutated',false,'action_reapplied',false,'net_realized','unavailable','roi','unavailable');
exception when others then return jsonb_build_object('status','stale_or_incomplete_review_required');end;$$;
revoke all on function public.read_recovered_corporate_snapshot_proof(uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_recovered_corporate_snapshot_proof(uuid) to authenticated;
commit;
