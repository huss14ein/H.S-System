-- Recovery candidate, isolated source-only successor. Does not alter any financial ledger.
-- Requires prior immutable whole-statement authority + corporate cash source evidence.
begin;
create table public.exact_corporate_reversal_dispositions(
 id uuid primary key,owner_id uuid not null references auth.users(id),reviewer_id uuid not null references auth.users(id),
 source_id uuid not null unique references public.exact_corporate_cash_source_evidence(id),
 statement_proof_id uuid not null references public.recovered_broker_source_reviews(id),
 portfolio_id uuid not null references public.investment_portfolios(id),
 plan jsonb not null,review_hash text not null check(review_hash~'^[a-f0-9]{64}$'),result jsonb not null,created_at timestamptz not null default now(),
 check(owner_id<>reviewer_id)
);
create table public.exact_corporate_reversal_activations(
 disposition_id uuid primary key references public.exact_corporate_reversal_dispositions(id),
 owner_id uuid not null references auth.users(id),result_hash text not null check(result_hash~'^[a-f0-9]{64}$'),created_at timestamptz not null default now()
);
alter table public.exact_corporate_reversal_dispositions enable row level security;
alter table public.exact_corporate_reversal_activations enable row level security;
revoke all on public.exact_corporate_reversal_dispositions,public.exact_corporate_reversal_activations from public,anon,authenticated,service_role;
create trigger immutable_exact_corporate_reversal_disposition before update or delete on public.exact_corporate_reversal_dispositions for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_exact_corporate_reversal_activation before update or delete on public.exact_corporate_reversal_activations for each row execute function public.deny_exact_execution_evidence_mutation();

-- Pure exact arithmetic over already admitted raw facts. The final economic sale
-- quantity is derived only from exact pre-action inventory and independently
-- reviewed ratio/owner-zero; reversal raw row never gets quantity or sale identity.
create function public.replay_exact_corporate_reversal_disposition(p_events jsonb,p_action jsonb)
returns jsonb language plpgsql immutable security invoker set search_path='' as $$
declare raw jsonb;e jsonb;events jsonb:='[]';lots_q numeric[]:='{}';lots_p numeric[]:='{}';q numeric;p numeric;qty numeric:=0;gross numeric:=0;pre_q numeric:=0;open_basis numeric:=0;cash numeric:=0;native_total numeric:=0;
 sale jsonb;reversal jsonb;split_d date;num numeric;den numeric;phase text;take numeric;left_q numeric;lot_index int;n int:=0;rank int;prev_date date;prev_time time;prev_seq int:=0;
 source_rank int;fact_bytes text;seen_hash text[]:='{}';seen_ids text[]:='{}';ref_signed numeric:=0;raw_summary jsonb;
begin
 if jsonb_typeof(p_action) is distinct from 'object' or exists(select 1 from jsonb_object_keys(p_action) k where k not in('symbol','numerator','denominator','effective_at','adjusted_trading_date','issuer_url','exchange_url','reviewed_fact_sha256','source_kind')) or p_action->>'source_kind' is distinct from 'independently_reviewed_primary_reverse_split' or coalesce(p_action->>'issuer_url','')!~'^https://' or coalesce(p_action->>'exchange_url','')!~'^https://' or coalesce(p_action->>'reviewed_fact_sha256','')!~'^[a-f0-9]{64}$' or coalesce(p_action->>'effective_at','')!~'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$' or left(p_action->>'effective_at',10) is distinct from p_action->>'adjusted_trading_date' then raise exception 'Independently reviewed primary corporate action required';end if;
 fact_bytes:='{"symbol":'||to_json(p_action->>'symbol')::text||',"numerator":'||to_json(p_action->>'numerator')::text||',"denominator":'||to_json(p_action->>'denominator')::text||',"effective_at":'||to_json(p_action->>'effective_at')::text||',"adjusted_trading_date":'||to_json(p_action->>'adjusted_trading_date')::text||',"exchange_url":'||to_json(p_action->>'exchange_url')::text||',"issuer_url":'||to_json(p_action->>'issuer_url')::text||'}';
 if p_action->>'reviewed_fact_sha256' is distinct from encode(sha256(convert_to(fact_bytes,'UTF8')),'hex') then raise exception 'Reviewed primary action facts hash differs';end if;
 if coalesce(p_action->>'numerator','')!~'^[1-9][0-9]{0,8}$' or coalesce(p_action->>'denominator','')!~'^[1-9][0-9]{0,8}$' then raise exception 'Exact source ratio required';end if;
 num:=(p_action->>'numerator')::numeric;den:=(p_action->>'denominator')::numeric;split_d:=(p_action->>'adjusted_trading_date')::date;
 if num>=den or split_d is null then raise exception 'Explicit reverse split required';end if;
 raw_summary:=public.preview_corporate_cash_source(p_events);
 if (raw_summary->>'reversal_count')::int<>1 then raise exception 'Exactly one explicit raw corporate cash reversal required';end if;
 select value into reversal from jsonb_array_elements(p_events) where value->>'kind'='corporate_reversal_cash';
 if (select count(*) from jsonb_array_elements(p_events) where value->>'kind' in('buy','sell') and (value->>'source_date')::date>=split_d)<>1 then raise exception 'Single post-action source trade required; ambiguous disposition';end if;
 select value into sale from jsonb_array_elements(p_events) where value->>'kind' in('buy','sell') and (value->>'source_date')::date>=split_d;
 if sale->>'kind'<>'sell' or (sale->>'source_date')::date<>split_d or (reversal->>'source_date')::date<=split_d or (reversal->>'source_date')::date>split_d+7 or (reversal->>'sequence')::int<=(sale->>'sequence')::int or (sale->>'signed_sar')::numeric+(reversal->>'signed_sar')::numeric<=0 then raise exception 'Reversal source order or sale cash inconsistent';end if;
 for e in select value from jsonb_array_elements(p_events) loop
  if (e->>'sequence')::int<=prev_seq or (e->>'source_date')::date<prev_date or ((e->>'source_date')::date=prev_date and (e->>'source_time')::time<prev_time) then raise exception 'Raw source ordering differs';end if;
  prev_seq:=(e->>'sequence')::int;prev_date:=(e->>'source_date')::date;prev_time:=(e->>'source_time')::time;
  native_total:=native_total+(e->>'signed_sar')::numeric;
  if e->>'kind'='corporate_reversal_cash' then continue;end if;
  if e->>'legacy_id'=any(seen_ids) or e->>'source_hash'=any(seen_hash) then raise exception 'Duplicate source execution';end if;
  seen_ids:=array_append(seen_ids,e->>'legacy_id');seen_hash:=array_append(seen_hash,e->>'source_hash');
  if (e->>'source_date')::date<split_d then
   q:=(e->>'quantity')::numeric*num/den;p:=(e->>'price_usd')::numeric*den/num;
   if q*den<>(e->>'quantity')::numeric*num or p*num<>(e->>'price_usd')::numeric*den then raise exception 'Non-terminating normalized ratio requires rational successor';end if;
   pre_q:=pre_q+(e->>'quantity')::numeric*case when e->>'kind'='buy' then 1 else -1 end;
   cash:=abs((e->>'signed_sar')::numeric);
  else
   q:=qty;p:=(e->>'price_usd')::numeric;cash:=(sale->>'signed_sar')::numeric+(reversal->>'signed_sar')::numeric;
   if q<=0 or q*den<>pre_q*num or trunc(q)<>q or (sale->>'quantity')::numeric<=q or cash<=0 then raise exception 'Exact split-adjusted final inventory not uniquely proven';end if;
   for lot_index in 1..coalesce(array_length(lots_q,1),0) loop open_basis:=open_basis+lots_q[lot_index]*lots_p[lot_index];end loop;
  end if;
  if q<=0 or p<=0 or cash<=0 then raise exception 'Positive normalized trade facts required';end if;
  if e->>'kind'='buy' then lots_q:=array_append(lots_q,q);lots_p:=array_append(lots_p,p);qty:=qty+q;
  else
   if q>qty then raise exception 'Sale exceeds source-proven inventory';end if;
   qty:=qty-q;left_q:=q;
   for lot_index in 1..coalesce(array_length(lots_q,1),0) loop
    exit when left_q=0;take:=least(left_q,lots_q[lot_index]);gross:=gross+take*(p-lots_p[lot_index]);lots_q[lot_index]:=lots_q[lot_index]-take;left_q:=left_q-take;
   end loop;
   if left_q<>0 then raise exception 'Incomplete exact FIFO';end if;
  end if;
  select count(*) into source_rank from jsonb_array_elements(p_events) x where x->>'kind' in('buy','sell') and x->>'source_date'=e->>'source_date' and (x->>'sequence')::int<(e->>'sequence')::int;
  events:=events||jsonb_build_array(jsonb_build_object('id',e->>'legacy_id','sourceHash',e->>'source_hash','date',e->>'source_date','time',e->>'source_time','rank',source_rank,'type',e->>'kind','quantity',trim_scale(q)::text,'displayedPriceUsd',trim_scale(p)::text,'sourceReportedCashSar',trim_scale(cash)::text));
  ref_signed:=ref_signed+q*p*3.75*case when e->>'kind'='buy' then -1 else 1 end;
  n:=n+1;
 end loop;
 if qty<>0 or pre_q<=0 or jsonb_array_length(events)<>(raw_summary->>'raw_trade_count')::int then raise exception 'Final zero inventory or source membership not exact';end if;
 return jsonb_build_object('status','verified_canonical_economic_disposition','symbol',p_action->>'symbol','action',p_action,'pre_split_quantity',trim_scale(pre_q)::text,'derived_post_split_quantity',trim_scale(pre_q*num/den)::text,'raw_sale_quantity',sale->>'quantity','raw_reversal_quantity','not_quoted','raw_sale_source_hash',sale->>'source_hash','raw_reversal_source_hash',reversal->>'source_hash','raw_reversal_cash_sar',reversal->>'signed_sar','economic_sale_cash_sar',trim_scale((sale->>'signed_sar')::numeric+(reversal->>'signed_sar')::numeric)::text,'gross_realized_usd',trim_scale(gross)::text,'open_basis_before_disposition_usd',trim_scale(open_basis)::text,'final_quantity','0','native_source_cash_sar',trim_scale(native_total)::text,'source_vs_reference_unclassified_sar',trim_scale(native_total-ref_signed)::text,'execution_rows',events,'raw_trade_count',n,'raw_reversal_count',1,'net_realized','unavailable','roi','unavailable','cash_posted',false,'ledger_mutated',false,'actual_ledger_closed',false);
end;$$;
revoke all on function public.replay_exact_corporate_reversal_disposition(jsonb,jsonb) from public,anon,authenticated,service_role;

-- Restore same shared source authority, rather than re-admit private statement bytes
-- or trust the previous fixture clock. Source review is immutable and must be active.
create function public.calculate_recovered_corporate_reversal(p_source uuid,p_statement uuid,p_action jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare c public.exact_corporate_cash_source_evidence%rowtype;s public.recovered_broker_source_reviews%rowtype;r jsonb;checked jsonb;e jsonb;raw jsonb;seen text[]:='{}';raw_kind text;
begin
 select * into c from public.exact_corporate_cash_source_evidence x where x.id=p_source and not exists(select 1 from public.exact_corporate_cash_source_revocations v where v.commit_id=x.id);
 if not found or c.symbol is distinct from p_action->>'symbol' then raise exception 'Active owned original corporate cash proof required';end if;
 select * into s from public.recovered_broker_source_reviews where id=p_statement and user_id=c.user_id and account_id=c.account_id and portfolio_id=c.portfolio_id;
 if not found or jsonb_typeof(s.source_rows) is distinct from 'array' or jsonb_typeof(s.manifest) is distinct from 'object' or not exists(select 1 from public.recovered_broker_source_confirmations a where a.review_id=s.id and a.manifest_hash=s.manifest_hash and s.manifest_hash=encode(sha256(convert_to(jsonb_build_array(s.manifest,s.source_rows)::text,'UTF8')),'hex') and a.reviewer_actor<>s.intake_actor and a.reviewer_actor<>s.user_id) then raise exception 'Active matching whole-statement custody required';end if;
 checked:=public.rbr_project(s.user_id,s.account_id,s.portfolio_id,s.manifest,s.source_rows);if checked is distinct from s.result then raise exception 'Independent source scope stale';end if;
 if s.manifest->'disposition'->>'cash_evidence_id' is distinct from c.id::text or s.manifest->'disposition'->>'symbol' is distinct from c.symbol or s.manifest->'disposition'->>'official_fact_sha' is distinct from p_action->>'reviewed_fact_sha256' or s.manifest->'disposition'->>'adjusted_date' is distinct from p_action->>'adjusted_trading_date' or s.manifest->'disposition'->>'numerator' is distinct from p_action->>'numerator' or s.manifest->'disposition'->>'denominator' is distinct from p_action->>'denominator' or s.manifest->'disposition'->>'issuer_url' is distinct from p_action->>'issuer_url' or s.manifest->'disposition'->>'exchange_url' is distinct from p_action->>'exchange_url' then raise exception 'Primary corporate action differs from independently confirmed shared manifest';end if;
 if not exists(select 1 from public.accounts where user_id=c.user_id and id=c.account_id and type='Investment' and currency='SAR' and nullif(trim(coalesce(owner,'')),'') is null)
 or not exists(select 1 from public.investment_portfolios where user_id=c.user_id and id=c.portfolio_id and account_id=c.account_id and currency='USD' and nullif(trim(coalesce(owner,'')),'') is null)
 or not exists(select 1 from public.reconciliation_adjustments where id=c.anchor_id and user_id=c.user_id and entity_id=c.account_id and entity_type='account' and mechanism='reconcile_balance' and status in('applied','noop') and reversed_by_adjustment_id is null and actual_value=c.expected_cash)
 or (select count(*) from public.holdings where user_id=c.user_id and portfolio_id=c.portfolio_id and symbol=c.symbol and quantity=0)<>1
 or (select count(*) from public.holdings where user_id=c.user_id and portfolio_id=c.portfolio_id and symbol=c.symbol)<>1
 or (select jsonb_agg(to_jsonb(t) order by t.id) from public.investment_transactions t where t.user_id=c.user_id and t.account_id=c.account_id and t.portfolio_id=c.portfolio_id and t.symbol=c.symbol and t.type in('buy','sell')) is distinct from c.original_rows
 then raise exception 'Original scope, owner zero or exact ledger snapshots changed';end if;
 if (select count(*) from jsonb_array_elements(s.source_rows) x where x->>'symbol'=c.symbol and x->>'kind' in('buy','sell','reversal','corporate_reversal_cash'))<>jsonb_array_length(c.source_events) then raise exception 'Whole source symbol coverage differs';end if;
 for e in select value from jsonb_array_elements(c.source_events) loop
  if (select count(*) from jsonb_array_elements(s.source_rows) x where (x->>'sequence')::int=(e->>'sequence')::int)<>1 then raise exception 'Ambiguous whole-source occurrence';end if;
  select value into raw from jsonb_array_elements(s.source_rows) where (value->>'sequence')::int=(e->>'sequence')::int;
  raw_kind:=case when raw->>'kind'='reversal' then 'corporate_reversal_cash' else raw->>'kind' end;
  if raw->>'symbol' is distinct from c.symbol or raw_kind is distinct from e->>'kind' or (raw->>'datetime')::timestamp is distinct from ((e->>'source_date')||'T'||(e->>'source_time'))::timestamp or (raw->>'amount_sar')::numeric is distinct from (e->>'signed_sar')::numeric or (raw->>'running_sar')::numeric is distinct from (e->>'closing_sar')::numeric or coalesce(raw->>'extraction_hash','')!~'^[a-f0-9]{64}$' or raw->>'extraction_hash'=any(seen) then raise exception 'Immutable whole source occurrence differs';end if;
  if e->>'kind' in('buy','sell') then if (raw->>'quantity')::numeric is distinct from (e->>'quantity')::numeric or (raw->>'price')::numeric is distinct from (e->>'price_usd')::numeric or raw->>'currency' is distinct from 'USD' then raise exception 'Raw trade details differ';end if;
  elsif raw->>'quantity' is not null or raw->>'price' is not null then raise exception 'Raw reversal quantity not quoted';end if;
  seen:=array_append(seen,raw->>'extraction_hash');
 end loop;
 r:=public.replay_exact_corporate_reversal_disposition(c.source_events,p_action);
 return r||jsonb_build_object('source_id',c.id,'statement_proof_id',s.id,'account_id',c.account_id,'portfolio_id',c.portfolio_id,'legacy_unmatched_count',jsonb_array_length(c.unmatched_legacy_ids),'whole_source_claim_hash',encode(sha256(convert_to(to_jsonb(seen)::text,'UTF8')),'hex'),'whole_review_manifest_hash',s.manifest_hash);
end;$$;
revoke all on function public.calculate_recovered_corporate_reversal(uuid,uuid,jsonb) from public,anon,authenticated,service_role;

create function public.attest_exact_corporate_reversal_disposition(p_id uuid,p_source uuid,p_statement uuid,p_action jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();c public.exact_corporate_cash_source_evidence%rowtype;r jsonb;h text;j public.exact_corporate_reversal_dispositions%rowtype;
begin
 select * into c from public.exact_corporate_cash_source_evidence where id=p_source;
 if not found or actor is null or actor=c.user_id or p_id is null or not exists(select 1 from public.recovered_broker_source_reviews z where z.id=p_statement and z.user_id=c.user_id and actor<>z.intake_actor) or not exists(select 1 from public.users where id=actor and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Independent approved reviewer required';end if;
 r:=public.calculate_recovered_corporate_reversal(p_source,p_statement,p_action);
 h:=encode(sha256(convert_to((p_action||jsonb_build_object('reviewed_result',r))::text,'UTF8')),'hex');
 select * into j from public.exact_corporate_reversal_dispositions where id=p_id;
 if found then if j.source_id<>p_source or j.statement_proof_id<>p_statement or j.reviewer_id<>actor or j.review_hash<>h or j.result is distinct from r then raise exception 'Immutable corporate disposition review conflict';end if;
 else insert into public.exact_corporate_reversal_dispositions(id,owner_id,reviewer_id,source_id,statement_proof_id,portfolio_id,plan,review_hash,result) values(p_id,c.user_id,actor,p_source,p_statement,c.portfolio_id,p_action,h,r);end if;
 return jsonb_build_object('status','reviewed_not_activated','id',p_id,'review_hash',h);
end;$$;
revoke all on function public.attest_exact_corporate_reversal_disposition(uuid,uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.attest_exact_corporate_reversal_disposition(uuid,uuid,uuid,jsonb) to finova_source_reviewer;

create function public.activate_exact_corporate_reversal_disposition(p_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j public.exact_corporate_reversal_dispositions%rowtype;r jsonb;h text;old public.exact_corporate_reversal_activations%rowtype;before_fin jsonb;
begin
 select * into j from public.exact_corporate_reversal_dispositions where id=p_id and owner_id=auth.uid() for share;
 if not found or not exists(select 1 from public.users where id=auth.uid() and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owned reviewed corporate disposition required';end if;
 before_fin:=public.native_nontrade_financial_snapshot(j.owner_id);
 r:=public.calculate_recovered_corporate_reversal(j.source_id,j.statement_proof_id,j.plan);
 if r is distinct from j.result or j.review_hash is distinct from encode(sha256(convert_to((j.plan||jsonb_build_object('reviewed_result',r))::text,'UTF8')),'hex') then raise exception 'Reviewed corporate disposition stale';end if;
 h:=encode(sha256(convert_to(r::text,'UTF8')),'hex');
 select * into old from public.exact_corporate_reversal_activations where disposition_id=p_id;
 if found then if old.owner_id<>j.owner_id or old.result_hash<>h then raise exception 'Active corporate successor conflict';end if;
 else insert into public.exact_corporate_reversal_activations(disposition_id,owner_id,result_hash) values(p_id,j.owner_id,h);end if;
 if public.native_nontrade_financial_snapshot(j.owner_id) is distinct from before_fin then raise exception 'Financial data changed, rollback';end if;
 return r;
end;$$;
revoke all on function public.activate_exact_corporate_reversal_disposition(uuid) from public,anon,authenticated,service_role;
grant execute on function public.activate_exact_corporate_reversal_disposition(uuid) to authenticated;
create function public.read_exact_corporate_reversal_dispositions()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare j record;r jsonb;out_rows jsonb:='[]';
begin
 for j in select d.*,a.result_hash from public.exact_corporate_reversal_dispositions d join public.exact_corporate_reversal_activations a on a.disposition_id=d.id and a.owner_id=d.owner_id where d.owner_id=auth.uid() order by d.id loop
  begin
   r:=public.calculate_recovered_corporate_reversal(j.source_id,j.statement_proof_id,j.plan);
   if j.result is distinct from r or j.result_hash is distinct from encode(sha256(convert_to(r::text,'UTF8')),'hex') then raise exception 'Stale source review';end if;
   out_rows:=out_rows||jsonb_build_array(r);
  exception when others then
   out_rows:=out_rows||jsonb_build_array(jsonb_build_object('status','stale_review_required','source_id',j.source_id,'portfolio_id',j.portfolio_id));
  end;
 end loop;
 return out_rows;
end;$$;
revoke all on function public.read_exact_corporate_reversal_dispositions() from public,anon,authenticated,service_role;
grant execute on function public.read_exact_corporate_reversal_dispositions() to authenticated;
commit;
