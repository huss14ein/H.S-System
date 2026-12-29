-- Test-only independent source gross replay; full source custody is the authority.
-- Prior canonical crosswalk is retained as an independent reference, not activated as a ledger correction.
begin;
create table public.recovered_source_gross_reviews(
 id uuid primary key,owner_id uuid not null references auth.users(id),reviewer_actor uuid not null references auth.users(id),
 source_review_id uuid not null unique references public.recovered_broker_source_reviews(id),
 crosswalk jsonb not null,crosswalk_sha256 text not null check(crosswalk_sha256~'^[a-f0-9]{64}$'),gross_receipt jsonb not null,created_at timestamptz not null default now(),
 check(owner_id<>reviewer_actor)
);
create table public.recovered_source_gross_activations(
 review_id uuid primary key references public.recovered_source_gross_reviews(id),owner_id uuid not null references auth.users(id),
 receipt_sha256 text not null check(receipt_sha256~'^[a-f0-9]{64}$'),created_at timestamptz not null default now()
);
alter table public.recovered_source_gross_reviews enable row level security;alter table public.recovered_source_gross_activations enable row level security;
revoke all on public.recovered_source_gross_reviews,public.recovered_source_gross_activations from public,anon,authenticated,service_role,finova_source_reviewer,finova_source_custodian;
create trigger immutable_recovered_source_gross_review before update or delete on public.recovered_source_gross_reviews for each row execute function public.deny_exact_execution_evidence_mutation();
create trigger immutable_recovered_source_gross_activation before update or delete on public.recovered_source_gross_activations for each row execute function public.deny_exact_execution_evidence_mutation();

create function public.recovered_gross_replay(p_rows jsonb,p_manifest jsonb,p_disposition jsonb)
returns jsonb language plpgsql immutable security invoker set search_path='' as $$
declare r jsonb;action jsonb;rev jsonb;alias jsonb;z jsonb:='{"n":"0","d":"1"}';q jsonb;px jsonb;cost jsonb;take jsonb;left_q jsonb;lots jsonb:='{}';arr jsonb;next_arr jsonb;lot jsonb;state jsonb:='{}';executions jsonb:='{}';sym text;currency text;g jsonb;basis jsonb;qty jsonb;prior jsonb;item record;rows jsonb:='[]';gross_usd jsonb:=z;native_sar jsonb:=z;basis_usd jsonb:=z;basis_sar jsonb:=z;
 trades int:=0;reversals int:=0;usd_count int:=0;sar_count int:=0;open_count int:=0;raw_sha text[]:='{}';reversal_sha text[]:='{}';before_qty jsonb;
begin
 for r in select value from jsonb_array_elements(p_rows) order by (value->>'sequence')::int loop
  if r->>'kind'='reversal' then if p_disposition->>'status' is distinct from 'verified_canonical_economic_disposition' or r->>'symbol' is distinct from p_disposition->>'symbol' or r->>'quantity' is not null or r->>'price' is not null or (r->>'amount_sar')::numeric is distinct from (p_disposition->>'raw_reversal_cash_sar')::numeric then raise exception 'Unreviewed exact cash-only corporate reversal';end if;reversals:=reversals+1;raw_sha:=array_append(raw_sha,r->>'extraction_hash');reversal_sha:=array_append(reversal_sha,r->>'extraction_hash');continue;end if;
  if r->>'kind' not in('buy','sell') then continue; end if;
  trades:=trades+1;raw_sha:=array_append(raw_sha,r->>'extraction_hash');
  sym:=r->>'symbol';select value into alias from jsonb_array_elements(p_manifest->'aliases') where value->>'raw_symbol'=sym;if found then sym:=alias->>'canonical_symbol';end if;
  currency:=r->>'currency';q:=public.rbr_decimal(r->>'quantity');px:=public.rbr_decimal(r->>'price');
  if public.rbr_cmp(q,z)<=0 or public.rbr_cmp(px,z)<=0 or currency not in('USD','SAR') then raise exception 'Exact positive source execution required';end if;
  prior:=coalesce(state->sym,jsonb_build_object('currency',currency,'gross',z));if prior->>'currency'<>currency then raise exception 'Mixed execution currency in symbol';end if;
  for action in select value from jsonb_array_elements(p_manifest->'split_commits') where value->'action'->>'symbol'=sym or value->>'symbol'=sym loop
   -- Current source manifest action may carry symbol in outer member, or source action itself.
   if left(r->>'datetime',10)::date<(action->'action'->>'adjusted_trading_date')::date then q:=public.rbr_op(q,public.rbr_rat((action->'action'->>'numerator')::numeric,(action->'action'->>'denominator')::numeric),'*');px:=public.rbr_op(px,public.rbr_rat((action->'action'->>'denominator')::numeric,(action->'action'->>'numerator')::numeric),'*');end if;
  end loop;
  arr:=coalesce(lots->sym,'[]'::jsonb);
  if p_disposition->>'status'='verified_canonical_economic_disposition' and sym=p_disposition->>'symbol' then
   action:=p_disposition->'action';
   if left(r->>'datetime',10)::date<(action->>'adjusted_trading_date')::date then q:=public.rbr_op(q,public.rbr_rat((action->>'numerator')::numeric,(action->>'denominator')::numeric),'*');px:=public.rbr_op(px,public.rbr_rat((action->>'denominator')::numeric,(action->>'numerator')::numeric),'*');
   elsif (r->>'sequence')::int=(p_manifest->'disposition'->>'sale_sequence')::int then
    before_qty:=z;for lot in select value from jsonb_array_elements(arr) loop before_qty:=public.rbr_op(before_qty,lot->'q','+');end loop;
    if r->>'kind'<>'sell' or public.rbr_cmp(before_qty,public.rbr_decimal(p_disposition->>'derived_post_split_quantity'))<>0 or public.rbr_cmp(q,before_qty)<=0 then raise exception 'Exact derived corporate inventory differs';end if;q:=before_qty;
   else raise exception 'Unexpected post-reverse corporate trade';end if;
  end if;
  executions:=jsonb_set(executions,array[sym],coalesce(executions->sym,'[]'::jsonb)||jsonb_build_array(jsonb_build_object('sequence',(r->>'sequence')::int,'source_hash',r->>'extraction_hash','type',r->>'kind','quantity',q,'price',px)),true);
  if r->>'kind'='buy' then lots:=jsonb_set(lots,array[sym],arr||jsonb_build_array(jsonb_build_object('q',q,'p',px)),true);state:=jsonb_set(state,array[sym],prior,true);continue;end if;
  left_q:=q;g:=prior->'gross';next_arr:='[]';
  for lot in select value from jsonb_array_elements(arr) loop
   take:=case when public.rbr_cmp(left_q,lot->'q')<0 then left_q else lot->'q' end;
   g:=public.rbr_op(g,public.rbr_op(take,public.rbr_op(px,lot->'p','-'),'*'),'+');left_q:=public.rbr_op(left_q,take,'-');
   if public.rbr_cmp(take,lot->'q')<>0 then next_arr:=next_arr||jsonb_build_array(jsonb_build_object('q',public.rbr_op(lot->'q',take,'-'),'p',lot->'p'));end if;
  end loop;
  if public.rbr_cmp(left_q,z)<>0 then raise exception 'Incomplete source gross FIFO inventory';end if;
  lots:=jsonb_set(lots,array[sym],next_arr,true);state:=jsonb_set(state,array[sym],prior||jsonb_build_object('gross',g),true);
 end loop;
 if cardinality(raw_sha)<>trades+reversals or (select count(distinct h) from unnest(raw_sha) h)<>cardinality(raw_sha) or reversals<>1 then raise exception 'Complete distinct original execution/reversal custody required';end if;
 for item in select key,value from jsonb_each(state) order by key loop
  sym:=item.key;currency:=item.value->>'currency';g:=item.value->'gross';qty:=z;basis:=z;
  for lot in select value from jsonb_array_elements(lots->sym) loop qty:=public.rbr_op(qty,lot->'q','+');basis:=public.rbr_op(basis,public.rbr_op(lot->'q',lot->'p','*'),'+');end loop;
  if public.rbr_cmp(qty,z)>0 then open_count:=open_count+1;end if;
  if currency='USD' then gross_usd:=public.rbr_op(gross_usd,g,'+');basis_usd:=public.rbr_op(basis_usd,basis,'+');usd_count:=usd_count+1;else native_sar:=public.rbr_op(native_sar,g,'+');basis_sar:=public.rbr_op(basis_sar,basis,'+');sar_count:=sar_count+1;end if;
  rows:=rows||jsonb_build_array(jsonb_build_object('symbol',sym,'currency',currency,'gross',g,'basis',basis,'quantity',qty,'executions',executions->sym));
 end loop;
 return jsonb_build_object('status','verified_recovered_source_gross_only','rows',rows,'gross_usd',gross_usd,'gross_native_sar',native_sar,'open_fifo_basis_usd',basis_usd,'open_fifo_basis_native_sar',basis_sar,'trade_count',trades,'reversal_count',reversals,'reversal_source_hashes',to_jsonb(reversal_sha),'distinct_source_claims',cardinality(raw_sha),'historical_symbol_count',usd_count+sar_count,'usd_symbols',usd_count,'native_sar_symbols',sar_count,'current_position_count',open_count,'net_realized','unavailable','roi','unavailable','ledger_mutated',false,'canonical_legacy_reader_restored',false);
end;$$;
revoke all on function public.recovered_gross_replay(jsonb,jsonb,jsonb) from public,anon,authenticated,service_role,finova_source_reviewer,finova_source_custodian;

create function public.calculate_recovered_source_gross(p_source_review uuid,p_crosswalk jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare s public.recovered_broker_source_reviews%rowtype;facts jsonb;c jsonb;disp jsonb;d_action jsonb;d_ref uuid;checked jsonb;m jsonb;raw jsonb;canonical text;seen text[]:='{}';canonical_seen text[]:='{}';count_rows int;rank int;acts jsonb:='[]';split_row record;res jsonb;row_state jsonb;source_qty record;prev_seq int:=0;
begin
 select * into s from public.recovered_broker_source_reviews where id=p_source_review;
 if not found or not exists(select 1 from public.recovered_broker_source_confirmations a where a.review_id=s.id and a.manifest_hash=s.manifest_hash and a.reviewer_actor<>s.intake_actor and a.reviewer_actor<>s.user_id) or s.manifest_hash is distinct from encode(sha256(convert_to(jsonb_build_array(s.manifest,s.source_rows)::text,'UTF8')),'hex') then raise exception 'Confirmed immutable whole source required';end if;
 checked:=public.rbr_project(s.user_id,s.account_id,s.portfolio_id,s.manifest,s.source_rows);if checked is distinct from s.result then raise exception 'Confirmed source became stale';end if;
 if jsonb_typeof(p_crosswalk) is distinct from 'array' or jsonb_array_length(p_crosswalk)<>(select count(*) from jsonb_array_elements(s.source_rows) x where x->>'kind' in('buy','sell','reversal')) then raise exception 'Complete exact source crosswalk required';end if;
 for m in select value from jsonb_array_elements(p_crosswalk) loop
  if jsonb_typeof(m) is distinct from 'object' or exists(select 1 from jsonb_object_keys(m) k where k not in('sequence','source_hash','date','kind','symbol','raw_symbol','quantity','price','price_currency','signed_sar','source_day_rank','canonical_source_hash','canonical_execution_id','authority')) or coalesce(m->>'source_hash','')!~'^[a-f0-9]{64}$' or coalesce(m->>'canonical_source_hash','')!~'^[a-f0-9]{64}$' or m->>'source_hash'=any(seen) or m->>'canonical_source_hash'=any(canonical_seen) or (m->>'sequence')::int<=prev_seq then raise exception 'Distinct ordered raw and prior canonical reference identities required';end if;
  prev_seq:=(m->>'sequence')::int;seen:=array_append(seen,m->>'source_hash');canonical_seen:=array_append(canonical_seen,m->>'canonical_source_hash');
  select value into raw from jsonb_array_elements(s.source_rows) where (value->>'sequence')::int=prev_seq;
  if not found or raw->>'extraction_hash' is distinct from m->>'source_hash' or raw->>'symbol' is distinct from m->>'raw_symbol' or raw->>'datetime' is distinct from m->>'date' or raw->>'kind' is distinct from m->>'kind' or (raw->>'amount_sar')::numeric is distinct from (m->>'signed_sar')::numeric or (raw->>'quantity')::numeric is distinct from (m->>'quantity')::numeric or (raw->>'price')::numeric is distinct from (m->>'price')::numeric or raw->>'currency' is distinct from m->>'price_currency' then raise exception 'Raw source crosswalk exact occurrence differs';end if;
  canonical:=raw->>'symbol';select value into facts from jsonb_array_elements(s.manifest->'aliases') where value->>'raw_symbol'=canonical;if found then canonical:=facts->>'canonical_symbol';end if;
  if canonical is distinct from m->>'symbol' then raise exception 'Canonical symbol only through independently reviewed listing alias';end if;
  if raw->>'kind' in('buy','sell') then select count(*) into rank from jsonb_array_elements(p_crosswalk) z where z->>'symbol'=m->>'symbol' and left(z->>'date',10)=left(m->>'date',10) and z->>'kind' in('buy','sell') and (z->>'sequence')::int<prev_seq;
   if rank is distinct from (m->>'source_day_rank')::int or coalesce(m->>'canonical_execution_id','')='' then raise exception 'Original chronological occurrence/canonical reference differs';end if;
  elsif m ? 'quantity' or m ? 'price' or m ? 'price_currency' or m ? 'source_day_rank' or m ? 'canonical_execution_id' then raise exception 'Cash-only reversal cannot acquire a raw quantity';end if;
 end loop;
 -- Existing confirmed split evidence was independently validated again by rbr_project.
 for m in select value from jsonb_array_elements(s.manifest->'split_commits') loop
  select symbol,action into split_row from public.exact_split_source_evidence where id=(m->>'id')::uuid and user_id=s.user_id and portfolio_id=s.portfolio_id and action=m->'action';
  if not found then raise exception 'Verified split action no longer available';end if;acts:=acts||jsonb_build_array(m||jsonb_build_object('symbol',split_row.symbol));
 end loop;
 -- Recompute the separately activated original immutable AIIO source disposition.
 select d.id,d.plan,d.result into d_ref,d_action,disp from public.exact_corporate_reversal_dispositions d join public.exact_corporate_reversal_activations a on a.disposition_id=d.id and a.owner_id=d.owner_id where d.owner_id=s.user_id and d.statement_proof_id=s.id and d.source_id=(s.manifest->'disposition'->>'cash_evidence_id')::uuid and a.result_hash=encode(sha256(convert_to(d.result::text,'UTF8')),'hex');
 if not found or disp is distinct from public.calculate_recovered_corporate_reversal((s.manifest->'disposition'->>'cash_evidence_id')::uuid,s.id,d_action) then raise exception 'Verified canonical source disposition unavailable';end if;
 res:=public.recovered_gross_replay(s.source_rows,jsonb_set(s.manifest,'{split_commits}',acts),disp);
 if (res->>'historical_symbol_count')::int is distinct from (checked->>'historical_symbol_count')::int or (res->>'current_position_count')::int is distinct from (checked->>'current_position_count')::int or (res->>'trade_count')::int is distinct from (checked->>'trade_count')::int or (res->>'reversal_count')::int is distinct from (checked->>'reversal_count')::int then raise exception 'Independent gross source/holding coverage differs';end if;
 for row_state in select value from jsonb_array_elements(res->'rows') loop
  if checked->'quantities'->(row_state->>'symbol') is null or public.rbr_cmp(row_state->'quantity',checked->'quantities'->(row_state->>'symbol'))<>0 then raise exception 'Gross source quantity differs from independently verified actual holdings';end if;
 end loop;
 return res||jsonb_build_object('source_review_id',s.id,'portfolio_id',s.portfolio_id,'statement_manifest_hash',s.manifest_hash,'prior_canonical_reference_crosswalk_sha256',encode(sha256(convert_to(p_crosswalk::text,'UTF8')),'hex'),'prior_canonical_reference_count',cardinality(canonical_seen),'source_through',s.manifest->>'source_end','prior_reference_is_not_legacy_activation',true);
end;$$;
revoke all on function public.calculate_recovered_source_gross(uuid,jsonb) from public,anon,authenticated,service_role,finova_source_reviewer,finova_source_custodian;
create function public.review_recovered_source_gross(p_id uuid,p_source_review uuid,p_crosswalk jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s public.recovered_broker_source_reviews%rowtype;actor uuid:=auth.uid();r jsonb;h text;old public.recovered_source_gross_reviews%rowtype;
begin
 select * into s from public.recovered_broker_source_reviews where id=p_source_review;
 if not found or p_id is null or actor is null or actor in(s.user_id,s.intake_actor) or not exists(select 1 from public.users where id=actor and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Independent approved source reviewer required';end if;
 r:=public.calculate_recovered_source_gross(p_source_review,p_crosswalk);h:=encode(sha256(convert_to(p_crosswalk::text,'UTF8')),'hex');
 select * into old from public.recovered_source_gross_reviews where id=p_id;
 if found then if old.source_review_id<>p_source_review or old.reviewer_actor<>actor or old.crosswalk_sha256<>h or old.gross_receipt is distinct from r then raise exception 'Conflicting source gross review';end if;
 else insert into public.recovered_source_gross_reviews(id,owner_id,reviewer_actor,source_review_id,crosswalk,crosswalk_sha256,gross_receipt) values(p_id,s.user_id,actor,p_source_review,p_crosswalk,h,r);end if;
 return jsonb_build_object('status','reviewed_not_activated','id',p_id,'crosswalk_sha256',h);
end;$$;
revoke all on function public.review_recovered_source_gross(uuid,uuid,jsonb) from public,anon,authenticated,service_role,finova_source_reviewer,finova_source_custodian;
grant execute on function public.review_recovered_source_gross(uuid,uuid,jsonb) to finova_source_reviewer;
create function public.activate_recovered_source_gross(p_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j public.recovered_source_gross_reviews%rowtype;r jsonb;h text;old public.recovered_source_gross_activations%rowtype;f jsonb;
begin
 select * into j from public.recovered_source_gross_reviews where id=p_id and owner_id=auth.uid() for share;
 if not found or not exists(select 1 from public.users where id=auth.uid() and approved and not signup_rejected and lower(trim(role))='admin') then raise exception 'Owned reviewed source gross scope required';end if;
 f:=public.native_nontrade_financial_snapshot(j.owner_id);r:=public.calculate_recovered_source_gross(j.source_review_id,j.crosswalk);
 if r is distinct from j.gross_receipt or j.crosswalk_sha256 is distinct from encode(sha256(convert_to(j.crosswalk::text,'UTF8')),'hex') then raise exception 'Source-only gross scope changed';end if;
 h:=encode(sha256(convert_to(r::text,'UTF8')),'hex');select * into old from public.recovered_source_gross_activations where review_id=p_id;
 if found then if old.receipt_sha256<>h or old.owner_id<>j.owner_id then raise exception 'Source gross activation conflict';end if;else insert into public.recovered_source_gross_activations(review_id,owner_id,receipt_sha256) values(p_id,j.owner_id,h);end if;
 if f is distinct from public.native_nontrade_financial_snapshot(j.owner_id) then raise exception 'Source-only gross changed financial state';end if;return r;
end;$$;
revoke all on function public.activate_recovered_source_gross(uuid) from public,anon,authenticated,service_role;
grant execute on function public.activate_recovered_source_gross(uuid) to authenticated;
create function public.read_recovered_source_gross(p_portfolio uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare j record;r jsonb;
begin
 select d.*,a.receipt_sha256 into j from public.recovered_source_gross_reviews d join public.recovered_source_gross_activations a on a.review_id=d.id and a.owner_id=d.owner_id join public.recovered_broker_source_reviews s on s.id=d.source_review_id where d.owner_id=auth.uid() and s.portfolio_id=p_portfolio;
 if not found then return jsonb_build_object('status','not_reviewed');end if;
 begin r:=public.calculate_recovered_source_gross(j.source_review_id,j.crosswalk);if r is distinct from j.gross_receipt or j.receipt_sha256 is distinct from encode(sha256(convert_to(r::text,'UTF8')),'hex') then raise exception 'Stale recovered source gross';end if;return r;exception when others then return jsonb_build_object('status','stale_review_required');end;
end;$$;
revoke all on function public.read_recovered_source_gross(uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_recovered_source_gross(uuid) to authenticated;
commit;
